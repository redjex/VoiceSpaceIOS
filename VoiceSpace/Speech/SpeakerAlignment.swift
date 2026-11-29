import Foundation

/// Aligns RNNT word intervals with recording-local diarization channels (1..8).
enum SpeakerAlignment {
    private static let channels = 8
    // Two ASR emission frames. Bridge only a bounded dropout with the same sole speaker on both sides.
    private static let maxDropoutMs: Int64 = 80

    static func assign(_ words: inout [Segment], turns: [NemotronDiarizer.Turn]) throws -> Int {
        try Task.checkCancellation()
        var edges: [(time: Int64, channel: Int, delta: Int)] = []
        for turn in turns where (1...channels).contains(turn.speaker) && turn.startMs >= 0 && turn.endMs > turn.startMs {
            edges.append((turn.startMs, turn.speaker - 1, 1))
            edges.append((turn.endMs, turn.speaker - 1, -1))
        }
        // Stable by time, as Java's List.sort.
        edges = edges.enumerated().sorted { $0.element.time != $1.element.time ? $0.element.time < $1.element.time : $0.offset < $1.offset }.map(\.element)
        var times: [Int64] = [], masks: [Int] = []
        var depth = [Int](repeating: 0, count: channels)
        var mask = 0, i = 0
        while i < edges.count {
            try Task.checkCancellation()
            let time = edges[i].time
            repeat {
                let edge = edges[i]; i += 1
                depth[edge.channel] += edge.delta
                if depth[edge.channel] == 0 { mask &= ~(1 << edge.channel) } else { mask |= 1 << edge.channel }
            } while i < edges.count && edges[i].time == time
            if times.isEmpty || mask != masks[masks.count - 1] { times.append(time); masks.append(mask) }
        }
        let n = times.count
        var coverage = [Int64](repeating: 0, count: channels), shared = coverage
        var labels = [String?](repeating: nil, count: 1 << channels); labels[0] = ""
        var seen = 0, cursor = -1
        for index in words.indices {
            try Task.checkCancellation()
            let start = words[index].startMs, end = words[index].endMs
            if start < 0 || end <= start { words[index].speaker = ""; continue }
            if cursor >= 0 && times[cursor] > start {
                // Last index with times[index] <= start (Arrays.binarySearch semantics).
                var lo = 0, hi = n - 1, found = -1
                while lo <= hi { let mid = (lo + hi) / 2; if times[mid] <= start { found = mid; lo = mid + 1 } else { hi = mid - 1 } }
                cursor = found
            } else { while cursor + 1 < n && times[cursor + 1] <= start { cursor += 1 } }
            let first = max(0, cursor)
            for c in 0..<channels { coverage[c] = 0 }
            accumulate(times, masks, n, first, start, end, 0, &coverage)
            var best = 0
            for c in 1..<channels where coverage[c] > coverage[best] { best = c }
            mask = 0
            if coverage[best] > 0 {
                mask = 1 << best
                // A secondary label requires sustained activity *together* with the primary.
                let threshold = 0.6 * Double(coverage[best])
                for c in 0..<channels where c != best && Double(coverage[c]) >= threshold {
                    for s in 0..<channels { shared[s] = 0 }
                    accumulate(times, masks, n, first, start, end, mask, &shared)
                    for s in 0..<channels where Double(shared[s]) >= threshold { mask |= 1 << s }
                    break
                }
            } else if cursor > 0 && cursor + 1 < n && masks[cursor] == 0
                        && times[cursor + 1] - times[cursor] <= maxDropoutMs
                        && masks[cursor - 1] == masks[cursor + 1] && masks[cursor - 1].nonzeroBitCount == 1 {
                mask = masks[cursor - 1]
            }
            if labels[mask] == nil { labels[mask] = label(mask) }
            words[index].speaker = labels[mask]!
            seen |= mask
        }
        return seen.nonzeroBitCount
    }

    private static func accumulate(_ times: [Int64], _ masks: [Int], _ n: Int, _ first: Int, _ start: Int64, _ end: Int64,
                                   _ required: Int, _ totals: inout [Int64]) {
        var i = first
        while i + 1 < n && times[i] < end {
            if masks[i] & required == required {
                let duration = min(times[i + 1], end) - max(times[i], start)
                var bits = masks[i]
                while bits != 0 { totals[bits.trailingZeroBitCount] += duration; bits &= bits - 1 }
            }
            i += 1
        }
    }

    private static func label(_ mask: Int) -> String {
        if mask.nonzeroBitCount == 1 { return String(1 + mask.trailingZeroBitCount) }
        var parts: [String] = []
        var bits = mask
        while bits != 0 { parts.append(String(1 + bits.trailingZeroBitCount)); bits &= bits - 1 }
        return "Спикеры " + parts.joined(separator: " + ")
    }
}
