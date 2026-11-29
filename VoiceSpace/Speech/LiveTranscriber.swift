import Foundation

/// Reads only published PCM samples. One reusable ASR session, bounded memory, no audio queue.
final class LiveTranscriber {
    struct Update {
        let segments: [Segment]
        let speakers: Int
        let speakerFailed: Bool
    }

    private let audio: URL
    private let available: () -> Int64
    private let lock = NSLock()
    private var finishedFlag = false
    private var words: [Segment] = []
    private var turns: [NemotronDiarizer.Turn] = []
    private var speakerFailed = false

    init(audio: URL, available: @escaping () -> Int64) { self.audio = audio; self.available = available }

    var finished: Bool { lock.withLock { finishedFlag } }
    func finish() { lock.withLock { finishedFlag = true } }

    private func publish(_ chunk: [Segment]?, _ timeline: [NemotronDiarizer.Turn]?, failed: Bool, output: (Update) -> Void) {
        let update: Update? = lock.withLock {
            if let chunk { words += chunk }
            if let timeline { turns = timeline }
            speakerFailed = speakerFailed || failed
            var labeled = words
            guard let speakers = try? SpeakerAlignment.assign(&labeled, turns: turns) else { return nil }
            words = labeled
            return Update(segments: TranscriptionPipeline.group(labeled), speakers: speakers, speakerFailed: speakerFailed)
        }
        if let update { output(update) }
    }

    /// Runs ASR and speaker following concurrently; cancel the calling task to stop both.
    func runLive(models: URL, output: @escaping @Sendable (Update) -> Void) async throws {
        let speakers = Task.detached(priority: .userInitiated) { [self] in
            do {
                let diarizer = try NemotronDiarizer(modelDirectory: models)
                defer { diarizer.close() }
                try await withTaskCancellationHandler {
                    try await diarizer.follow(wav: audio, finished: { self.finished },
                                              listener: { self.publish(nil, $0, failed: false, output: output) })
                } onCancel: { diarizer.cancel() }
            } catch {
                if !Task.isCancelled { publish(nil, nil, failed: true, output: output) }
            }
        }
        do {
            try await withTaskCancellationHandler {
                try await run(models: models) { self.publish($0, nil, failed: false, output: output) }
            } onCancel: { speakers.cancel() }
            _ = await speakers.result // On normal stop both independent readers must drain the tail.
        } catch {
            speakers.cancel()
            _ = await speakers.result
            throw error
        }
    }

    func run(models: URL, output: ([Segment]) -> Void) async throws {
        let recognizer = try GigaAmRecognizer(modelDirectory: models)
        defer { recognizer.close() }
        try await run(decode: { try recognizer.recognize($0, progress: nil) }, output: output)
    }

    func run(decode: ([Float]) throws -> [Segment], output: ([Segment]) -> Void) async throws {
        var cursor: Int64 = 0
        var nextCheck = AsrBoundary.liveMin
        let input = try FileHandle(forReadingFrom: audio)
        defer { try? input.close() }
        while true {
            try Task.checkCancellation()
            // Read finish before available, so stop's final sample publication is visible.
            let ending = finished
            let remaining = available() - cursor
            if remaining < Int64(nextCheck) && !ending { try await Task.sleep(nanoseconds: 100_000_000); continue }
            if remaining <= 0 && ending { return }
            var length = Int(min(Int64(AsrBoundary.liveMax), remaining))
            try input.seek(toOffset: UInt64(44 + cursor * 2))
            let data = try input.read(upToCount: length * 2) ?? Data()
            guard data.count == length * 2 else { throw VoiceSpaceError("Truncated recording") }
            var pcm = [Float](repeating: 0, count: length)
            data.withUnsafeBytes { raw in
                let values = raw.bindMemory(to: Int16.self)
                for i in 0..<length { pcm[i] = Float(Int16(littleEndian: values[i])) / 32768 }
            }
            // Prefer a quiet boundary near the end; consume every sample exactly once.
            let cut = try AsrBoundary.liveEnd(pcm, available: remaining, finished: ending)
            if cut == 0 { nextCheck = min(AsrBoundary.liveMax, length + AsrBoundary.rate / 2); continue }
            nextCheck = AsrBoundary.liveMin
            if cut < length { length = cut; pcm = Array(pcm[0..<cut]) }
            var words = try decode(pcm)
            let shift = cursor * 1000 / 16000
            for i in words.indices { words[i].startMs += shift; words[i].endMs += shift }
            try Task.checkCancellation()
            if !words.isEmpty { output(words) }
            cursor += Int64(length)
        }
    }
}
