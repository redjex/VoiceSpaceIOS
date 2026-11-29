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

    convenience init() throws {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        try self.init(directory: support.appendingPathComponent("speech-compact-v2", isDirectory: true), manifest: Self.files)
    }

    /// Tiny manifests and custom configurations exercise the real installer in tests.
    init(directory: URL, manifest: [Spec], configuration: URLSessionConfiguration = .ephemeral) throws {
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
    var storageSummary: String { "Пакет \(Self.mb(totalBytes)) · свободно \(Self.mb(freeBytes))" }
    static func mb(_ bytes: Int64) -> String { "\((bytes + 999_999) / 1_000_000) МБ" }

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
            var last: Error?
            for _ in 0..<3 {
                try Task.checkCancellation()
                do {
                    try await transfer(spec, partial: partial) { bytes in progress(base + bytes, total) }
                    last = nil
                    break
                } catch let error as URLError where error.code != .cancelled {
                    last = error
                    // DNS failures repeat immediately; retrying only multiplies the timeout.
                    if error.code == .cannotFindHost || error.code == .dnsLookupFailed { break }
                } catch let error as TransferError {
                    last = error
                }
            }
            if let last {
                throw VoiceSpaceError("Не удалось скачать «\(spec.name)». Проверьте интернет. Скачанная часть сохранена — загрузку можно продолжить.\n" + Self.detail(last))
            }
            try Task.checkCancellation()
            if try size(spec.name + ".part") != spec.size || hash(partial) != spec.sha256 {
                try? FileManager.default.removeItem(at: partial)
                throw VoiceSpaceError("Файл «\(spec.name)» не прошёл проверку SHA-256. Повторите загрузку; повреждённая часть удалена.")
            }
            _ = try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: partial, to: target)
            completed += spec.size; progress(completed, total)
        }
        try Task.checkCancellation()
        try manifestStamp.write(to: directory.appendingPathComponent(".verified"), atomically: true, encoding: .utf8)
    }

    private static func detail(_ error: Error) -> String {
        if let error = error as? URLError, error.code == .cannotFindHost || error.code == .dnsLookupFailed {
            return "Не удалось определить адрес сервера моделей (DNS). Проверьте DNS, VPN и подключение устройства.\n" + error.localizedDescription
        }
        return error.localizedDescription
    }

    struct TransferError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    private func transfer(_ spec: Spec, partial: URL, progress: @escaping (Int64) -> Void) async throws {
        let offset = size(spec.name + ".part")
        if offset == spec.size { return }
        // Fresh resolver URLs avoid stale signed CDN redirects cached by proxies.
        var request = URLRequest(url: URL(string: spec.base + spec.name + "?download=true&request=\(Int64(Date().timeIntervalSince1970 * 1000))")!)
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
                guard let http = response as? HTTPURLResponse else { throw TransferError(message: "Сервер моделей: нет ответа") }
                let status = http.statusCode
                guard status == 200 || status == 206 else { throw TransferError(message: "Сервер моделей: HTTP \(status)") }
                if status == 206 {
                    guard http.value(forHTTPHeaderField: "Content-Range") == "bytes \(offset)-\(expected - 1)/\(expected)" else {
                        throw TransferError(message: "Сервер вернул некорректный диапазон загрузки")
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
                guard received + Int64(data.count) <= expected else { throw TransferError(message: "Размер файла больше ожидаемого") }
                try handle.write(contentsOf: data)
                received += Int64(data.count)
                progress(received)
            } catch {
                failure = error
                dataTask.cancel()
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let handle {
                try? handle.synchronize()
                try? handle.close()
            }
            var result = failure ?? error
            if result == nil && received != expected { result = TransferError(message: "Соединение прервано") }
            if let result { continuation?.resume(throwing: result) } else { continuation?.resume() }
            continuation = nil
        }
    }

    private func checkSpace(_ required: Int64) throws {
        let free = freeBytes
        if free < required + Self.reserve {
            throw VoiceSpaceError("Недостаточно места. Свободно: \(Self.mb(free)). Для загрузки нужно ещё \(Self.mb(required)) и \(Self.mb(Self.reserve)) запаса. Освободите место и повторите.")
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
