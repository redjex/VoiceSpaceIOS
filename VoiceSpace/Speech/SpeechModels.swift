import CryptoKit
import Foundation

/// Compact CPU exports of the same model families; pinned, resumable and SHA-256 checked.
final class SpeechModels {
    struct Spec {
        let name: String, size: Int64, sha256: String, base: String
    }
    static let reserve: Int64 = 96 * 1024 * 1024
    private static let asr = "https://huggingface.co/istupakov/gigaam-v3-onnx/resolve/322c3b29492673eb7d0b434bfa9dfb8653e34d02/"
    private static let diar = "https://huggingface.co/onnx-community/Nemotron-3-Diarization-ONNX/resolve/353b6f8ad2cac3580e982d7fbdf0a010786b0406/onnx/"
    static let files = [
        Spec(name: "v3_e2e_rnnt_encoder.int8.onnx", size: 224570477, sha256: "4e0e076a6076cd110277e529b8ac8f32cd5297f7fbebad5341ae8ddb7d00817b", base: asr),
        Spec(name: "v3_e2e_rnnt_decoder.onnx", size: 4599910, sha256: "7b0a16d67fd2cb37061decc93c69e364a9ab27afee3c57495d55b1c974cf7231", base: asr),
        Spec(name: "v3_e2e_rnnt_joint.onnx", size: 2712896, sha256: "602ff7017a93311aad34df1437c8d7f49911353c13d6eae7a6ee7b041339465c", base: asr),
        Spec(name: "v3_e2e_rnnt_vocab.txt", size: 13354, sha256: "39abae20e692998290c574e606f11a9edef2902a1995463fcff63d1490cf22b7", base: asr),
        Spec(name: "model_quantized.onnx", size: 364375, sha256: "fff7d18c7439c9fdc1c6c4dfec924cb42d3344264ca879780dfaf7ee886e6c1e", base: diar),
        Spec(name: "model_quantized.onnx_data", size: 120479872, sha256: "002d7483e1c865c35c82220fdb378f185ff213c6d35922b38ae421c8ec72c338", base: diar),
    ]

    let directory: URL
    private let manifest: [Spec]
    private let configuration: URLSessionConfiguration
    /// The auth server's model mirror (https://<auth>/models/), tried once before Hugging Face.
    private let mirror: String
    static var defaultMirror: String { AuthClient.baseURL.hasPrefix("https://") ? AuthClient.baseURL + "/models/" : "" }

    convenience init() throws {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        try self.init(directory: support.appendingPathComponent("speech-compact-v2", isDirectory: true), manifest: Self.files,
                      mirror: Self.defaultMirror)
    }

    /// Tiny manifests and custom configurations exercise the real installer in tests.
    init(directory: URL, manifest: [Spec], configuration: URLSessionConfiguration = .ephemeral, mirror: String = "") throws {
        self.mirror = mirror
        self.directory = directory
        self.manifest = manifest
        self.configuration = configuration
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var url = directory
        try? url.setResourceValues(values)
    }

    private func size(_ name: String) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(name).path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    var ready: Bool {
        guard let marker = try? String(contentsOf: directory.appendingPathComponent(".verified"), encoding: .utf8),
              marker == manifestStamp else { return false }
        return manifest.allSatisfy { size($0.name) == $0.size }
    }
    var totalBytes: Int64 { manifest.reduce(0) { $0 + $1.size } }
    var remainingBytes: Int64 {
        manifest.reduce(0) { total, spec in
            size(spec.name) == spec.size ? total : total + max(0, spec.size - min(spec.size, size(spec.name + ".part")))
        }
    }
    var freeBytes: Int64 {
        let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }
    var storageSummary: String { L.s("op_storage_summary", Self.mb(totalBytes), Self.mb(freeBytes)) }
    static func mb(_ bytes: Int64) -> String { L.s("op_megabytes", (bytes + 999_999) / 1_000_000) }

    func download(progress: @escaping (Int64, Int64) -> Void) async throws {
        try checkSpace(remainingBytes)
        var completed: Int64 = 0
        let total = totalBytes
        for spec in manifest {
            try Task.checkCancellation()
            let target = directory.appendingPathComponent(spec.name)
            if size(spec.name) == spec.size, try hash(target) == spec.sha256 {
                completed += spec.size; progress(completed, total); continue
            }
            let partial = directory.appendingPathComponent(spec.name + ".part")
            if size(spec.name + ".part") > spec.size { try FileManager.default.removeItem(at: partial) }
            try checkSpace(spec.size - size(spec.name + ".part"))
            let base = completed
            try await downloadVerified(spec, partial: partial) { bytes in progress(base + bytes, total) }
            try Task.checkCancellation()
            _ = try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: partial, to: target)
            completed += spec.size; progress(completed, total)
        }
        try Task.checkCancellation()
        try manifestStamp.write(to: directory.appendingPathComponent(".verified"), atomically: true, encoding: .utf8)
    }

    private func downloadVerified(_ spec: Spec, partial: URL, progress: @escaping (Int64) -> Void) async throws {
        var last: Error?
        for attempt in (mirror.isEmpty ? 0 : -1)..<3 {
            try Task.checkCancellation()
            let address = attempt < 0 ? mirror + spec.name
                : spec.base + spec.name + "?download=true&request=\(Int64(Date().timeIntervalSince1970 * 1000))"
            do {
                if size(spec.name + ".part") != spec.size { try await transfer(spec, url: URL(string: address)!, partial: partial, progress: progress) }
                if try hash(partial) == spec.sha256 { return }
                try? FileManager.default.removeItem(at: partial)
                throw TransferError(message: L.s("op_checksum_error", spec.name))
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                last = error
                // DNS failures repeat immediately; retrying only multiplies the timeout.
                if attempt >= 0, let url = error as? URLError, url.code == .cannotFindHost || url.code == .dnsLookupFailed { break }
            }
        }
        throw VoiceSpaceError(L.s("op_file_download_error", spec.name, Self.detail(last)))
    }

    private static func detail(_ error: Error?) -> String {
        guard let error else { return "" }
        if let url = error as? URLError, url.code == .cannotFindHost || url.code == .dnsLookupFailed {
            return L.s("op_dns_error", url.localizedDescription)
        }
        return error.localizedDescription
    }

    struct TransferError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private func transfer(_ spec: Spec, url: URL, partial: URL, progress: @escaping (Int64) -> Void) async throws {
        let offset = size(spec.name + ".part")
        guard url.scheme == "https" else { throw TransferError(message: "HTTPS required") }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        let delegate = Transfer(partial: partial, offset: offset, expected: spec.size, progress: progress,
                                checkSpace: { [weak self] in try self?.checkSpace($0) })
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: queue)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                delegate.continuation = continuation
                task.resume()
            }
        } onCancel: { task.cancel() }
    }

    private final class Transfer: NSObject, URLSessionDataDelegate {
        var continuation: CheckedContinuation<Void, Error>?
        private let partial: URL, expected: Int64, progress: (Int64) -> Void, checkSpace: (Int64) throws -> Void
        private var offset: Int64, received: Int64 = 0
        private var handle: FileHandle?
        private var failure: Error?

        init(partial: URL, offset: Int64, expected: Int64, progress: @escaping (Int64) -> Void, checkSpace: @escaping (Int64) throws -> Void) {
            self.partial = partial; self.offset = offset; self.expected = expected
            self.progress = progress; self.checkSpace = checkSpace
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            do {
                guard let http = response as? HTTPURLResponse else { throw TransferError(message: L.s("op_http_error", 0)) }
                let status = http.statusCode
                guard status == 200 || status == 206 else { throw TransferError(message: L.s("op_http_error", status)) }
                if status == 206 {
                    guard http.value(forHTTPHeaderField: "Content-Range") == "bytes \(offset)-\(expected - 1)/\(expected)" else {
                        throw TransferError(message: L.s("op_range_error"))
                    }
                } else { offset = 0 } // Ignored Range: truncate, never append a second full file.
                try checkSpace(expected - offset)
                if !FileManager.default.fileExists(atPath: partial.path) { FileManager.default.createFile(atPath: partial.path, contents: nil) }
                let file = try FileHandle(forWritingTo: partial)
                try file.truncate(atOffset: UInt64(offset))
                try file.seekToEnd()
                handle = file
                received = offset
                progress(received)
                completionHandler(.allow)
            } catch {
                failure = error
                completionHandler(.cancel)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard failure == nil, let handle else { return }
            do {
                guard received + Int64(data.count) <= expected else { throw TransferError(message: L.s("op_file_too_large")) }
                try handle.write(contentsOf: data)
                received += Int64(data.count)
                progress(received)
            } catch {
                failure = error
                dataTask.cancel()
            }
        }

        // Redirects stay on HTTPS (Hugging Face resolves to its CDN).
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(request.url?.scheme == "https" ? request : nil)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let handle {
                try? handle.synchronize()
                try? handle.close()
            }
            var result = failure ?? error
            if result == nil && received != expected { result = TransferError(message: L.s("op_connection_interrupted")) }
            if let result { continuation?.resume(throwing: result) } else { continuation?.resume() }
            continuation = nil
        }
    }

    private func checkSpace(_ required: Int64) throws {
        let free = freeBytes
        if free < required + Self.reserve {
            throw VoiceSpaceError(L.s("op_space_error", Self.mb(free), Self.mb(required), Self.mb(Self.reserve)))
        }
    }

    private var manifestStamp: String {
        var digest = SHA256()
        for spec in manifest { digest.update(data: Data([spec.name, String(spec.size), spec.sha256, spec.base].joined(separator: "|").utf8)) }
        return Hex.encode(digest.finalize())
    }

    private func hash(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var digest = SHA256()
        while let data = try handle.read(upToCount: 1 << 20), !data.isEmpty {
            try Task.checkCancellation()
            digest.update(data: data)
        }
        return Hex.encode(digest.finalize())
    }
}
