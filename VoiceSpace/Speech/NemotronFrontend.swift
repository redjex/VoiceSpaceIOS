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
        let fft = Self.fft, window = Self.window
        var result = [Float](repeating: 0, count: frames * Self.mels)
        var re = [Double](repeating: 0, count: fft), im = re
        var power = [Double](repeating: 0, count: Self.bins)
        let validFrames = audio.count / Self.hop
        for f in 0..<frames {
            try Task.checkCancellation()
            let absolute = firstFrame + f
            if absolute >= validFrames { continue }
            for i in 0..<fft { re[i] = 0; im[i] = 0 }
            let start = absolute * Self.hop - fft / 2
            for j in ((fft - window) / 2)..<((fft + window) / 2) {
                let i = start + j
                // Preemphasis happens before constant padding, including at recording boundaries.
                if i >= 0 && i < audio.count {
                    let sample = i == 0 ? audio[0] : audio[i] - 0.97 * audio[i - 1]
                    guard sample.isFinite else { throw VoiceSpaceError("Non-finite audio sample") }
                    re[j] = Double(sample) * windowValues[j]
                }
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
