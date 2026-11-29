import Foundation

/// Local ASR then diarization; no fixed speaker count or invented timestamp alignment.
enum TranscriptionPipeline {
    static func process(_ entry: inout Recording, models: URL, progress: @escaping (String) -> Void) async throws {
        progress("Читаем аудио…")
        let audio = try AudioDecoder.decode(entry.audioURL)
        progress("Распознаём русскую речь…")
        let recognizer = try GigaAmRecognizer(modelDirectory: models)
        var words: [Segment]
        do {
            words = try recognizer.recognize(audio, progress: progress)
            recognizer.close()
        } catch { recognizer.close(); throw error }
        try Task.checkCancellation()
        entry.speakerCount = 0
        if words.isEmpty { entry.segments = []; entry.status = "no_speech"; return }
        let turns: [NemotronDiarizer.Turn]
        do {
            let diarizer = try NemotronDiarizer(modelDirectory: models)
            defer { diarizer.close() }
            progress("Разделяем спикеров…")
            turns = try await withTaskCancellationHandler {
                try diarizer.diarize(audio, progress: progress)
            } onCancel: { diarizer.cancel() }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            if Task.isCancelled { throw CancellationError() }
            entry.segments = group(words); entry.status = "speaker_error"; return
        }
        entry.speakerCount = try assignSpeakers(&words, turns: turns)
        entry.segments = group(words)
        entry.status = "completed"
    }

    /// Sweep time-ordered turns, retaining brief replies and distinguishing hand-offs from overlap.
    static func assignSpeakers(_ words: inout [Segment], turns: [NemotronDiarizer.Turn]) throws -> Int {
        let ordered = turns.sorted { $0.startMs < $1.startMs }
        var candidates: [NemotronDiarizer.Turn] = []
        var speakers: [Int] = []
        var next = 0
        for index in words.indices {
            try Task.checkCancellation()
            let word = words[index]
            candidates.removeAll { $0.endMs <= word.startMs }
            while next < ordered.count && ordered[next].startMs < word.endMs {
                let turn = ordered[next]; next += 1
                if turn.endMs > word.startMs { candidates.append(turn) }
            }
            var coverage = [Int64](repeating: 0, count: 9)
            for turn in candidates where (1...8).contains(turn.speaker) {
                coverage[turn.speaker] += max(0, min(word.endMs, turn.endMs) - max(word.startMs, turn.startMs))
            }
            var primary = 0
            for s in 1...8 where coverage[s] > coverage[primary] { primary = s }
            var active: [Int] = primary != 0 ? [primary] : []
            for turn in candidates {
                guard (1...8).contains(turn.speaker), turn.speaker != primary,
                      Double(coverage[turn.speaker]) >= Double(coverage[primary]) * 0.6 else { continue }
                let overlaps = candidates.contains { main in
                    main.speaker == primary && min(word.endMs, min(main.endMs, turn.endMs)) > max(word.startMs, max(main.startMs, turn.startMs))
                }
                if overlaps && !active.contains(turn.speaker) { active.append(turn.speaker) }
            }
            for s in active where !speakers.contains(s) { speakers.append(s) }
            if active.count == 1 { words[index].speaker = String(active[0]) }
            else if active.count > 1 { words[index].speaker = "Спикеры " + active.sorted().map(String.init).joined(separator: " + ") }
            else { words[index].speaker = "" }
        }
        return speakers.count
    }

    static func group(_ words: [Segment]) -> [Segment] {
        var result: [Segment] = []
        for word in words where !word.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if let current = result.last, current.speaker == word.speaker, word.startMs - current.endMs <= 900,
               word.endMs - current.startMs <= 6000, current.text.range(of: "[.!?…]$", options: .regularExpression) == nil {
                result[result.count - 1].endMs = max(current.endMs, word.endMs)
                result[result.count - 1].text += (word.text.range(of: "^[,.:;!?]", options: .regularExpression) != nil ? "" : " ") + word.text
            } else {
                result.append(Segment(startMs: word.startMs, endMs: word.endMs, speaker: word.speaker, text: word.text))
            }
        }
        return result
    }
}
