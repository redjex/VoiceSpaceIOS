import AVFoundation

/// Platform decoding, mono downmix and windowed-sinc antialiased resampling to 16 kHz.
enum AudioDecoder {
    static let maxSamples = 16000 * 60 * 10

    static func decode(_ url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let rate = format.sampleRate
        if rate > 0, Double(file.length) / rate > 600 {
            throw VoiceSpaceError("Transcription currently limited to 10 minutes")
        }
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65536) else {
            throw VoiceSpaceError("Unsupported audio format")
        }
        var samples = Samples()
        while file.framePosition < file.length {
            try Task.checkCancellation()
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(65536, file.length - file.framePosition)))
            if buffer.frameLength == 0 { break }
            guard let channels = buffer.floatChannelData else { throw VoiceSpaceError("Unsupported PCM encoding") }
            try samples.append(channels, frames: Int(buffer.frameLength), channels: Int(format.channelCount), rate: Int(rate))
        }
        return try samples.result()
    }

    struct Samples {
        private(set) var values: [Float] = []
        private var frames: Int64 = 0
        private var next: Double = 0
        private var ring = [Float](repeating: 0, count: 64)
        private var kernels: [[Float]] = []
        private var sampleRate = 0

        init() { values.reserveCapacity(16000 * 30) }

        mutating func append(_ data: UnsafePointer<UnsafeMutablePointer<Float>>, frames count: Int, channels: Int, rate: Int) throws {
            guard (1...8).contains(channels), (8000...192000).contains(rate) else { throw VoiceSpaceError("Unsupported audio format") }
            if sampleRate == 0 { sampleRate = rate; if rate != 16000 { kernels = Self.kernels(rate) } }
            guard sampleRate == rate else { throw VoiceSpaceError("Audio sample rate changed mid-stream") }
            for i in 0..<count {
                var mono: Float = 0
                for channel in 0..<channels { mono += data[channel][i] }
                guard mono.isFinite else { throw VoiceSpaceError("Non-finite PCM sample") }
                mono = max(-1, min(1, mono / Float(channels)))
                // Native recordings already have the model rate: preserve samples exactly.
                if rate == 16000 { try add(mono); continue }
                ring[Int(frames % Int64(ring.count))] = mono; frames += 1
                while next + 16 < Double(frames) { try emit() }
            }
        }

        private mutating func emit() throws {
            let center = Int64(next)
            let phase = min(1023, Int((next - Double(center)) * 1024))
            var value = 0.0
            for tap in 0..<32 {
                let frame = center + Int64(tap) - 15
                if frame >= 0 && frame < frames { value += Double(ring[Int(frame % Int64(ring.count))] * kernels[phase][tap]) }
            }
            try add(Float(max(-1, min(1, value))))
            next += Double(sampleRate) / 16000.0
        }

        private mutating func add(_ value: Float) throws {
            guard values.count < AudioDecoder.maxSamples else { throw VoiceSpaceError("Transcription currently limited to 10 minutes") }
            values.append(value)
        }

        static func kernels(_ rate: Int) -> [[Float]] {
            let cutoff = min(1, 16000.0 / Double(rate)) * 0.94
            return (0..<1024).map { phase in
                var row = [Float](repeating: 0, count: 32)
                var sum: Float = 0
                for tap in 0..<32 {
                    let x = Double(tap) - 15 - Double(phase) / 1024.0
                    let sinc = abs(x) < 1e-9 ? cutoff : sin(Double.pi * cutoff * x) / (Double.pi * x)
                    let window = 0.5 + 0.5 * cos(Double.pi * x / 16)
                    row[tap] = Float(sinc * window); sum += row[tap]
                }
                return row.map { $0 / sum }
            }
        }

        mutating func result() throws -> [Float] {
            while sampleRate > 0 && next < Double(frames) { try emit() }
            guard values.count >= 1600 else { throw VoiceSpaceError("Audio is empty or too short") }
            return values
        }
    }
}
