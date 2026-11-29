import CryptoKit
import XCTest
@testable import VoiceSpace

/// Serves a fixed payload, honouring Range like Hugging Face's CDN.
final class StubProtocol: URLProtocol {
    static var payload = Data()
    static var honourRange = true
    static var requests: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.append(request)
        var offset = 0
        if Self.honourRange, let range = request.value(forHTTPHeaderField: "Range"),
           let start = Int(range.dropFirst(6).dropLast()) { offset = start }
        let status = offset > 0 ? 206 : 200
        var headers = ["Content-Length": String(Self.payload.count - offset)]
        if status == 206 { headers["Content-Range"] = "bytes \(offset)-\(Self.payload.count - 1)/\(Self.payload.count)" }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!,
                            cacheStoragePolicy: .notAllowed)
        let body = Self.payload.subdata(in: offset..<Self.payload.count)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}

final class SpeechModelsTests: XCTestCase {
    private var temp: URL!
    private var configuration: URLSessionConfiguration!

    override func setUpWithError() throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        configuration = .ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        StubProtocol.payload = Data((0..<200_000).map { UInt8($0 % 251) })
        StubProtocol.honourRange = true
        StubProtocol.requests = []
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: temp) }

    private func spec(sha: String? = nil) -> SpeechModels.Spec {
        SpeechModels.Spec(name: "model.bin", size: Int64(StubProtocol.payload.count),
                          sha256: sha ?? Hex.sha256(StubProtocol.payload), base: "https://models.test/")
    }

    func testDownloadResumesWithRangeAndVerifies() async throws {
        let models = try SpeechModels(directory: temp, manifest: [spec()], configuration: configuration)
        XCTAssertFalse(models.ready)
        // A partial file left by an interrupted earlier session.
        try StubProtocol.payload.prefix(50_000).write(to: temp.appendingPathComponent("model.bin.part"))
        XCTAssertEqual(models.remainingBytes, Int64(StubProtocol.payload.count - 50_000))
        try await models.download { _, _ in }
        XCTAssertTrue(models.ready)
        XCTAssertEqual(StubProtocol.requests.count, 1)
        XCTAssertEqual(StubProtocol.requests[0].value(forHTTPHeaderField: "Range"), "bytes=50000-")
        XCTAssertEqual(try Data(contentsOf: temp.appendingPathComponent("model.bin")), StubProtocol.payload)
        XCTAssertEqual(models.remainingBytes, 0)
    }

    func testIgnoredRangeRewritesInsteadOfDuplicating() async throws {
        let models = try SpeechModels(directory: temp, manifest: [spec()], configuration: configuration)
        try StubProtocol.payload.prefix(1000).write(to: temp.appendingPathComponent("model.bin.part"))
        StubProtocol.honourRange = false
        try await models.download { _, _ in }
        XCTAssertEqual(try Data(contentsOf: temp.appendingPathComponent("model.bin")), StubProtocol.payload)
    }

    func testHashMismatchDeletesPartial() async throws {
        let models = try SpeechModels(directory: temp, manifest: [spec(sha: String(repeating: "0", count: 64))], configuration: configuration)
        do {
            try await models.download { _, _ in }
            XCTFail("expected SHA-256 failure")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("SHA-256"))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: temp.appendingPathComponent("model.bin.part").path))
        XCTAssertFalse(models.ready)
    }
}
