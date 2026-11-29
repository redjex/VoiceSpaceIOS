import AVFoundation
import SwiftUI
import UIKit

struct DialogAction: Identifiable {
    let id = UUID()
    let title: String
    var action: () -> Void = { }
}

/// MaterialAlertDialogBuilder equivalent.
struct MDialog: Identifiable {
    let id = UUID()
    var title: String
    var message: String? = nil
    var items: [DialogAction] = []
    var neutral: DialogAction? = nil
    var buttons: [DialogAction] = []
    var cancelable = true
}

struct WorkspaceProgress {
    var title: String
    var text: String
    var fraction: Double?
    var cancelling = false
}

/// Port of RecordingsActivity: recording with live transcription, import, playback and processing.
@MainActor
final class WorkspaceModel: NSObject, ObservableObject {
    /// Process-wide serial ownership: a second native job never starts over the first.
    private static var speechWorkerRunning = false

    let owner: String
    @Published var userName: String
    @Published var avatarUrl: String?
    @Published private(set) var entries: [Recording] = []
    @Published private(set) var recording = false
    @Published private(set) var elapsedMs: Int64 = 0
    @Published private(set) var busy = false
    @Published private(set) var modelsReady = false
    @Published private(set) var modelStatus = ""
    @Published private(set) var playback = false
    /// Recording shown in the Live chat (live or opened from the library).
    @Published private(set) var transcript: Recording?
    @Published private(set) var liveStatus = ""
    @Published var tab = 0
    @Published var dialog: MDialog?
    @Published var progress: WorkspaceProgress?
    @Published var exportPayload: ExportPayload?
    @Published var shareText: String?
    var onSignOut: () -> Void = { }

    private let store: RecordingStore
    private let speechModels: SpeechModels
    private var recorder: PcmRecorder?
    private var active: Recording?
    private var live: LiveTranscriber?
    private var liveFailed = false
    private var meter: Timer?
    private var player: AVAudioPlayer?
    private var playingId: String?
    private var job: Task<Void, Never>?
    private var cancelRequested = false
    private var working = false
    private(set) var importing = false
    private var background: UIBackgroundTaskIdentifier = .invalid

    struct ExportPayload: Identifiable {
        let id = UUID()
        let name: String
        let text: String
    }

    let local: Bool
    /// Local mode: leave the device workspace for the registration screen.
    var onSignIn: () -> Void = {}

    init(owner: String, displayName: String, avatarUrl: String?, local: Bool) throws {
        self.owner = owner
        self.local = local
        userName = displayName.trimmingCharacters(in: .whitespaces)
        self.avatarUrl = avatarUrl
        store = try RecordingStore(owner: owner, local: local)
        speechModels = try SpeechModels()
        super.init()
        entries = Self.speechWorkerRunning ? store.list() : store.recoverInterrupted()
        refreshModels()
    }

    var displayName: String { userName.isEmpty ? L.s("ws_account") : userName }
    var isBusy: Bool { busy }

    func refreshModels() {
        modelsReady = speechModels.ready
        modelStatus = speechModels.storageSummary
    }

    func message(_ title: String, _ text: String) {
        dialog = MDialog(title: title, message: text, buttons: [DialogAction(title: L.s("op_ok"))])
    }

    private func setBusy(_ value: Bool) { busy = value }

    // MARK: Recording

    func record() {
        guard !importing, !working || recorder != nil else { return }
        if recorder != nil { finishRecording(); return }
        releasePlayer()
        switch AVAudioApplication.shared.recordPermission {
        case .granted: startRecording()
        case .undetermined:
            AVAudioApplication.requestRecordPermission { granted in
                Task { @MainActor in
                    if granted { self.startRecording() }
                    else { self.message(L.s("op_microphone_permission"), L.s("op_microphone_permission_detail")) }
                }
            }
        default: message(L.s("op_microphone_permission"), L.s("op_microphone_permission_detail"))
        }
    }

    private func startRecording() {
        guard recorder == nil else { return }
        if !speechModels.ready { models(); return }
        if Self.speechWorkerRunning { message(L.s("op_models_busy"), L.s("op_wait_processing")); return }
        var entry = store.create(title: L.s("op_new_recording"), extension: ".wav")
        entry.status = "recording"
        let capture = PcmRecorder()
        do {
            try store.save(entry)
            try capture.start(entry.audioURL)
        } catch {
            _ = try? capture.stop()
            try? FileManager.default.removeItem(at: entry.audioURL)
            try? FileManager.default.removeItem(at: store.directory.appendingPathComponent(entry.id + ".json"))
            message(L.s("op_microphone_unavailable"), L.s("op_check_microphone"))
            return
        }
        recorder = capture
        active = entry
        recording = true
        elapsedMs = 0
        tab = 1
        UIApplication.shared.isIdleTimerDisabled = true
        startLive(entry, capture: capture)
        meter = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard let recorder else { return }
        if !recorder.isRecording { finishRecording(); return }
        elapsedMs = recorder.elapsedMs
    }

    private func startLive(_ start: Recording, capture: PcmRecorder) {
        liveFailed = false
        let session = LiveTranscriber(audio: start.audioURL, available: { capture.samplesAvailable })
        live = session
        showLive(start, status: L.s("op_live_loading"))
        cancelRequested = false
        let models = speechModels.directory, store = store
        Self.speechWorkerRunning = true
        job = Task.detached(priority: .userInitiated) { [weak self] in
            var speakerFailed = false
            do {
                try await session.runLive(models: models) { update in
                    Task { @MainActor in
                        guard let self, self.live === session, var entry = self.transcript, entry.id == start.id else { return }
                        entry.segments = update.segments; entry.speakerCount = update.speakers
                        speakerFailed = update.speakerFailed
                        do { try store.save(entry) } catch { self.liveFailed = true }
                        self.showLive(entry, status: update.speakerFailed ? L.s("op_live_text_only")
                                      : self.recorder != nil ? L.s("op_live_running") : L.s("op_live_remaining"))
                    }
                }
                await MainActor.run {
                    guard let self, self.live === session else { return }
                    Self.speechWorkerRunning = false
                    self.live = nil; self.working = false
                    var entry = self.store.list().first { $0.id == start.id } ?? self.transcript ?? start
                    if let shown = self.transcript, shown.id == start.id { entry.segments = shown.segments; entry.speakerCount = shown.speakerCount }
                    entry.status = self.liveFailed || self.cancelRequested ? "failed" : entry.segments.isEmpty ? "no_speech"
                        : speakerFailed || entry.speakerCount == 0 ? "speaker_error" : "completed"
                    do { try self.store.save(entry) } catch { self.message(L.s("op_text_save_error"), L.s("op_text_save_detail")) }
                    self.entries = self.store.list(); self.setBusy(false)
                    self.showTranscript(entry)
                    if entry.hasCompleteText && self.speechModels.ready { self.processRecording(entry, speakerSource: entry.segments) }
                }
            } catch {
                await MainActor.run {
                    guard let self, self.live === session else { return }
                    Self.speechWorkerRunning = false
                    self.liveFailed = true; self.live = nil; self.working = false
                    self.setBusy(false)
                    if let shown = self.transcript { self.showLive(shown, status: L.s("op_live_unavailable")) }
                    if self.recorder == nil, var entry = self.store.list().first(where: { $0.id == start.id }) {
                        entry.status = "failed"; try? self.store.save(entry)
                        self.entries = self.store.list(); self.showTranscript(entry)
                    }
                }
            }
        }
    }

    func finishRecording() {
        meter?.invalidate(); meter = nil
        UIApplication.shared.isIdleTimerDisabled = false
        guard let recorder, var saved = active else { return }
        do {
            saved.durationMs = try recorder.stop()
            if let shown = transcript, shown.id == saved.id { saved.segments = shown.segments; saved.speakerCount = shown.speakerCount }
            saved.status = live != nil ? "processing" : liveFailed ? "failed" : "saved"
            try store.save(saved)
            entries = store.list()
        } catch {
            message(L.s("op_save_interrupted"), L.s("op_save_recovery"))
        }
        self.recorder = nil; active = nil; recording = false
        if let live {
            working = true; setBusy(true); live.finish()
            showLive(saved, status: L.s("op_finishing_transcription"))
        } else if liveFailed {
            showTranscript(saved)
        }
    }

    // MARK: Live chat state (RecordingsView.showLive / showTranscript)

    func showLive(_ entry: Recording, status: String) {
        if transcript?.id != entry.id { tab = 1 }
        transcript = entry
        liveStatus = status
    }

    func showTranscript(_ entry: Recording) {
        releasePlayer()
        transcript = entry; liveStatus = ""; tab = 1
    }

    func newChat() {
        releasePlayer()
        transcript = nil; liveStatus = ""
    }

    // MARK: Import / export

    func importAudio(_ result: Result<URL, Error>) {
        guard case .success(let url) = result, recorder == nil, !importing, !working else { return }
        importing = true; setBusy(true)
        let store = store
        let fallback = L.s("op_imported_recording")
        Task.detached {
            var entry = store.create(title: fallback, extension: ".audio")
            do {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                entry.title = url.lastPathComponent
                let ext = url.pathExtension.lowercased()
                if ext.range(of: "^[a-z0-9]{1,5}$", options: .regularExpression) != nil {
                    entry.audioURL = entry.audioURL.deletingPathExtension().appendingPathExtension(ext)
                }
                let input = try FileHandle(forReadingFrom: url)
                defer { try? input.close() }
                FileManager.default.createFile(atPath: entry.audioURL.path, contents: nil)
                let output = try FileHandle(forWritingTo: entry.audioURL)
                defer { try? output.close() }
                var total = 0
                while let chunk = try input.read(upToCount: 65536), !chunk.isEmpty {
                    total += chunk.count
                    if total > 256 * 1024 * 1024 || Task.isCancelled { throw VoiceSpaceError("Audio too large") }
                    try output.write(contentsOf: chunk)
                }
                let duration = try await AVURLAsset(url: entry.audioURL).load(.duration)
                entry.durationMs = Int64(duration.seconds * 1000)
                guard duration.seconds.isFinite, entry.durationMs > 0, entry.durationMs <= 3_600_000 else { throw VoiceSpaceError("Unsupported duration") }
                try store.save(entry)
                let updated = store.list()
                await MainActor.run { [entry] in
                    self.importing = false; self.entries = updated; self.setBusy(false)
                    self.showTranscript(entry)
                    self.transcribe(entry.id)
                }
            } catch {
                try? FileManager.default.removeItem(at: entry.audioURL)
                await MainActor.run {
                    self.importing = false; self.setBusy(false)
                    self.message(L.s("op_import_error"), L.s("op_import_error_detail"))
                }
            }
        }
    }

    func exportChat(title: String, text: String) {
        let name = title.trimmingCharacters(in: .whitespaces).isEmpty ? L.s("op_new_recording") : title.trimmingCharacters(in: .whitespaces)
        dialog = MDialog(title: L.s("op_export_title"), items: [
            DialogAction(title: L.s("op_export_share")) { self.shareText = text },
            DialogAction(title: L.s("op_export_file")) {
                self.exportPayload = ExportPayload(name: name.replacingOccurrences(of: "[\\\\/:*?\"<>|]", with: "_", options: .regularExpression), text: text)
            },
        ], buttons: [DialogAction(title: L.s("op_cancel"))])
    }

    // MARK: Account

    func signOut() {
        if working || importing || recorder != nil { message(L.s("op_operation_active"), L.s("op_account_wait")); return }
        if local {
            dialog = MDialog(title: L.s("op_sign_in_title"), message: L.s("op_sign_in_detail"),
                             buttons: [DialogAction(title: L.s("op_cancel")), DialogAction(title: L.s("op_sign_in")) { self.onSignIn() }])
            return
        }
        dialog = MDialog(title: L.s("op_sign_out_title"), message: L.s("op_sign_out_detail"),
                         buttons: [DialogAction(title: L.s("op_cancel")), DialogAction(title: L.s("op_sign_out")) { self.onSignOut() }])
    }

    // MARK: Library and playback

    func openRecording(_ id: String) {
        guard recorder == nil else { return }
        releasePlayer()
        guard let entry = store.list().first(where: { $0.id == id }) else { return }
        showTranscript(entry)
        let pending = entry.segments.isEmpty ? entry.status != "no_speech" && entry.durationMs > 0 : entry.status == "speaker_error"
        if pending && !working && !importing && speechModels.ready {
            processRecording(entry, speakerSource: entry.hasCompleteText ? entry.segments : nil)
        }
    }

    func leaveTranscript() { releasePlayer() }

    func playRecording(_ id: String, from positionMs: Int64) {
        guard recorder == nil, let entry = store.list().first(where: { $0.id == id }) else { return }
        if player != nil && playingId == id && positionMs == 0 { releasePlayer(); return }
        releasePlayer()
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
            let player = try AVAudioPlayer(contentsOf: entry.audioURL)
            player.delegate = self
            player.currentTime = Double(max(0, min(positionMs, entry.durationMs))) / 1000
            guard player.play() else { throw VoiceSpaceError("play") }
            self.player = player; playingId = id; playback = true
        } catch {
            releasePlayer()
            message(L.s("op_playback_error"), L.s("op_audio_unsupported"))
        }
    }

    func releasePlayer() {
        player?.stop(); player = nil; playingId = nil; playback = false
    }

    // MARK: Processing

    func transcribe(_ id: String) {
        guard recorder == nil, !importing, !working, let selected = entries.first(where: { $0.id == id }) else { return }
        processRecording(selected, speakerSource: selected.hasCompleteText ? selected.segments : nil)
    }

    private func processRecording(_ selected: Recording, speakerSource: [Segment]?) {
        guard speechModels.ready else { offerDownload(selected.id); return }
        var preview = selected
        var entry = selected
        working = true; cancelRequested = false; releasePlayer(); setBusy(true)
        showTranscript(preview)
        showLive(preview, status: L.s(speakerSource == nil ? "op_preparing_models" : "op_separating_speakers"))
        let store = store, models = speechModels.directory
        let cache = FileManager.default.temporaryDirectory
        beginBackgroundTime()
        Self.speechWorkerRunning = true
        job = Task.detached(priority: .userInitiated) { [weak self] in
            let report: @Sendable (String) -> Void = { status in
                Task { @MainActor in
                    guard let self, !self.cancelRequested else { return }
                    self.showLive(preview, status: status)
                }
            }
            do {
                if let speakerSource {
                    entry.status = try await RecordedSpeakers.apply(&entry, source: speakerSource, models: models, cache: cache, progress: report)
                        ? "completed" : selected.status
                } else {
                    entry.status = "processing"; try store.save(entry)
                    try await TranscriptionPipeline.process(&entry, models: models, cache: cache, progress: report) { segments in
                        Task { @MainActor in
                            guard let self, !self.cancelRequested else { return }
                            preview.segments = segments
                            self.showLive(preview, status: L.s("op_transcribing"))
                        }
                    }
                }
                try Task.checkCancellation()
                if entry.segments.isEmpty && !selected.segments.isEmpty { throw VoiceSpaceError("No replacement transcript") }
                if speakerSource == nil && !entry.segments.isEmpty && entry.speakerCount == 0 && entry.status == "completed" { entry.status = "speaker_error" }
                try store.save(entry)
                let updated = store.list()
                await MainActor.run { [entry] in
                    guard let self else { return }
                    Self.speechWorkerRunning = false
                    self.closeProgress(); self.entries = updated; self.setBusy(false); self.showTranscript(entry)
                }
            } catch {
                if speakerSource != nil || !selected.segments.isEmpty { entry.segments = selected.segments; entry.speakerCount = selected.speakerCount }
                entry.status = speakerSource == nil ? "failed" : selected.status
                try? store.save(entry)
                await MainActor.run { [entry] in
                    guard let self else { return }
                    Self.speechWorkerRunning = false
                    let cancelled = self.cancelRequested
                    self.closeProgress(); self.setBusy(false)
                    self.entries = self.store.list(); self.showTranscript(entry)
                    if speakerSource == nil {
                        self.message(L.s(cancelled ? "op_transcription_cancelled" : "op_transcription_incomplete"),
                                     L.s(cancelled ? "op_transcription_retry" : "op_transcription_error_detail"))
                    }
                }
            }
        }
    }

    // MARK: Models

    func models() {
        if recorder != nil || working || importing { return }
        if speechModels.ready {
            dialog = MDialog(title: L.s("op_models_ready"), items: [
                DialogAction(title: L.s("op_about_models")) { self.message(L.s("op_on_device"), L.s("op_models_detail")) },
                DialogAction(title: L.s("op_verify_files")) { if !self.working && !self.importing { self.downloadModels(nil) } },
                DialogAction(title: L.s("op_licenses")) { self.showLicenses() },
            ], buttons: [DialogAction(title: L.s("op_close"))])
            return
        }
        offerDownload(nil)
    }

    private func offerDownload(_ recordingId: String?) {
        let remaining = speechModels.remainingBytes, total = speechModels.totalBytes
        dialog = MDialog(title: L.s("op_enable_transcription"), message: L.s("op_download_detail", SpeechModels.mb(remaining)),
                         neutral: DialogAction(title: L.s("op_licenses")) { self.showLicenses() },
                         buttons: [DialogAction(title: L.s("op_later")),
                                   DialogAction(title: remaining < total ? L.s("op_resume_download") : L.s("op_download_size", SpeechModels.mb(total))) {
                                       self.downloadModels(recordingId)
                                   }])
    }

    private func downloadModels(_ recordingId: String?) {
        showProgress(L.s("op_downloading_models"), L.s("op_connecting"))
        progress?.fraction = 0
        let models = speechModels
        job = Task.detached(priority: .userInitiated) { [weak self] in
            var last = Date.distantPast
            do {
                try await models.download { completed, total in
                    let now = Date()
                    guard now.timeIntervalSince(last) > 0.25 || completed == total else { return }
                    last = now
                    Task { @MainActor in
                        guard let self, self.progress?.cancelling == false else { return }
                        self.progress?.text = L.s("op_download_progress", completed / 1_000_000, total / 1_000_000, completed * 100 / total)
                        self.progress?.fraction = Double(completed) / Double(total)
                    }
                }
                await MainActor.run {
                    guard let self else { return }
                    self.closeProgress(); self.setBusy(false); self.refreshModels()
                    if let recordingId { self.transcribe(recordingId) }
                    else { self.message(L.s("op_models_downloaded"), L.s("op_models_downloaded_detail")) }
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    let cancelled = self.cancelRequested
                    self.closeProgress(); self.setBusy(false); self.refreshModels()
                    self.message(L.s(cancelled ? "op_download_paused" : "op_download_incomplete"),
                                 cancelled ? L.s("op_download_resume_detail") : (error as? VoiceSpaceError)?.message ?? L.s("op_download_error"))
                }
            }
        }
    }

    func showLicenses() {
        let names = ["gigaam-MIT", "nemotron-OpenMDW-1.1", "onnxruntime-MIT", "Apache-2.0"]
        let texts = names.compactMap { Bundle.main.url(forResource: $0, withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } }
        if texts.count == names.count { message(L.s("op_model_licenses"), texts.joined(separator: "\n\n")) }
        else { message(L.s("op_licenses"), "GigaAM: MIT · github.com/salute-developers/GigaAM\nNemotron: OpenMDW-1.1 · openmdw.ai/license/1-1/\nONNX Runtime: MIT · github.com/microsoft/onnxruntime") }
    }

    // MARK: Progress

    private func showProgress(_ title: String, _ text: String) {
        working = true; cancelRequested = false; releasePlayer(); setBusy(true)
        progress = WorkspaceProgress(title: title, text: text)
        beginBackgroundTime()
    }

    private func beginBackgroundTime() {
        if background == .invalid {
            background = UIApplication.shared.beginBackgroundTask(withName: "voicespace-speech") { [weak self] in
                Task { @MainActor in self?.cancelJob() }
            }
        }
    }

    func cancelJob() {
        cancelRequested = true
        if progress != nil { progress?.cancelling = true; progress?.text = L.s("op_cancelling") }
        job?.cancel()
    }

    private func closeProgress() {
        working = false
        progress = nil
        job = nil
        if background != .invalid { UIApplication.shared.endBackgroundTask(background); background = .invalid }
    }

    /// Android onPause: recording stops unless background recording is enabled.
    func sceneBackgrounded() {
        if recorder != nil && !BackgroundRecording.enabled { finishRecording() }
        releasePlayer()
    }
}

extension WorkspaceModel: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in if self.player === player { self.releasePlayer() } }
    }
}

/// Settings > Recording in the background (Android RecordingService preferences). Off by default.
enum BackgroundRecording {
    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "background.record") }
        set { UserDefaults.standard.set(newValue, forKey: "background.record") }
    }
}

extension Recording {
    /// LibraryPage.state
    enum Kind { case text, audio, processing, noSpeech, unfinished }
    var kind: Kind {
        if status == "processing" { return .processing }
        if !segments.isEmpty { return .text }
        if status == "no_speech" { return .noSpeech }
        return status == "failed" ? .unfinished : .audio
    }

    static func speakerName(_ speaker: String) -> String {
        if speaker.isEmpty { return L.s("ws_speech") }
        if speaker.allSatisfy(\.isNumber) { return L.s("ws_speaker", speaker) }
        if speaker.hasPrefix("Спикеры ") { return L.s("ws_speakers", String(speaker.dropFirst(8))) }
        return speaker
    }

    var exportHeader: String {
        var text = title.trimmingCharacters(in: .whitespaces)
        if createdAt > 0 {
            let formatter = DateFormatter(); formatter.locale = L.locale
            formatter.dateStyle = .medium; formatter.timeStyle = .short
            text += (text.isEmpty ? "" : "\n") + formatter.string(from: Date(timeIntervalSince1970: Double(createdAt) / 1000))
        }
        return text.isEmpty ? "" : text + "\n\n"
    }

    var exportText: String {
        segments.compactMap { segment in
            let text = segment.text.trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : "[\(Format.clock(segment.startMs))] \(Recording.speakerName(segment.speaker)): \(text)"
        }.map { $0 + "\n" }.joined()
    }
}
