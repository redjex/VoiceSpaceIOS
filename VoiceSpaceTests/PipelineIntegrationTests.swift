import XCTest
@testable import VoiceSpace

/// Runs the real GigaAM + Nemotron pipeline when models are available.
/// xcodebuild test TEST_RUNNER_VOICESPACE_MODELS=/path/to/models TEST_RUNNER_VOICESPACE_AUDIO=/path/to/speech.aiff
final class PipelineIntegrationTests: XCTestCase {
    func testRealModelsTranscribeRussianSpeech() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let models = env["VOICESPACE_MODELS"], let audio = env["VOICESPACE_AUDIO"] else {
            throw XCTSkip("Set VOICESPACE_MODELS and VOICESPACE_AUDIO to run the real speech pipeline")
        }
        var entry = Recording(id: UUID().uuidString.lowercased(), title: "test", audioURL: URL(fileURLWithPath: audio), createdAt: 0)
        let started = Date()
        try await TranscriptionPipeline.process(&entry, models: URL(fileURLWithPath: models), cache: FileManager.default.temporaryDirectory) { _ in }
        let text = entry.segments.map(\.text).joined(separator: " ")
        var report = "status=\(entry.status) speakers=\(entry.speakerCount) seconds=\(Date().timeIntervalSince(started))\n"
        for segment in entry.segments { report += "[\(segment.startMs)-\(segment.endMs)] \(segment.speaker): \(segment.text)\n" }
        print(report)
        if let path = env["VOICESPACE_REPORT"] { try report.write(toFile: path, atomically: true, encoding: .utf8) }
        XCTAssertEqual(entry.status, "completed")
        XCTAssertTrue(text.lowercased().contains("распознавания"), text)
        XCTAssertGreaterThan(entry.speakerCount, 0)
    }
}
