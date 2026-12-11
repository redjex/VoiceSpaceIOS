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
        let user = AuthUser(id: "u1", name: "Alice", avatarUrl: "https://example.com/a.png")
        try client.save(AuthState(token: "t", user: user))
        let loaded = try client.load()
        XCTAssertEqual(loaded, AuthState(token: "t", user: user))
        XCTAssertEqual(loaded.user, user)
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
        let store = try RecordingStore(root: temp)
        XCTAssertEqual(store.directory.lastPathComponent, "local")
        var entry = store.create(title: "Запись", extension: ".wav")
        let audioURL = try XCTUnwrap(entry.audioURL)
        try Data(count: 10).write(to: audioURL)
        entry.segments = [Segment(startMs: 0, endMs: 500, speaker: "1", text: "привет")]
        entry.status = "recording"
        try store.save(entry)
        try Data("{broken".utf8).write(to: store.directory.appendingPathComponent(UUID().uuidString.lowercased() + ".json"))
        let listed = store.list()
        XCTAssertEqual(listed.count, 1)
        XCTAssertEqual(listed[0].segments, entry.segments)
        XCTAssertTrue(listed[0].hasAudio)
        store.recoverInterrupted()
        XCTAssertEqual(store.list()[0].status, "failed") // no PCM payload beyond the header
    }

    func testMigrateLegacyPreservesExistingAndRemovesEmptyDirs() throws {
        let root = temp.appendingPathComponent("recordings", isDirectory: true)
        let target = root.appendingPathComponent("local", isDirectory: true)
        let legacy = root.appendingPathComponent("deadbeef", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: legacy, withIntermediateDirectories: true)
        try Data("old-a".utf8).write(to: legacy.appendingPathComponent("a.json"))
        try Data("wav-a".utf8).write(to: legacy.appendingPathComponent("a.wav"))
        try Data("old-shared".utf8).write(to: legacy.appendingPathComponent("shared.json"))
        try Data("new-shared".utf8).write(to: target.appendingPathComponent("shared.json"))

        RecordingStore.migrateLegacy(root: root, target: target)

        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("a.json"), encoding: .utf8), "old-a")
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("a.wav"), encoding: .utf8), "wav-a")
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("shared.json"), encoding: .utf8), "new-shared")
        XCTAssertTrue(FileManager.default.fileExists(atPath: legacy.appendingPathComponent("shared.json").path))

        let emptyRoot = temp.appendingPathComponent("recordings-empty", isDirectory: true)
        let emptyTarget = emptyRoot.appendingPathComponent("local", isDirectory: true)
        let emptyLegacy = emptyRoot.appendingPathComponent("cafebabe", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyTarget, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: emptyLegacy, withIntermediateDirectories: true)
        try Data("data".utf8).write(to: emptyLegacy.appendingPathComponent("b.json"))

        RecordingStore.migrateLegacy(root: emptyRoot, target: emptyTarget)

        XCTAssertTrue(FileManager.default.fileExists(atPath: emptyTarget.appendingPathComponent("b.json").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: emptyLegacy.path))
    }

    func testSaveSyncedAndClaimOwner() throws {
        let store = try RecordingStore(root: temp)
        let syncedId = UUID().uuidString.lowercased()
        let segs = [Segment(startMs: 0, endMs: 1000, speaker: "1", text: "облако")]

        // Audio-less synced chat with segments is accepted.
        let remote = Recording(
            id: syncedId, title: "Cloud", audioURL: nil, status: "completed",
            ownerId: "user-1", createdAt: 1000, updatedAt: 2000, durationMs: 1000, speakerCount: 1, segments: segs
        )
        XCTAssertTrue(try store.saveSynced(remote))
        let fetched = try XCTUnwrap(store.list().first(where: { $0.id == syncedId }))
        XCTAssertNil(fetched.audioURL)
        XCTAssertFalse(fetched.hasAudio)
        XCTAssertEqual(fetched.ownerId, "user-1")
        XCTAssertEqual(fetched.updatedAt, 2000)

        // Older or equal updatedAt is rejected.
        let older = Recording(
            id: syncedId, title: "Old", audioURL: nil, status: "completed",
            ownerId: "user-1", createdAt: 1000, updatedAt: 2000, durationMs: 1000, speakerCount: 1, segments: segs
        )
        XCTAssertFalse(try store.saveSynced(older))

        // Invalid UUID and empty-segment audio-less record are rejected.
        XCTAssertFalse(try store.saveSynced(Recording(
            id: "not-a-uuid", title: "Bad", audioURL: nil, status: "completed",
            createdAt: 1000, updatedAt: 3000, segments: segs
        )))
        XCTAssertFalse(try store.saveSynced(Recording(
            id: UUID().uuidString.lowercased(), title: "Empty", audioURL: nil, status: "completed",
            createdAt: 1000, updatedAt: 3000, segments: []
        )))

        // Newer remote update preserves local audioURL on an existing local recording.
        var local = store.create(title: "Local", extension: ".wav")
        let localAudio = try XCTUnwrap(local.audioURL)
        try Data(count: 64).write(to: localAudio)
        local.status = "completed"
        local.segments = [Segment(startMs: 0, endMs: 500, speaker: "1", text: "v1")]
        try store.save(local)
        let savedLocal = try XCTUnwrap(store.list().first(where: { $0.id == local.id }))

        // claimOwner sets ownerId only when empty, without changing updatedAt.
        store.claimOwner(id: local.id, ownerId: "user-1")
        store.claimOwner(id: local.id, ownerId: "user-2")
        let claimed = try XCTUnwrap(store.list().first(where: { $0.id == local.id }))
        XCTAssertEqual(claimed.ownerId, "user-1")
        XCTAssertEqual(claimed.updatedAt, savedLocal.updatedAt)

        // Newer remote update preserves localAudio.
        let remoteUpdate = Recording(
            id: local.id, title: "Updated", audioURL: nil, status: "completed",
            ownerId: "user-1", createdAt: savedLocal.createdAt, updatedAt: savedLocal.updatedAt + 5000,
            durationMs: 1000, speakerCount: 1, segments: segs
        )
        XCTAssertTrue(try store.saveSynced(remoteUpdate))
        let afterUpdate = try XCTUnwrap(store.list().first(where: { $0.id == local.id }))
        XCTAssertEqual(afterUpdate.title, "Updated")
        XCTAssertEqual(afterUpdate.audioURL, localAudio)
        XCTAssertTrue(afterUpdate.hasAudio)

        // Active recording/processing entries are never overwritten by sync.
        for activeStatus in ["recording", "processing"] {
            var active = store.create(title: activeStatus, extension: ".wav")
            try Data(count: 64).write(to: try XCTUnwrap(active.audioURL))
            active.status = activeStatus
            active.segments = segs
            try store.save(active)
            let savedActive = try XCTUnwrap(store.list().first(where: { $0.id == active.id }))
            let incoming = Recording(
                id: active.id, title: "Overwrite", audioURL: nil, status: "completed",
                ownerId: "user-1", createdAt: savedActive.createdAt, updatedAt: savedActive.updatedAt + 10000,
                segments: segs
            )
            XCTAssertFalse(try store.saveSynced(incoming))
        }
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
