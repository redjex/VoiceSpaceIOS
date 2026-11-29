import XCTest
@testable import VoiceSpace

final class CoreTests: XCTestCase {
    private var temp: URL!

    override func setUpWithError() throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: temp) }

    func testPkceChallengeMatchesRfc7636() {
        XCTAssertEqual(AuthClient.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        XCTAssertNotNil(AuthClient.random().range(of: "^[A-Za-z0-9_-]{43}$", options: .regularExpression))
    }

    func testKeychainStateRoundTrip() throws {
        let client = AuthClient(base: "", service: "com.voicespace.tests.\(UUID().uuidString)")
        defer { client.clear() }
        XCTAssertEqual(try client.load(), AuthState())
        try client.save(AuthState(requestId: "r", verifier: "v", expires: 5))
        try client.save(AuthState(token: "t"))
        XCTAssertEqual(try client.load(), AuthState(token: "t"))
        client.clear()
        XCTAssertEqual(try client.load(), AuthState())
    }

    func testWavHeaderAndRecovery() throws {
        let url = temp.appendingPathComponent("a.wav")
        var data = Data(count: 44)
        data.append(Data(count: 32001)) // odd tail byte from an interrupted write
        try data.write(to: url)
        XCTAssertEqual(try PcmRecorder.recover(url), 1000)
        let fixed = try Data(contentsOf: url)
        XCTAssertEqual(fixed.count, 44 + 32000)
        XCTAssertEqual(fixed.prefix(4), Data("RIFF".utf8))
        XCTAssertEqual(fixed.subdata(in: 40..<44).withUnsafeBytes { $0.load(as: UInt32.self) }, 32000)
        XCTAssertEqual(PcmRecorder.header(100).count, 44)
    }

    func testStoreRoundTripSkipsDamagedRecords() throws {
        let store = try RecordingStore(owner: "user", local: true, root: temp)
        var entry = store.create(title: "Запись", extension: ".wav")
        try Data(count: 10).write(to: entry.audioURL)
        entry.segments = [Segment(startMs: 0, endMs: 500, speaker: "1", text: "привет")]
        entry.status = "recording"
        try store.save(entry)
        try Data("{broken".utf8).write(to: store.directory.appendingPathComponent(UUID().uuidString.lowercased() + ".json"))
        let listed = store.list()
        XCTAssertEqual(listed.count, 1)
        XCTAssertEqual(listed[0].segments, entry.segments)
        store.recoverInterrupted()
        XCTAssertEqual(store.list()[0].status, "failed") // no PCM payload beyond the header
        XCTAssertNotEqual(try RecordingStore(owner: "other", local: true, root: temp).directory, store.directory)
    }

    func testResamplerProducesSixteenKilohertz() throws {
        let samples = AudioDecoder.Samples(output: nil)
        let frames = 48000
        let buffer = UnsafeMutablePointer<Float>.allocate(capacity: frames)
        defer { buffer.deallocate() }
        for i in 0..<frames { buffer[i] = Float(0.5 * sin(2 * Double.pi * 440 * Double(i) / 48000)) }
        var channels: [UnsafeMutablePointer<Float>] = [buffer]
        try channels.withUnsafeMutableBufferPointer { try samples.append(UnsafePointer($0.baseAddress!), frames: frames, channels: 1, rate: 48000) }
        try samples.finish()
        XCTAssertEqual(samples.collected.count, 16000, accuracy: 2)
        XCTAssertLessThan(Float(samples.collected.map { abs(Int($0)) }.max()!) / 32768, 0.55)
    }

    func testFrontendShapes() throws {
        XCTAssertEqual(GigaAmFrontend.bfloat(1.0), 1.0)
        XCTAssertEqual(GigaAmFrontend.bfloat(1.00390625), 1.0) // ties to even
        let audio = (0..<16000).map { Float(0.1 * sin(Double($0) * 0.05)) }
        let giga = try GigaAmFrontend().extract(audio, offset: 0, length: audio.count)
        XCTAssertEqual(giga.count, 64 * (1 + (16000 - 320) / 160))
        XCTAssertTrue(giga.allSatisfy(\.isFinite))
        let nemo = try NemotronFrontend().extract(audio, firstFrame: 0, frames: 101)
        XCTAssertEqual(nemo.count, 101 * 128)
        XCTAssertTrue(nemo[100 * 128..<101 * 128].allSatisfy { $0 == 0 }) // masked terminal frame
    }

    func testRnntWordSpans() {
        var output: [Segment] = []
        GigaAmRecognizer.words([("▁при", 0), ("вет", 2), ("▁мир", 6)], offset: 16000, samples: 4000, output: &output)
        XCTAssertEqual(output.map(\.text), ["привет", "мир"])
        XCTAssertEqual(output[0].startMs, 1000)
        XCTAssertEqual(output[0].endMs, 1000 + 120)
        XCTAssertEqual(output[1].endMs, 1000 + 250) // clamped to the genuine chunk
    }

    func testSpeakerAssignmentAndGrouping() throws {
        var words = [Segment(startMs: 0, endMs: 400, text: "Привет"), Segment(startMs: 400, endMs: 800, text: "всем."),
                     Segment(startMs: 1000, endMs: 1400, text: "Да"), Segment(startMs: 3000, endMs: 3400, text: "вместе")]
        let turns = [NemotronDiarizer.Turn(startMs: 0, endMs: 900, speaker: 1), NemotronDiarizer.Turn(startMs: 950, endMs: 2000, speaker: 2),
                     NemotronDiarizer.Turn(startMs: 2900, endMs: 3500, speaker: 1), NemotronDiarizer.Turn(startMs: 2950, endMs: 3500, speaker: 2)]
        XCTAssertEqual(try TranscriptionPipeline.assignSpeakers(&words, turns: turns), 2)
        XCTAssertEqual(words.map(\.speaker), ["1", "1", "2", "Спикеры 1 + 2"])
        let groups = TranscriptionPipeline.group(words)
        XCTAssertEqual(groups.map(\.text), ["Привет всем.", "Да", "вместе"])
    }

    func testOrtReportsMissingModel() {
        XCTAssertThrowsError(try OrtSession(path: temp.appendingPathComponent("none.onnx").path,
                                            options: OrtSessionOptions(intraThreads: 1)))
    }
}
