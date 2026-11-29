import AVFoundation

/// Platform decoding, mono downmix and windowed-sinc antialiased resampling to 16 kHz PCM16 LE.
enum AudioDecoder {
    /// With a feed, samples are announced as soon as they are on disk so a reader can follow the file.
    static func decode(_ source: URL, to pcm16le: URL, feed: PcmChunks.Feed? = nil) throws {
        let file = try AVAudioFile(forReading: source)
        let format = file.processingFormat
        if let feed, format.sampleRate > 0 { feed.expect(file.length * 16000 / Int64(format.sampleRate)) }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65536) else {
            throw VoiceSpaceError("Unsupported audio format")
        }
        FileManager.default.createFile(atPath: pcm16le.path, contents: nil)
        let output = try FileHandle(forWritingTo: pcm16le)
        defer { try? output.close() }
        let samples = Samples(output: output, feed: feed)
        while file.framePosition < file.length {
            try Task.checkCancellation()
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(65536, file.length - file.framePosition)))
            if buffer.frameLength == 0 { break }
            guard let channels = buffer.floatChannelData else { throw VoiceSpaceError("Unsupported PCM encoding") }
            try samples.append(channels, frames: Int(buffer.frameLength), channels: Int(format.channelCount), rate: Int(format.sampleRate))
        }
        try samples.finish()
    }

    final class Samples {
        private let output: FileHandle?
        private let feed: PcmChunks.Feed?
        private var block = [UInt8](repeating: 0, count: 16384)
        private var used = 0
        private(set) var size: Int64 = 0
        private var frames: Int64 = 0
        // Next source position is center + fraction/16000 input frames: no accumulated phase drift.
        private var center: Int64 = 0, origin: Int64 = 0
        private var fraction = 0, filled = 0, radius = 0
        private var history: [Float] = []
        private var kernels: [[Float]] = []
        private var sampleRate = 0
        private static let piece = 4096
        /// Test hook: collects the emitted PCM16 samples when there is no file.
        private(set) var collected: [Int16] = []

        init(output: FileHandle?, feed: PcmChunks.Feed? = nil) { self.output = output; self.feed = feed }

        func append(_ data: UnsafePointer<UnsafeMutablePointer<Float>>, frames count: Int, channels: Int, rate: Int) throws {
            guard (1...8).contains(channels), (8000...192000).contains(rate) else { throw VoiceSpaceError("Unsupported audio format") }
            if sampleRate == 0 {
                sampleRate = rate
                if rate != 16000 {
                    // Keep the transition band in output Hz; fixed 32 input taps leak
                    // ultrasonic content into the speech band at 96/192 kHz.
                    radius = max(16, (rate + 999) / 1000)
                    history = [Float](repeating: 0, count: 2 * radius + 1 + Self.piece)
                    kernels = Self.kernels(rate, radius: radius)
                }
            }
            guard sampleRate == rate else { throw VoiceSpaceError("Audio sample rate changed mid-stream") }
            for i in 0..<count {
                var mono: Float = 0
                for channel in 0..<channels { mono += data[channel][i] }
                guard mono.isFinite else { throw VoiceSpaceError("Non-finite PCM sample") }
                mono = max(-1, min(1, mono / Float(channels)))
                // Native recordings already have the model rate: preserve samples exactly.
                if rate == 16000 { try add(mono); continue }
                if filled == history.count {
                    let keep = 2 * radius + 1
                    for k in 0..<keep { history[k] = history[filled - keep + k] }
                    origin += Int64(filled - keep); filled = keep
                }
                history[filled] = mono; filled += 1; frames += 1
                while center + Int64(radius) < frames { try emit() }
            }
        }

        private func emit() throws {
            var value = 0.0
            let first = max(0, center - Int64(radius) + 1), end = min(frames, center + Int64(radius) + 1)
            var index = Int(first - origin), tap = Int(first - center + Int64(radius) - 1)
            let stop = Int(end - origin)
            let kernel = kernels[fraction * 1024 / 16000]
            while index < stop { value += Double(history[index] * kernel[tap]); index += 1; tap += 1 }
            try add(Float(max(-1, min(1, value))))
            fraction += sampleRate; center += Int64(fraction / 16000); fraction %= 16000
        }

        private func add(_ value: Float) throws {
            let sample = Int16(min(32767, Int((value * 32768 + 0.5).rounded(.down)))) // Java Math.round
            if output == nil { collected.append(sample); size += 1; return }
            block[used] = UInt8(truncatingIfNeeded: sample); block[used + 1] = UInt8(truncatingIfNeeded: sample >> 8)
            used += 2; size += 1
            if used == block.count {
                try output?.write(contentsOf: Data(block)); used = 0
                feed?.written(size)
            }
        }

        static func kernels(_ rate: Int, radius: Int) -> [[Float]] {
            let cutoff = min(1, 16000.0 / Double(rate)) * 0.94
            return (0..<1024).map { phase in
                var row = [Float](repeating: 0, count: 2 * radius)
                var sum = 0.0
                for tap in 0..<(2 * radius) {
                    let x = Double(tap) - Double(radius - 1) - Double(phase) / 1024.0
                    let sinc = abs(x) < 1e-9 ? cutoff : sin(Double.pi * cutoff * x) / (Double.pi * x)
                    let window = 0.5 + 0.5 * cos(Double.pi * x / Double(radius))
                    row[tap] = Float(sinc * window); sum += Double(row[tap])
                }
                return row.map { Float(Double($0) / sum) }
            }
        }

        func finish() throws {
            while center < frames { try emit() }
            guard size >= 1600 else { throw VoiceSpaceError("Audio is empty or too short") }
            if output != nil {
                try output?.write(contentsOf: Data(block[0..<used])); used = 0
                feed?.written(size)
            }
        }
    }
}
