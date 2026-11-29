import Foundation

/// 16 kHz PCM endpoint selection. A low-energy interval is a cut hint, never a deletion.
enum AsrBoundary {
    static let rate = 16000, liveMin = 4 * 16000, liveMax = 6 * 16000, offlineMax = 20 * 16000

    static func offlineEnd(_ audio: [Float], start: Int) throws -> Int {
        if audio.count - start <= offlineMax { return audio.count }
        // A reset just before EOF gives the decoder almost no context to recognize the tail.
        let limit = min(start + offlineMax, audio.count - rate)
        return try select(audio, from: limit - 3 * rate, limit: limit, forced: true)
    }

    /// Returns zero to request more context while recording, up to the bounded latency cap.
    static func liveEnd(_ pcm: [Float], available: Int64, finished: Bool) throws -> Int {
        if finished && available <= Int64(liveMax) { return pcm.count }
        var limit = pcm.count
        if finished { limit = Int(min(Int64(limit), available - Int64(rate))) }
        return try select(pcm, from: limit - rate, limit: limit, forced: limit == liveMax || finished)
    }

    private static func select(_ pcm: [Float], from start: Int, limit: Int, forced: Bool) throws -> Int {
        let block = 160, blocks = 10
        let from = start - start % block
        var history = [Double](repeating: 0, count: blocks)
        var sum = 0.0, total = 0.0, lowest = Double.infinity
        var best = limit, count = 0
        var p = from
        while p + block <= limit {
            try Task.checkCancellation()
            var energy = 0.0
            for i in p..<(p + block) { energy += Double(pcm[i]) * Double(pcm[i]) }
            let slot = count % blocks; count += 1
            sum += energy - history[slot]; history[slot] = energy; total += energy
            if count >= blocks && sum <= lowest { lowest = sum; best = p + block - block * blocks / 2 }
            p += block
        }
        // At least a 10 dB power dip relative to the search region (or digital silence).
        // Uniform low-level speech alone is not evidence of a pause.
        return forced || lowest <= 1e-10 * Double(block * blocks) || lowest <= total / Double(count) * Double(blocks) * 0.1 ? best : 0
    }
}
