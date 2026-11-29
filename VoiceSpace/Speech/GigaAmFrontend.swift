import Foundation

/// GigaAM v3 FP32 log-mel frontend, independently implemented from public contracts.
/// Reference: github.com/istupakov/onnx-asr (preprocessors/gigaam.py, fbanks.py,
/// numpy_preprocessor.py), revision a2fd7530c01a78727422e592bc67ab98d96a9697.
/// 16 kHz; periodic Hann 320; hop 160; center=false; power spectrum; 64 HTK
/// triangles over 0..8000 Hz; no normalization/preemphasis; ln(clamp(1e-9,1e9)).
/// The reference's v3 window and filter coefficients are rounded to bfloat16,
/// then used in FP32. This is intentional, even for the FP32 encoder export.
///
/// Public-reference attribution (also applies to GigaAmRecognizer):
/// MIT License, Copyright (c) 2025 Ilya Stupakov. See Resources/Licenses/gigaam-MIT.txt.
final class GigaAmFrontend {
    static let sampleRate = 16000, window = 320, hop = 160, mels = 64
    private static let bins = window / 2 + 1
    private var windowValues = [Float](repeating: 0, count: window)
    private var filters = [Float](repeating: 0, count: mels * bins)
    private var firstBin = [Int](repeating: 0, count: mels), endBin = [Int](repeating: 0, count: mels)
    private var cosTable = [Double](repeating: 0, count: bins * 5), sinTable = [Double](repeating: 0, count: bins * 5)

    init() {
        let window = Self.window, mels = Self.mels, bins = Self.bins
        for i in 0..<window {
            windowValues[i] = Self.bfloat(Float(0.5 - 0.5 * cos(2 * Double.pi * Double(i) / Double(window))))
        }
        let maxMel = 2595 * log10(1 + 8000.0 / 700)
        let hz = (0..<(mels + 2)).map { 700 * (pow(10, maxMel * Double($0) / Double(mels + 1) / 2595) - 1) }
        for m in 0..<mels {
            firstBin[m] = bins
            for k in 0..<bins {
                let f = Double(k) * Double(Self.sampleRate) / Double(window)
                let value = Self.bfloat(Float(max(0, min((f - hz[m]) / (hz[m + 1] - hz[m]),
                                                        (hz[m + 2] - f) / (hz[m + 2] - hz[m + 1])))))
                filters[m * bins + k] = value
                if value != 0 { firstBin[m] = min(firstBin[m], k); endBin[m] = k + 1 }
            }
        }
        for k in 0..<bins { for r in 0..<5 {
            cosTable[k * 5 + r] = cos(-2 * Double.pi * Double(k * r) / Double(window))
            sinTable[k * 5 + r] = sin(-2 * Double.pi * Double(k * r) / Double(window))
        } }
    }

    static func bfloat(_ value: Float) -> Float {
        let bits = value.bitPattern
        return Float(bitPattern: (bits &+ 0x7fff &+ ((bits >> 16) & 1)) & 0xffff0000)
    }

    /// Returns contiguous [mel, frame] FP32 features. No implicit padding.
    func extract(_ audio: [Float], offset: Int, length: Int) throws -> [Float] {
        guard offset >= 0, length >= Self.window, offset <= audio.count - length else {
            throw VoiceSpaceError("Need at least 320 valid 16 kHz samples")
        }
        let frames = 1 + (length - Self.window) / Self.hop
        var result = [Float](repeating: 0, count: Self.mels * frames)
        var re = [[Double]](repeating: [Double](repeating: 0, count: 64), count: 5)
        var im = re
        var power = [Float](repeating: 0, count: Self.bins)
        for t in 0..<frames {
            try Task.checkCancellation()
            for r in 0..<5 {
                for n in 0..<64 {
                    // Float multiplication matches the reference's windowed FP32 input.
                    re[r][n] = Double(audio[offset + t * Self.hop + 5 * n + r] * windowValues[5 * n + r])
                    im[r][n] = 0
                }
                Self.fft64(&re[r], &im[r])
            }
            // Exact 320-point DFT: five interleaved 64-point FFTs, not a padded FFT512.
            for k in 0..<Self.bins {
                var real = 0.0, imaginary = 0.0
                let q = k & 63
                for r in 0..<5 {
                    let c = cosTable[k * 5 + r], s = sinTable[k * 5 + r]
                    real += re[r][q] * c - im[r][q] * s
                    imaginary += re[r][q] * s + im[r][q] * c
                }
                // Normalized PCM bounds both components by WINDOW; no scaled hypot needed.
                let magnitude = Float((real * real + imaginary * imaginary).squareRoot())
                power[k] = magnitude * magnitude
            }
            for m in 0..<Self.mels {
                var energy: Float = 0
                for k in firstBin[m]..<max(firstBin[m], endBin[m]) { energy += power[k] * filters[m * Self.bins + k] }
                result[m * frames + t] = Float(log(Double(max(1e-9 as Float, min(1e9 as Float, energy)))))
            }
        }
        return result
    }

    private static func fft64(_ re: inout [Double], _ im: inout [Double]) {
        var j = 0
        for i in 1..<64 {
            var bit = 32
            while j & bit != 0 { j ^= bit; bit >>= 1 }
            j ^= bit
            if i < j { re.swapAt(i, j); im.swapAt(i, j) }
        }
        var size = 2
        while size <= 64 {
            let wr = cos(-2 * Double.pi / Double(size)), wi = sin(-2 * Double.pi / Double(size))
            for start in stride(from: 0, to: 64, by: size) {
                var ar = 1.0, ai = 0.0
                for k in 0..<(size / 2) {
                    let a = start + k, b = a + size / 2
                    let br = re[b] * ar - im[b] * ai, bi = re[b] * ai + im[b] * ar
                    re[b] = re[a] - br; im[b] = im[a] - bi
                    re[a] += br; im[a] += bi
                    let next = ar * wr - ai * wi
                    ai = ar * wi + ai * wr; ar = next
                }
            }
            size <<= 1
        }
    }
}
