import Foundation

/// Private scratch audio (PCM16 LE mono 16 kHz), shared by the ASR and speaker passes and deleted on close.
final class PcmChunks {
    let url: URL

    init(cache: URL) throws {
        url = cache.appendingPathComponent("transcription-\(UUID().uuidString).pcm")
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw VoiceSpaceError("Cannot create temporary audio") }
    }

    func close() { try? FileManager.default.removeItem(at: url) }

    /// Progress of a decoder that is still appending to the scratch file.
    final class Feed {
        private let condition = NSCondition()
        private var written: Int64 = 0, expected: Int64 = 0
        private var done = false
        private var failure: Error?

        func expect(_ samples: Int64) { condition.withLock { expected = samples } }
        func written(_ samples: Int64) { condition.withLock { written = samples; condition.broadcast() } }
        func finish(_ error: Error?) { condition.withLock { failure = error; done = true; condition.broadcast() } }

        /// Blocks until that many samples are on disk or decoding ended; rethrows the decoder's failure.
        func await(_ samples: Int64) throws -> Int64 {
            condition.lock(); defer { condition.unlock() }
            while written < samples && !done {
                if Task.isCancelled { throw CancellationError() }
                condition.wait(until: Date().addingTimeInterval(0.1))
            }
            if let failure { throw failure }
            return written
        }

        /// Exact once decoding ended, the container's estimate before that, zero if unknown.
        var total: Int64 { condition.withLock { done ? written : expected > 0 ? max(expected, written) : 0 } }
    }

    static func forEach(_ url: URL, consume: ([Float], Int64, Int64) throws -> Void) throws {
        let feed = Feed()
        let bytes = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        guard bytes & 1 == 0, bytes > 0 else { throw VoiceSpaceError("Incomplete PCM audio") }
        feed.written(bytes / 2); feed.finish(nil)
        try forEach(url, feed: feed, consume: consume)
    }

    /// Same chunks as on the finished file: a window is cut only once it is complete or decoding ended.
    static func forEach(_ url: URL, feed: Feed, consume: ([Float], Int64, Int64) throws -> Void) throws {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        // One extra second lets offlineEnd protect the final tail just as on a whole array.
        let span = AsrBoundary.offlineMax + AsrBoundary.rate
        var start: Int64 = 0
        while true {
            try Task.checkCancellation()
            let n = Int(min(Int64(span), try feed.await(start + Int64(span)) - start))
            if n <= 0 {
                if start == 0 { throw VoiceSpaceError("Incomplete PCM audio") }
                return
            }
            try input.seek(toOffset: UInt64(start * 2))
            let data = try input.read(upToCount: n * 2) ?? Data()
            guard data.count == n * 2 else { throw VoiceSpaceError("Incomplete PCM audio") }
            var window = [Float](repeating: 0, count: n)
            data.withUnsafeBytes { raw in
                let samples = raw.bindMemory(to: Int16.self)
                for i in 0..<n { window[i] = Float(Int16(littleEndian: samples[i])) / 32768 }
            }
            let end = try AsrBoundary.offlineEnd(window, start: 0)
            try consume(end == n ? window : Array(window[0..<end]), start, feed.total)
            start += Int64(end)
        }
    }
}
