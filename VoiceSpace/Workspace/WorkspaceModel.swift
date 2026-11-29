import AVFoundation
import SwiftUI
import UIKit

struct WorkspaceProgress {
    var title: String
    var text: String
    var fraction: Double?
    var cancelling = false
}

/// Local-first recording workspace. No microphone use before a user tap.
@MainActor
final class WorkspaceModel: NSObject, ObservableObject {
    /// Process-wide serial ownership: a second native job never starts over the first.
    private static var speechWorkerRunning = false

    let owner: String
    let localMode: Bool
    let displayName: String
    @Published private(set) var entries: [Recording] = []
    @Published private(set) var recording = false
    @Published private(set) var elapsedMs: Int64 = 0
    @Published private(set) var amplitude: Float = 0
    @Published private(set) var busy = false
    @Published private(set) var modelsReady = false
    @Published private(set) var modelStatus = ""
    @Published private(set) var playingId: String?
    @Published var transcriptId: String?
    @Published var dialog: MDialog?
    @Published var progress: WorkspaceProgress?
    @Published var importing = false

    private let store: RecordingStore
    private let speechModels: SpeechModels
    private var recorder: PcmRecorder?
    private var active: Recording?
    private var meter: Timer?
    private var player: AVAudioPlayer?
    private var job: Task<Void, Never>?
    private var background: UIBackgroundTaskIdentifier = .invalid

    init(owner: String, displayName: String, local: Bool) throws {
        self.owner = owner
        localMode = local
        self.displayName = displayName.trimmingCharacters(in: .whitespaces).isEmpty ? "Ваш аккаунт" : displayName
        store = try RecordingStore(owner: owner, local: local)
        speechModels = try SpeechModels()
        super.init()
        if !Self.speechWorkerRunning { store.recoverInterrupted() }
        entries = store.list()
        refreshModels()
    }

    var transcript: Recording? { entries.first { $0.id == transcriptId } }
    var working: Bool { progress != nil }

    private func refreshModels() {
        modelsReady = speechModels.ready
        modelStatus = speechModels.storageSummary
    }

    func message(_ title: String, _ text: String) {
        dialog = MDialog(title: title, message: text, buttons: [DialogAction(title: "Понятно")])
    }

    // MARK: Recording

    func record() {
        guard !importing, !working else { return }
        if recorder != nil { finishRecording(); return }
        releasePlayer()
        switch AVAudioApplication.shared.recordPermission {
        case .granted: startRecording()
        case .undetermined:
            AVAudioApplication.requestRecordPermission { granted in
                Task { @MainActor in
                    if granted { self.startRecording() }
                    else { self.message("Нужен доступ к микрофону", "Разрешите запись в настройках приложения или импортируйте готовый аудиофайл.") }
                }
            }
        default:
            message("Нужен доступ к микрофону", "Разрешите запись в настройках приложения или импортируйте готовый аудиофайл.")
        }
    }

    private func startRecording() {
        guard recorder == nil else { return }
        var entry = store.create(title: "Новая запись", extension: ".wav")
        entry.status = "recording"
        let recorder = PcmRecorder()
        do {
            try store.save(entry)
            try recorder.start(entry.audioURL)
        } catch {
            _ = try? recorder.stop()
            try? FileManager.default.removeItem(at: entry.audioURL)
            try? FileManager.default.removeItem(at: store.directory.appendingPathComponent(entry.id + ".json"))
            message("Микрофон недоступен", "Проверьте разрешение на запись и закройте другие приложения, использующие микрофон.")
            return
        }
        self.recorder = recorder
        active = entry
        transcriptId = nil
        recording = true
        UIApplication.shared.isIdleTimerDisabled = true
        meter = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
    }

    private func tick() {
        guard let recorder else { return }
        if !recorder.isRecording { finishRecording(); return }
        elapsedMs = recorder.elapsedMs
        amplitude = recorder.amplitude
    }

    func finishRecording() {
        meter?.invalidate(); meter = nil
        UIApplication.shared.isIdleTimerDisabled = false
        guard let recorder, var saved = active else { return }
        do {
            saved.durationMs = try recorder.stop()
            saved.status = "saved"
            try store.save(saved)
            entries = store.list()
        } catch {
            message("Сохранение прервано", "Аудиофайл оставлен на устройстве. При следующем открытии приложение попробует восстановить запись. Проверьте свободное место.")
        }
        self.recorder = nil
        active = nil
        recording = false
        elapsedMs = 0
        amplitude = 0
    }

    // MARK: Import

    func importAudio(_ result: Result<URL, Error>) {
        guard case .success(let url) = result, recorder == nil, !importing, !working else { return }
        importing = true
        busy = true
        let store = store
        Task.detached {
            let ext = url.pathExtension.lowercased()
            var entry = store.create(title: "Импортированная запись",
                                     extension: ext.range(of: "^[a-z0-9]{1,5}$", options: .regularExpression) != nil ? "." + ext : ".audio")
            do {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                entry.title = url.lastPathComponent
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
                guard duration.seconds.isFinite, entry.durationMs > 0, entry.durationMs <= 3_600_000 else {
                    throw VoiceSpaceError("Unsupported duration")
                }
                entry.status = "awaiting_models"
                try store.save(entry)
                let updated = store.list()
                await MainActor.run { [entry] in
                    self.importing = false; self.busy = false
                    self.entries = updated
                    self.transcriptId = entry.id
                }
            } catch {
                try? FileManager.default.removeItem(at: entry.audioURL)
                await MainActor.run {
                    self.importing = false; self.busy = false
                    self.message("Не удалось импортировать аудио",
                                 "Не удалось прочитать или сохранить файл. Проверьте доступ к файлу и свободное место. Ограничения импорта: до 1 часа и 256 МБ.")
                }
            }
        }
    }

    // MARK: Navigation and playback

    func open(_ id: String) {
        guard recorder == nil, !busy else { return }
        releasePlayer()
        entries = store.list()
        transcriptId = id
    }

    func leaveTranscript() {
        releasePlayer()
        transcriptId = nil
    }

    func play(_ id: String, from positionMs: Int64) {
        guard recorder == nil, let entry = entries.first(where: { $0.id == id }) else { return }
        if player != nil && playingId == id && positionMs == 0 { releasePlayer(); return }
        releasePlayer()
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
            let player = try AVAudioPlayer(contentsOf: entry.audioURL)
            player.delegate = self
            player.currentTime = Double(max(0, min(positionMs, entry.durationMs))) / 1000
            guard player.play() else { throw VoiceSpaceError("play") }
            self.player = player
            playingId = id
        } catch {
            releasePlayer()
            message("Не удалось воспроизвести", "Формат аудио не поддерживается устройством.")
        }
    }

    func releasePlayer() {
        player?.stop()
        player = nil
        playingId = nil
    }

    // MARK: Transcription

    func transcribe(_ id: String) {
        guard recorder == nil, !importing, !working else { return }
        guard speechModels.ready else { models(); return }
        guard var entry = entries.first(where: { $0.id == id }) else { return }
        if entry.durationMs > 600_000 {
            message("Запись длиннее 10 минут", "В первой версии локальная расшифровка поддерживает записи до 10 минут. Исходное аудио сохранено.")
            return
        }
        showProgress("Обработка на устройстве", "Готовим модели…")
        let store = store, directory = speechModels.directory
        job = Task.detached(priority: .userInitiated) {
            await MainActor.run { Self.speechWorkerRunning = true }
            var failed = false
            do {
                entry.status = "processing"
                try store.save(entry)
                try await TranscriptionPipeline.process(&entry, models: directory) { text in
                    Task { @MainActor in self.updateProgress(text) }
                }
                try Task.checkCancellation()
                try store.save(entry)
            } catch {
                failed = true
                entry.status = "failed"
                try? store.save(entry)
            }
            let updated = store.list()
            await MainActor.run { [entry, failed] in
                Self.speechWorkerRunning = false
                let cancelled = self.progress?.cancelling ?? false
                self.closeProgress()
                self.entries = updated
                self.transcriptId = entry.id
                if failed {
                    self.message(cancelled ? "Расшифровка отменена" : "Расшифровка не завершена",
                                 cancelled ? "Аудио сохранено. Вы можете запустить расшифровку снова."
                                     : "Аудио сохранено. Попробуйте более короткую запись и закройте другие приложения. Моделям требуется много памяти; точность и скорость зависят от устройства.")
                }
            }
        }
    }

    // MARK: Models

    func models() {
        if speechModels.ready {
            dialog = MDialog(title: "Модели готовы", items: [
                DialogAction(title: "О моделях") { self.aboutModels() },
                DialogAction(title: "Проверить файлы") { self.verifyModels() },
                DialogAction(title: "Лицензии") { self.showLicenses() },
            ], buttons: [DialogAction(title: "Закрыть")])
            return
        }
        guard !working, !importing, recorder == nil else { return }
        let remaining = speechModels.remainingBytes, total = speechModels.totalBytes
        dialog = MDialog(title: "Включить расшифровку",
                         message: "Русская речь и спикеры — на устройстве. Аудио не отправляется.\n\nСкачать: \(SpeechModels.mb(remaining)). Дополнительно нужно 101 МБ свободного места.\nЗагрузка с Hugging Face; прерванную можно продолжить.",
                         neutral: DialogAction(title: "Лицензии") { self.showLicenses() },
                         buttons: [DialogAction(title: "Позже"),
                                   DialogAction(title: remaining < total ? "Продолжить загрузку" : "Скачать · " + SpeechModels.mb(total)) { self.downloadModels() }])
    }

    func storageInfo() {
        message("Локальный режим", "Вход в аккаунт не требуется. Записи хранятся только на этом устройстве, отдельно от аккаунтов, и не отправляются на сервер. Интернет нужен для скачивания моделей. Удаление приложения удалит эти записи.")
    }

    func aboutModels() {
        message("Распознавание на устройстве", "GigaAM v3 E2E · русская речь\nNemotron-3 · до 8 спикеров (оценка)\n\nАудио не отправляется. Таймкоды приблизительные. Выберите запись и нажмите «Распознать».")
    }

    func verifyModels() { if !working && !importing { downloadModels() } }

    func downloadModels() {
        showProgress("Загрузка моделей", "Подключаемся к Hugging Face…")
        progress?.fraction = 0
        let models = speechModels
        job = Task.detached(priority: .userInitiated) {
            var last = Date.distantPast
            do {
                try await models.download { completed, total in
                    let now = Date()
                    guard now.timeIntervalSince(last) > 0.25 || completed == total else { return }
                    last = now
                    Task { @MainActor in
                        self.updateProgress("\(completed / 1_000_000) / \(total / 1_000_000) МБ · \(completed * 100 / total)%")
                        if self.progress?.cancelling == false { self.progress?.fraction = Double(completed) / Double(total) }
                    }
                }
                await MainActor.run {
                    self.closeProgress()
                    self.refreshModels()
                    self.message("Модели загружены", "Теперь откройте запись и нажмите «Распознать».")
                }
            } catch {
                await MainActor.run {
                    let cancelled = self.progress?.cancelling ?? false
                    self.closeProgress()
                    self.refreshModels()
                    self.message(cancelled ? "Загрузка приостановлена" : "Загрузка не завершена",
                                 cancelled ? "Скачанная часть сохранена. Продолжите загрузку с главного экрана."
                                     : (error as? VoiceSpaceError)?.message ?? "Не удалось скачать модели. Проверьте подключение и повторите.")
                }
            }
        }
    }

    func showLicenses() {
        let names = ["gigaam-MIT", "nemotron-OpenMDW-1.1", "onnxruntime-MIT", "Apache-2.0"]
        let texts = names.compactMap { name in
            Bundle.main.url(forResource: name, withExtension: "txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) }
        }
        if texts.count == names.count { message("Лицензии моделей и runtime", texts.joined(separator: "\n\n")) }
        else { message("Лицензии", "GigaAM: MIT · github.com/salute-developers/GigaAM\nNemotron: OpenMDW-1.1 · openmdw.ai/license/1-1/\nONNX Runtime: MIT · github.com/microsoft/onnxruntime") }
    }

    // MARK: Progress

    private func showProgress(_ title: String, _ text: String) {
        releasePlayer()
        progress = WorkspaceProgress(title: title, text: text)
        busy = true
        // Ask iOS for extra time if the user switches apps mid-job.
        background = UIApplication.shared.beginBackgroundTask(withName: "voicespace-speech") { [weak self] in
            Task { @MainActor in self?.cancelJob() }
        }
    }

    private func updateProgress(_ text: String) {
        if progress?.cancelling == false { progress?.text = text }
    }

    func cancelJob() {
        guard progress != nil else { return }
        progress?.cancelling = true
        progress?.text = "Отменяем операцию… Текущий расчёт может занять некоторое время."
        job?.cancel()
    }

    private func closeProgress() {
        progress = nil
        busy = importing
        job = nil
        if background != .invalid { UIApplication.shared.endBackgroundTask(background); background = .invalid }
    }

    /// Mirrors Android onPause: recording stops when the app leaves the screen.
    func sceneBackgrounded() {
        if recorder != nil { finishRecording() }
        releasePlayer()
    }
}

extension WorkspaceModel: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in if self.player === player { self.releasePlayer() } }
    }
}
