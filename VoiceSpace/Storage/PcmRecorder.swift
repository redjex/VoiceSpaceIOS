import AVFoundation

struct VoiceSpaceError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Real 16 kHz mono PCM WAV capture; no audio leaves the device.
final class PcmRecorder {
    static let rate = 16000.0
    static let maxSamples: Int64 = 16000 * 60 * 60
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var handle: FileHandle?
    private var target: URL?
    private var samples: Int64 = 0
    private var lastHeaderSamples: Int64 = 0
    private var level: Float = 0
    private var running = false
    private var failure: Error?

    var isRecording: Bool { lock.withLock { running } }
    var elapsedMs: Int64 { lock.withLock { samples * 1000 / 16000 } }
    var amplitude: Float { lock.withLock { level } }
    var samplesAvailable: Int64 { lock.withLock { samples } }

    func start(_ url: URL) throws {
        guard !isRecording else { throw VoiceSpaceError("Already recording") }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)
        let input = engine.inputNode
        let source = input.outputFormat(forBus: 0)
        guard source.sampleRate > 0, source.channelCount > 0,
              let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Self.rate, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: source, to: output) else {
            throw VoiceSpaceError("Microphone unavailable")
        }
        // Both model workers may open the file as soon as start returns.
        FileManager.default.createFile(atPath: url.path, contents: Self.header(0),
                                       attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        let file = try FileHandle(forWritingTo: url)
        try file.seekToEnd()
        lock.withLock { handle = file; target = url; samples = 0; lastHeaderSamples = 0; level = 0; failure = nil; running = true }
        input.installTap(onBus: 0, bufferSize: 4096, format: source) { [weak self] buffer, _ in
            self?.consume(buffer, converter: converter, format: output)
        }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            lock.withLock { running = false; handle = nil }
            try? file.close()
            throw error
        }
    }

    private func consume(_ buffer: AVAudioPCMBuffer, converter: AVAudioConverter, format: AVAudioFormat) {
        guard isRecording else { return }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * Self.rate / buffer.format.sampleRate) + 64
        guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
        var supplied = false
        var error: NSError?
        converter.convert(to: converted, error: &error) { _, status in
            if supplied { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        lock.lock(); defer { lock.unlock() }
        guard running, let handle else { return }
        if let error { failure = error; running = false; return }
        let remaining = Int(Self.maxSamples - samples)
        let count = min(Int(converted.frameLength), remaining)
        guard count > 0, let data = converted.int16ChannelData?[0] else {
            if remaining <= 0 { running = false }
            return
        }
        var peak: Int32 = 0
        for i in 0..<count { peak = max(peak, abs(Int32(data[i]))) }
        do {
            try handle.write(contentsOf: Data(bytes: data, count: count * 2))
            samples += Int64(count)
            level = Float(peak) / 32768
            if samples - lastHeaderSamples >= 16000 * 5 {
                let position = UInt64(44 + samples * 2)
                try handle.seek(toOffset: 0)
                try handle.write(contentsOf: Self.header(samples * 2))
                try handle.seek(toOffset: position)
                lastHeaderSamples = samples
            }
            if samples >= Self.maxSamples { running = false }
        } catch {
            failure = error
            running = false
        }
    }

    func stop() throws -> Int64 {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        let (file, url, count, failed) = lock.withLock { () -> (FileHandle?, URL?, Int64, Error?) in
            running = false
            defer { handle = nil }
            return (handle, target, samples, failure)
        }
        if let file {
            try file.seek(toOffset: 0)
            try file.write(contentsOf: Self.header(count * 2))
            try file.synchronize()
            try file.close()
        }
        if let failed { throw failed }
        guard count > 0, url != nil else { throw VoiceSpaceError("Empty recording") }
        return count * 1000 / 16000
    }

    static func recover(_ url: URL) throws -> Int64 {
        let size = (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        var bytes = max(0, size - 44)
        bytes -= bytes % 2
        if bytes == 0 { return 0 }
        let file = try FileHandle(forUpdating: url)
        defer { try? file.close() }
        try file.truncate(atOffset: UInt64(bytes + 44))
        try file.seek(toOffset: 0)
        try file.write(contentsOf: header(bytes))
        return bytes * 1000 / 32000
    }

    static func header(_ length: Int64) -> Data {
        var data = Data()
        func put32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        func put16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data.append(contentsOf: Array("RIFF".utf8)); put32(UInt32(truncatingIfNeeded: length + 36))
        data.append(contentsOf: Array("WAVEfmt ".utf8)); put32(16); put16(1); put16(1)
        put32(16000); put32(32000); put16(2); put16(16)
        data.append(contentsOf: Array("data".utf8)); put32(UInt32(truncatingIfNeeded: length))
        return data
    }
}
