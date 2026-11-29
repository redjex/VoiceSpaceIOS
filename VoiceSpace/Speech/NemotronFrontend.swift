import Foundation

/// Independent implementation of the public NemotronAsrStreamingFeatureExtractor.
/// Reference (Apache-2.0, Copyright 2026 HuggingFace Inc.):
/// transformers/models/nemotron_asr_streaming/feature_extraction_nemotron_asr_streaming.py
/// No normalization, dither, AGC, or per-chunk preemphasis resets.
final class NemotronFrontend {
    static let mels = 128, hop = 160, fft = 512, window = 400
    private static let bins = fft / 2 + 1
    private var windowValues = [Double](repeating: 0, count: fft)
    private var filters = [Double](repeating: 0, count: mels * bins)
    private var firstBin = [Int](repeating: 0, count: mels), endBin = [Int](repeating: 0, count: mels)

    init() {
        let fft = Self.fft, window = Self.window, mels = Self.mels, bins = Self.bins
        // torch.hann_window(400, periodic=False), centered in the FFT window.
        for i in 0..<window {
            windowValues[(fft - window) / 2 + i] = Double(Float(0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(window - 1))))
        }
        let maxMel = Self.hzToMel(8000)
        let edges = (0..<(mels + 2)).map { Self.melToHz(Double($0) * maxMel / Double(mels + 1)) }
        for m in 0..<mels {
            firstBin[m] = bins
            let scale = 2 / (edges[m + 2] - edges[m])
            for k in 0..<bins {
                let hz = Double(k) * 16000.0 / Double(fft)
                let value = Double(Float(max(0, min((hz - edges[m]) / (edges[m + 1] - edges[m]),
                                                    (edges[m + 2] - hz) / (edges[m + 2] - edges[m + 1]))) * scale))
                filters[m * bins + k] = value
                if value != 0 { firstBin[m] = min(firstBin[m], k); endBin[m] = k + 1 }
            }
        }
    }

    private static func hzToMel(_ hz: Double) -> Double {
        hz < 1000 ? hz / (200.0 / 3) : 15 + log(hz / 1000) / (log(6.4) / 27)
    }
    private static func melToHz(_ mel: Double) -> Double {
        mel < 15 ? mel * (200.0 / 3) : 1000 * exp((mel - 15) * (log(6.4) / 27))
    }

    /// Extracts an absolute range of frames without copying the recording. Last masked frame is zero.
    func extract(_ audio: [Float], firstFrame: Int, frames: Int) throws -> [Float] {
        try extract(audio, firstSample: 0, samples: Int64(audio.count), firstFrame: Int64(firstFrame), frames: frames)
    }

    /// Read only the requested STFT windows (PCM16 LE at dataOffset), including the preceding preemphasis sample.
    func extract(_ pcm: FileHandle, dataOffset: Int, samples: Int64, firstFrame: Int64, frames: Int) throws -> [Float] {
        let hop = Int64(Self.hop), half = Int64(Self.window / 2)
        let first = max(0, firstFrame * hop - half - 1)
        let end = min(samples, (firstFrame + Int64(frames) - 1) * hop + half)
        var audio = [Float](repeating: 0, count: Int(max(0, end - first)))
        if !audio.isEmpty {
            try pcm.seek(toOffset: UInt64(Int64(dataOffset) + first * 2))
            let data = try pcm.read(upToCount: audio.count * 2) ?? Data()
            guard data.count == audio.count * 2 else { throw VoiceSpaceError("Truncated PCM audio") }
            data.withUnsafeBytes { raw in
                let values = raw.bindMemory(to: Int16.self)
                for i in 0..<audio.count { audio[i] = Float(Int16(littleEndian: values[i])) / 32768 }
            }
        }
        return try extract(audio, firstSample: first, samples: samples, firstFrame: firstFrame, frames: frames)
    }

    private func extract(_ audio: [Float], firstSample: Int64, samples: Int64, firstFrame: Int64, frames: Int) throws -> [Float] {
        let fft = Self.fft, window = Self.window, hop = Int64(Self.hop)
        var result = [Float](repeating: 0, count: frames * Self.mels)
        let valid = Int(max(0, min(Int64(frames), samples / hop - firstFrame)))
        if valid == 0 { return result }
        // Preemphasis happens before constant padding, including at recording boundaries. Once per sample.
        let from = max(0, firstFrame * hop - Int64(window / 2))
        let to = min(samples, (firstFrame + Int64(valid) - 1) * hop + Int64(window / 2))
        var emphasized = [Float](repeating: 0, count: Int(to - from))
        var i = Int(from - firstSample)
        for n in 0..<emphasized.count {
            if n & 4095 == 0 { try Task.checkCancellation() }
            let sample = from + Int64(n) == 0 ? audio[0] : audio[i] - 0.97 * audio[i - 1]
            guard sample.isFinite else { throw VoiceSpaceError("Non-finite audio sample") }
            emphasized[n] = sample
            i += 1
        }
        var re = [Double](repeating: 0, count: fft), im = re
        var power = [Double](repeating: 0, count: Self.bins)
        for f in 0..<valid {
            if f & 31 == 0 { try Task.checkCancellation() }
            for k in 0..<fft { re[k] = 0; im[k] = 0 }
            let start = (firstFrame + Int64(f)) * hop - Int64(fft / 2) - from
            let lo = Int(max(Int64((fft - window) / 2), -start)), hi = Int(min(Int64((fft + window) / 2), Int64(emphasized.count) - start))
            if lo < hi {
                var src = Int(start) + lo
                for j in lo..<hi { re[j] = Double(emphasized[src]) * windowValues[j]; src += 1 }
            }
            Self.fft(&re, &im)
            for k in 0..<Self.bins { power[k] = re[k] * re[k] + im[k] * im[k] }
            for m in 0..<Self.mels {
                var sum = 0.0
                for k in firstBin[m]..<max(firstBin[m], endBin[m]) { sum += filters[m * Self.bins + k] * power[k] }
                result[f * Self.mels + m] = Float(log(sum + 0x1.0p-24))
            }
        }
        return result
    }

    private static func fft(_ re: inout [Double], _ im: inout [Double]) {
        let n = re.count
        var j = 0
        for i in 1..<n {
            var bit = n >> 1
            while j & bit != 0 { j ^= bit; bit >>= 1 }
            j ^= bit
            if i < j { re.swapAt(i, j) }
        }
        var size = 2
        while size <= n {
            let angle = -2 * Double.pi / Double(size), cr = cos(angle), ci = sin(angle)
            for i in stride(from: 0, to: n, by: size) {
                var wr = 1.0, wi = 0.0
                for k in 0..<(size / 2) {
                    let a = i + k, b = a + size / 2
                    let tr = wr * re[b] - wi * im[b], ti = wr * im[b] + wi * re[b]
                    re[b] = re[a] - tr; im[b] = im[a] - ti
                    re[a] += tr; im[a] += ti
                    let next = wr * cr - wi * ci
                    wi = wr * ci + wi * cr; wr = next
                }
            }
            size <<= 1
        }
    }
}
