import AVFoundation
import SwiftUI
import UIKit

/// Port of RecordingsActivity: recording with live transcription, import, playback, processing, and cloud sync.
@MainActor
final class WorkspaceModel: NSObject, ObservableObject {
    /// Process-wide serial ownership: a second native job never starts over the first.
    private static var speechWorkerRunning = false

    @Published var userName: String
    @Published var avatarUrl: String?
    @Published private(set) var local: Bool
    @Published private(set) var entries: [Recording] = []
    @Published private(set) var recording = false
    @Published private(set) var elapsedMs: Int64 = 0
    @Published private(set) var busy = false
    @Published private(set) var modelsReady = false
    @Published private(set) var modelStatus = ""
    @Published private(set) var modelTotalText = ""
    @Published private(set) var modelRemainingText = ""
    @Published private(set) var modelPartial = false
    @Published private(set) var modelDownloading = false
    @Published private(set) var modelCancelling = false
    @Published private(set) var modelDownloadPercent = 0
    @Published private(set) var modelDownloadDetail = ""
    @Published private(set) var modelNotice = ""
    @Published private(set) var modelNoticeError = false
    @Published private(set) var playback = false
    /// Recording shown in the Live chat (live or opened from the library).
    @Published private(set) var transcript: Recording?
    @Published private(set) var liveStatus = ""
    @Published var tab = 0
    @Published var subPage: Int = {
        #if DEBUG
        return UserDefaults.standard.integer(forKey: "VSPage")
        #else
        return 0
        #endif
    }()
    @Published var bannerTitle = ""
    @Published var bannerMessage = ""
    @Published private(set) var exportTitle = ""
    @Published private(set) var exportBody = ""
    @Published private(set) var exportStatus = ""
    @Published private(set) var exportStatusError = false
    @Published var exportPayload: ExportPayload?
    @Published var shareText: String?
    @Published private(set) var accountStatus = ""
    @Published private(set) var accountStatusError = false

    var onConfirmSignOut: () -> Void = {}
    var onOpenLogin: () -> Void = {}

    private let store: RecordingStore
    private let speechModels: SpeechModels
    private let cloudSync = CloudSync()
    private var syncUserId: String?
    private var syncToken: String?
    private var subParent = 0
    private var pendingRecordingId: String?
    private var recorder: PcmRecorder?
    private var active: Recording?
    private var live: LiveTranscriber?
    private var liveFailed = false
    private var liveSpeakerFailed = false
    private var lastAutosaveMs: Int64 = 0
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

    init(displayName: String, avatarUrl: String?, local: Bool, userId: String? = nil, token: String? = nil) throws {
        self.local = local
        userName = displayName.trimmingCharacters(in: .whitespaces)
        self.avatarUrl = avatarUrl
        syncUserId = local ? nil : userId
        syncToken = local ? nil : token
        store = try RecordingStore()
        speechModels = try SpeechModels()
        super.init()
        entries = Self.speechWorkerRunning ? store.list() : store.recoverInterrupted()
        refreshModels()
    }

    var displayName: String {
        if local { return L.s("op_local_account") }
        return userName.isEmpty ? L.s("ws_account") : userName
    }
    var isBusy: Bool { busy }
    var isWorkspaceBusy: Bool { busy || recording }

    // MARK: Account & Sync

    func setAccount(displayName: String, avatarUrl: String?, local: Bool, userId: String? = nil, token: String? = nil) {
        self.local = local
        userName = displayName.trimmingCharacters(in: .whitespaces)
        self.avatarUrl = avatarUrl
        syncUserId = local ? nil : userId
        syncToken = local ? nil : token
        if local {
            cloudSync.cancel()
        } else {
            triggerSync()
        }
    }

    func triggerSync() {
        guard !local, let userId = syncUserId, !userId.isEmpty, let token = syncToken, !token.isEmpty else { return }
        cloudSync.syncAsync(store: store, userId: userId, token: token) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.entries = self.store.list()
            }
        }
    }

    func cancelSync() {
        cloudSync.cancel()
    }

    // MARK: Banner & Sub-page Navigation

    func showBanner(_ title: String, _ text: String) {
        bannerTitle = title
        bannerMessage = text
    }

    func dismissBanner() {
        bannerTitle = ""
        bannerMessage = ""
    }

    func message(_ title: String, _ text: String) {
        showBanner(title, text)
    }

    func openPage(_ value: Int) {
        if subPage == value { return }
        subParent = subPage
        withAnimation(AppTheme.shared.motion ? .easeOut(duration: 0.22) : nil) { subPage = value }
    }

    func closePage() {
        let target = subParent
        subParent = 0
        withAnimation(AppTheme.shared.motion ? .easeOut(duration: 0.22) : nil) { subPage = target }
    }

    func resetPages(animated: Bool = false) {
        subParent = 0
        if animated {
            withAnimation(AppTheme.shared.motion ? .easeOut(duration: 0.22) : nil) { subPage = 0 }
        } else {
            subPage = 0
        }
    }

    func openModelsPage(recordingId: String? = nil) {
        pendingRecordingId = recordingId
        if !modelDownloading {
            modelNotice = ""
            modelNoticeError = false
        }
        refreshModels()
        openPage(SettingsPages.models)
    }

    func openExportPage(title: String, body: String) {
        let trimmed = title.trimmingCharacters(in: .whitespaces)
        exportTitle = trimmed.isEmpty ? L.s("op_new_recording") : trimmed
        exportBody = body
        exportStatus = ""
        exportStatusError = false
        openPage(SettingsPages.export)
    }

    func openAccountPage() {
        accountStatus = ""
        accountStatusError = false
        openPage(SettingsPages.account)
    }

    func triggerAccountConfirm() {
        if working || importing || recorder != nil {
            accountStatus = L.s("op_account_wait")
            accountStatusError = true
            return
        }
        if local {
            onOpenLogin()
        } else {
            onConfirmSignOut()
        }
    }

    func refreshModels() {
        let total = speechModels.totalBytes
        let remaining = speechModels.remainingBytes
        modelsReady = speechModels.ready
        modelStatus = speechModels.storageSummary
        modelTotalText = SpeechModels.mb(total)
        modelRemainingText = SpeechModels.mb(remaining)
        modelPartial = remaining < total && remaining > 0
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
        if !speechModels.ready { openModelsPage(recordingId: nil); return }
        if Self.speechWorkerRunning { message(L.s("op_models_busy"), L.s("op_wait_processing")); return }
        var entry = store.create(title: L.s("op_new_recording"), extension: ".wav")
        entry.status = "recording"
        lastAutosaveMs = 0
        guard let audioURL = entry.audioURL else {
            message(L.s("op_microphone_unavailable"), L.s("op_check_microphone"))
            return
        }
        let capture = PcmRecorder()
        do {
            try store.save(entry)
            try capture.start(audioURL)
        } catch {
            _ = try? capture.stop()
            try? FileManager.default.removeItem(at: audioURL)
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
        let elapsed = recorder.elapsedMs
        if var current = active, elapsed - lastAutosaveMs >= 5000 {
            if let shown = transcript, shown.id == current.id {
                current.segments = shown.segments
                current.speakerCount = shown.speakerCount
            }
            current.durationMs = elapsed
            active = current
            lastAutosaveMs = elapsed
            try? store.save(current)
        }
        elapsedMs = elapsed
    }

    private func startLive(_ start: Recording, capture: PcmRecorder) {
        guard let audioURL = start.audioURL else { return }
        liveFailed = false
        liveSpeakerFailed = false
        let session = LiveTranscriber(audio: audioURL, available: { capture.samplesAvailable })
        live = session
        showLive(start, status: L.s("op_live_loading"))
        cancelRequested = false
        let models = speechModels.directory, store = store
        Self.speechWorkerRunning = true
        job = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                try await session.runLive(models: models) { update in
                    Task { @MainActor in
                        guard let self, self.live === session, var entry = self.transcript, entry.id == start.id else { return }
                        entry.segments = update.segments
                        entry.speakerCount = update.speakers
                        entry.durationMs = max(entry.durationMs, capture.elapsedMs)
                        self.lastAutosaveMs = entry.durationMs
                        if self.active?.id == start.id { self.active = entry }
                        self.liveSpeakerFailed = update.speakerFailed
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
                    if let shown = self.transcript, shown.id == start.id {
                        entry.segments = shown.segments
                        entry.speakerCount = shown.speakerCount
                        entry.durationMs = max(entry.durationMs, shown.durationMs)
                    }
                    entry.status = self.liveFailed || self.cancelRequested ? "failed" : entry.segments.isEmpty ? "no_speech"
                        : self.liveSpeakerFailed || entry.speakerCount == 0 ? "speaker_error" : "completed"
                    do { try self.store.save(entry) } catch { self.message(L.s("op_text_save_error"), L.s("op_text_save_detail")) }
                    self.entries = self.store.list(); self.setBusy(false)
                    self.showTranscript(entry)
                    self.triggerSync()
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
            lastAutosaveMs = saved.durationMs
            if let shown = transcript, shown.id == saved.id {
                saved.segments = shown.segments
                saved.speakerCount = shown.speakerCount
            }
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

    // MARK: Import / Export

    func importAudio(_ result: Result<URL, Error>) {
        guard case .success(let url) = result, recorder == nil, !importing, !working else { return }
        importing = true; setBusy(true)
        let store = store
        let fallback = L.s("op_imported_recording")
        Task.detached {
            var entry = store.create(title: fallback, extension: ".audio")
            guard var targetURL = entry.audioURL else {
                await MainActor.run {
                    self.importing = false; self.setBusy(false)
                    self.message(L.s("op_import_error"), L.s("op_import_error_detail"))
                }
                return
            }
            do {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                entry.title = url.lastPathComponent
                let ext = url.pathExtension.lowercased()
                if ext.range(of: "^[a-z0-9]{1,5}$", options: .regularExpression) != nil {
                    targetURL = targetURL.deletingPathExtension().appendingPathExtension(ext)
                    entry.audioURL = targetURL
                }
                let input = try FileHandle(forReadingFrom: url)
                defer { try? input.close() }
                FileManager.default.createFile(atPath: targetURL.path, contents: nil)
                let output = try FileHandle(forWritingTo: targetURL)
                defer { try? output.close() }
                var total = 0
                while let chunk = try input.read(upToCount: 65536), !chunk.isEmpty {
                    total += chunk.count
                    if total > 256 * 1024 * 1024 || Task.isCancelled { throw VoiceSpaceError("Audio too large") }
                    try output.write(contentsOf: chunk)
                }
                let duration = try await AVURLAsset(url: targetURL).load(.duration)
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
                try? FileManager.default.removeItem(at: targetURL)
                await MainActor.run {
                    self.importing = false; self.setBusy(false)
                    self.message(L.s("op_import_error"), L.s("op_import_error_detail"))
                }
            }
        }
    }

    func triggerExportShare() {
        shareText = exportBody
    }

    func triggerExportFile() {
        let name = exportTitle.trimmingCharacters(in: .whitespaces)
        let sanitized = (name.isEmpty ? L.s("op_new_recording") : name)
            .replacingOccurrences(of: "[\\\\/:*?\"<>|]", with: "_", options: .regularExpression)
        exportPayload = ExportPayload(name: sanitized, text: exportBody)
    }

    func setExportStatus(_ status: String, error: Bool) {
        exportStatus = status
        exportStatusError = error
    }

    // MARK: Library and Playback

    func openRecording(_ id: String) {
        guard recorder == nil else { return }
        releasePlayer()
        guard let entry = store.list().first(where: { $0.id == id }) else { return }
        showTranscript(entry)
        let pending = entry.hasAudio && (entry.segments.isEmpty ? entry.status != "no_speech" && entry.durationMs > 0 : entry.status == "speaker_error")
        if pending && !working && !importing && speechModels.ready {
            processRecording(entry, speakerSource: entry.hasCompleteText ? entry.segments : nil)
        }
    }

    func leaveTranscript() { releasePlayer() }

    func playRecording(_ id: String, from positionMs: Int64) {
        guard recorder == nil, let entry = store.list().first(where: { $0.id == id }) else { return }
        if player != nil && playingId == id && positionMs == 0 { releasePlayer(); return }
        releasePlayer()
        guard entry.hasAudio, let audioURL = entry.audioURL else {
            message(L.s("op_playback_error"), L.s("op_audio_unsupported"))
            return
        }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
            let player = try AVAudioPlayer(contentsOf: audioURL)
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
        guard selected.hasAudio else { return }
        guard speechModels.ready else { openModelsPage(recordingId: selected.id); return }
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
                    var partialEntry = entry
                    try await TranscriptionPipeline.process(&entry, models: models, cache: cache, progress: report) { segments in
                        partialEntry.segments = segments
                        try? store.save(partialEntry)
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
                    self.finishJob(); self.entries = updated; self.setBusy(false); self.showTranscript(entry)
                    self.triggerSync()
                }
            } catch {
                if speakerSource != nil || !selected.segments.isEmpty { entry.segments = selected.segments; entry.speakerCount = selected.speakerCount }
                entry.status = speakerSource == nil ? "failed" : selected.status
                try? store.save(entry)
                await MainActor.run { [entry] in
                    guard let self else { return }
                    Self.speechWorkerRunning = false
                    let cancelled = self.cancelRequested
                    self.finishJob(); self.setBusy(false)
                    self.entries = self.store.list(); self.showTranscript(entry)
                    if speakerSource == nil {
                        self.message(L.s(cancelled ? "op_transcription_cancelled" : "op_transcription_incomplete"),
                                     L.s(cancelled ? "op_transcription_retry" : "op_transcription_error_detail"))
                    }
                }
            }
        }
    }

    // MARK: Models Download

    func startModelDownload() {
        guard recorder == nil, !working, !importing else { return }
        let recordingId = pendingRecordingId
        working = true
        cancelRequested = false
        releasePlayer()
        setBusy(true)
        modelDownloading = true
        modelCancelling = false
        modelDownloadPercent = 0
        modelDownloadDetail = L.s("op_connecting")
        modelNotice = ""
        modelNoticeError = false
        beginBackgroundTime()
        let models = speechModels
        job = Task.detached(priority: .userInitiated) { [weak self] in
            var last = Date.distantPast
            do {
                try await models.download { completed, total in
                    let now = Date()
                    guard now.timeIntervalSince(last) > 0.25 || completed == total else { return }
                    last = now
                    let pct = Int(completed * 100 / max(Int64(1), total))
                    Task { @MainActor [weak self] in
                        guard let self, !self.cancelRequested else { return }
                        self.modelDownloadPercent = max(0, min(100, pct))
                        self.modelDownloadDetail = L.s("op_download_progress", completed / 1_000_000, total / 1_000_000, pct)
                    }
                }
                await MainActor.run {
                    guard let self else { return }
                    self.finishJob()
                    self.setBusy(false)
                    self.modelDownloading = false
                    self.modelCancelling = false
                    self.modelDownloadPercent = 100
                    self.modelDownloadDetail = ""
                    self.refreshModels()
                    self.modelNotice = L.s("op_models_downloaded_detail")
                    self.modelNoticeError = false
                    self.pendingRecordingId = nil
                    if let recordingId {
                        self.resetPages(animated: false)
                        self.transcribe(recordingId)
                    }
                }
            } catch {
                await MainActor.run {
                    guard let self else { return }
                    let cancelled = self.cancelRequested
                    self.finishJob()
                    self.setBusy(false)
                    self.modelDownloading = false
                    self.modelCancelling = false
                    self.modelDownloadPercent = self.speechModels.ready ? 100 : 0
                    self.modelDownloadDetail = ""
                    self.refreshModels()
                    self.modelNotice = cancelled
                        ? L.s("op_download_resume_detail")
                        : ((error as? VoiceSpaceError)?.message ?? L.s("op_download_error"))
                    self.modelNoticeError = !cancelled
                }
            }
        }
    }

    func cancelModelDownload() {
        guard working else { return }
        cancelJob()
        modelCancelling = true
        modelDownloadDetail = L.s("op_cancelling")
    }

    // MARK: Background & Job Lifecycle

    private func beginBackgroundTime() {
        if background == .invalid {
            background = UIApplication.shared.beginBackgroundTask(withName: "voicespace-speech") { [weak self] in
                Task { @MainActor in self?.cancelJob() }
            }
        }
    }

    func cancelJob() {
        cancelRequested = true
        if modelDownloading {
            modelCancelling = true
            modelDownloadDetail = L.s("op_cancelling")
        }
        job?.cancel()
    }

    private func finishJob() {
        working = false
        job = nil
        if background != .invalid { UIApplication.shared.endBackgroundTask(background); background = .invalid }
    }

    /// Android onPause/onStop: stop recording unless background recording is enabled; save duration when continuing in background.
    func sceneBackgrounded() {
        if recorder != nil && !BackgroundRecording.enabled {
            finishRecording()
        } else if let recorder, var current = active {
            if let shown = transcript, shown.id == current.id {
                current.segments = shown.segments
                current.speakerCount = shown.speakerCount
            }
            current.durationMs = recorder.elapsedMs
            active = current
            lastAutosaveMs = current.durationMs
            try? store.save(current)
        }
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
