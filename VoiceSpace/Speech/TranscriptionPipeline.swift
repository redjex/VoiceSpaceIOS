import Foundation

/// Local ASR then diarization; no fixed speaker count or invented timestamp alignment.
enum TranscriptionPipeline {
    static func process(_ entry: inout Recording, models: URL, cache: URL, progress: @escaping (String) -> Void,
                        partial: (([Segment]) -> Void)? = nil) async throws {
        progress(L.s("op_reading_audio"))
        let scratch = try PcmChunks(cache: cache)
        defer { scratch.close() }
        let feed = PcmChunks.Feed()
        guard let source = entry.audioURL else { throw VoiceSpaceError("No audio file") }
        // Decoding only has to stay ahead of recognition, so the model loads and the first chunk starts meanwhile.
        let decoder = Task.detached(priority: .userInitiated) {
            do { try AudioDecoder.decode(source, to: scratch.url, feed: feed); feed.finish(nil) } catch { feed.finish(error) }
        }
        defer { decoder.cancel() }
        try await withTaskCancellationHandler {
            try await processDecoded(&entry, models: models, audio: scratch.url, feed: feed, progress: progress, partial: partial)
        } onCancel: { decoder.cancel() }
        _ = await decoder.result
    }

    private static func processDecoded(_ entry: inout Recording, models: URL, audio: URL, feed: PcmChunks.Feed,
                                       progress: @escaping (String) -> Void, partial: (([Segment]) -> Void)?) async throws {
        var words: [Segment] = []
        _ = try feed.await(1) // An unreadable file fails here, before any model is loaded.
        let recognizing = L.s("op_recognizing_russian")
        progress(recognizing)
        let recognizer = try GigaAmRecognizer(modelDirectory: models)
        defer { recognizer.close() }
        try PcmChunks.forEach(audio, feed: feed) { chunk, offset, total in
            var recognized = try recognizer.recognize(chunk, progress: nil)
            let shift = offset * 1000 / Int64(AsrBoundary.rate)
            for i in recognized.indices { recognized[i].startMs += shift; recognized[i].endMs += shift }
            words += recognized
            if let partial, !recognized.isEmpty { partial(group(words)) }
            progress(total > 0 ? "ASR: \((offset + Int64(chunk.count)) * 100 / total)%" : recognizing)
        }
        try Task.checkCancellation()
        entry.speakerCount = 0
        if words.isEmpty { entry.segments = []; entry.status = "no_speech"; return }
        let turns: [NemotronDiarizer.Turn]
        do {
            let diarizer = try NemotronDiarizer(modelDirectory: models)
            defer { diarizer.close() }
            progress(L.s("op_separating_speakers"))
            turns = try await withTaskCancellationHandler {
                try diarizer.diarize(file: audio, progress: progress)
            } onCancel: { diarizer.cancel() }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            entry.segments = group(words); entry.status = "speaker_error"; return
        }
        entry.speakerCount = try SpeakerAlignment.assign(&words, turns: turns)
        entry.segments = group(words)
        entry.status = "completed"
    }

    static func assignSpeakers(_ words: inout [Segment], turns: [NemotronDiarizer.Turn]) throws -> Int {
        try SpeakerAlignment.assign(&words, turns: turns)
    }

    static func group(_ words: [Segment]) -> [Segment] {
        var result: [Segment] = []
        for word in words {
            let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            if let current = result.last, current.speaker == word.speaker, word.startMs - current.endMs <= 900,
               word.endMs - current.startMs <= 6000, let tail = current.text.last, !".!?…".contains(tail) {
                result[result.count - 1].endMs = max(current.endMs, word.endMs)
                result[result.count - 1].text += (",.:;!?…".contains(text.first!) ? "" : " ") + text
            } else {
                result.append(Segment(startMs: word.startMs, endMs: word.endMs, speaker: word.speaker, text: text))
            }
        }
        return result
    }
}

/// Speaker-only pass. Never mutate the saved transcript while inference is in flight.
enum RecordedSpeakers {
    static let header = 44

    static func apply(_ entry: inout Recording, source: [Segment], models: URL, cache: URL,
                      progress: @escaping (String) -> Void) async throws -> Bool {
        guard let audio = entry.audioURL else { throw VoiceSpaceError("No audio file") }
        let diarizer = try NemotronDiarizer(modelDirectory: models)
        defer { diarizer.close() }
        let turns: [NemotronDiarizer.Turn] = try await withTaskCancellationHandler {
            // The app's own recordings already are the decoder's output behind a fixed header: read them in place.
            if recorderWav(audio) { return try diarizer.diarize(file: audio, dataOffset: header, progress: progress) }
            let scratch = try PcmChunks(cache: cache)
            defer { scratch.close() }
            try AudioDecoder.decode(audio, to: scratch.url)
            return try diarizer.diarize(file: scratch.url, progress: progress)
        } onCancel: { diarizer.cancel() }
        return try applyTurns(&entry, source: source, turns: turns)
    }

    /// Exactly what PcmRecorder finalizes: 16 kHz mono PCM16, and long enough for the decoder to accept.
    static func recorderWav(_ audio: URL) -> Bool {
        let size = ((try? FileManager.default.attributesOfItem(atPath: audio.path))?[.size] as? NSNumber)?.int64Value ?? 0
        let data = size - Int64(header)
        guard data >= 3200, data <= Int64(Int32.max), data & 1 == 0,
              let handle = try? FileHandle(forReadingFrom: audio) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: header)) == PcmRecorder.header(data)
    }

    static func applyTurns(_ entry: inout Recording, source: [Segment], turns: [NemotronDiarizer.Turn]) throws -> Bool {
        var labeled = source.map { Segment(startMs: $0.startMs, endMs: $0.endMs, speaker: "", text: $0.text) }
        let count = try SpeakerAlignment.assign(&labeled, turns: turns)
        if count == 0 { return false }
        entry.segments = TranscriptionPipeline.group(labeled)
        entry.speakerCount = count
        return true
    }
}
