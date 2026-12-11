import Foundation
import Security

/// Background, non-blocking RSA-2048 encrypted chat sync. Never blocks local usage.
/// Wire-compatible with Android CloudSync.java.
final class CloudSync: @unchecked Sendable {
    private struct Pending {
        let store: RecordingStore
        let userId: String
        let token: String
        let onMerged: @Sendable () -> Void
    }

    private struct SyncHttpError: Error {
        let status: Int
        let code: String
    }

    private static let maxResponseBytes = 4 * 1024 * 1024
    private static let keychainAccount = "rsa_priv"
    private static let registeredKey = "sync.registered"
    private static let queryValueAllowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))

    private let baseURL: String
    private let defaults: UserDefaults
    private let keychainService: String
    private let session: URLSession
    private let lock = NSLock()
    private var generation: Int = 0
    private var running: Bool = false
    private var pending: Pending?
    private var activeTask: Task<Void, Never>?
    private var cachedServerKeyId: String?
    private var cachedServerPublicKey: SecKey?

    init(
        baseURL: String = AuthClient.baseURL,
        defaults: UserDefaults = .standard,
        keychainService: String = "com.voicespace.app.sync"
    ) {
        self.baseURL = baseURL
        self.defaults = defaults
        self.keychainService = keychainService
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        #if DEBUG
        let proxyPort = UserDefaults.standard.integer(forKey: "VSPROXY")
        if proxyPort > 0 {
            configuration.connectionProxyDictionary = [
                "HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": proxyPort,
                "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": proxyPort,
            ]
        }
        #endif
        self.session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    deinit {
        session.invalidateAndCancel()
    }

    func cancel() {
        let task: Task<Void, Never>? = lock.withLock {
            generation &+= 1
            pending = nil
            return activeTask
        }
        task?.cancel()
    }

    func syncAsync(
        store: RecordingStore,
        userId: String,
        token: String,
        onMerged: @escaping @Sendable () -> Void
    ) {
        guard !userId.isEmpty, !token.isEmpty, !baseURL.isEmpty else { return }
        let job = Pending(store: store, userId: userId, token: token, onMerged: onMerged)
        let shouldStart: Bool = lock.withLock {
            if running {
                pending = job
                return false
            }
            running = true
            return true
        }
        if shouldStart {
            dispatch(job)
        }
    }

    private func isCurrent(_ gen: Int) -> Bool {
        lock.withLock { generation == gen }
    }

    private func dispatch(_ job: Pending) {
        let gen = lock.withLock { generation }
        let task = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            do {
                if self.isCurrent(gen) {
                    let merged = try await self.syncBlocking(store: job.store, userId: job.userId, token: job.token, gen: gen)
                    if merged && self.isCurrent(gen) {
                        job.onMerged()
                    }
                }
            } catch {
                // Offline or transient server failure: keep local data untouched and retry later.
            }
            let next: Pending? = self.lock.withLock {
                let queued = self.pending
                self.pending = nil
                if queued == nil {
                    self.running = false
                    self.activeTask = nil
                }
                return queued
            }
            if let next {
                self.dispatch(next)
            }
        }
        lock.withLock {
            if running { activeTask = task }
        }
    }

    private func syncBlocking(store: RecordingStore, userId: String, token: String, gen: Int) async throws -> Bool {
        let deviceKey = try loadOrCreateDeviceKey()
        let clientKeyId = try SyncCrypto.keyId(deviceKey.publicKey)
        _ = try await ensureServerKey(token: token)
        if !isCurrent(gen) { return false }
        try await ensureDeviceKeyRegistered(userId: userId, clientKeyId: clientKeyId, publicKey: deviceKey.publicKey, token: token)

        // Upload pass
        let local = store.list()
        for entry in local {
            if !isCurrent(gen) { return false }
            if entry.status == "recording" || entry.status == "processing" { continue }
            if !RecordingStore.isValidUUID(entry.id) { continue }
            if entry.segments.isEmpty { continue }
            // Strict account isolation: never upload another account's synced entries.
            if !entry.ownerId.isEmpty && entry.ownerId != userId { continue }
            let version = max(entry.updatedAt, max(entry.createdAt, 1))
            let uploadedKey = "sync.up.\(userId).\(entry.id)"
            let uploaded = (defaults.object(forKey: uploadedKey) as? NSNumber)?.int64Value ?? 0
            if uploaded >= version { continue }
            do {
                try await uploadEntry(entry, userId: userId, clientKeyId: clientKeyId, clientPublic: deviceKey.publicKey, token: token)
                store.claimOwner(id: entry.id, ownerId: userId)
                defaults.set(NSNumber(value: version), forKey: uploadedKey)
            } catch let error as SyncHttpError {
                if error.status == 401 { throw error }
                // Skip single bad/oversized entry without aborting remaining sync.
            }
        }

        // Download pass
        let cursorKey = "sync.cursor.\(userId).\(clientKeyId)"
        var cursor = (defaults.object(forKey: cursorKey) as? NSNumber)?.int64Value ?? 0
        var merged = false
        let encodedKeyId = clientKeyId.addingPercentEncoding(withAllowedCharacters: Self.queryValueAllowed) ?? clientKeyId
        for _ in 0..<50 {
            if !isCurrent(gen) { return merged }
            let remote = try await request(
                method: "GET",
                path: "/sync/chats?clientKeyId=\(encodedKeyId)&since=\(cursor)&limit=50",
                body: nil,
                token: token
            )
            if let chats = remote["chats"] as? [[String: Any]] {
                for item in chats {
                    if !isCurrent(gen) { return merged }
                    guard let id = item["id"] as? String, RecordingStore.isValidUUID(id) else { continue }
                    guard let iv = item["iv"] as? String,
                          let ciphertext = item["ciphertext"] as? String,
                          let wrappedKeyClient = item["wrappedKeyClient"] as? String else { continue }
                    do {
                        let env = SyncCrypto.Envelope(
                            iv: iv,
                            ciphertext: ciphertext,
                            wrappedKeyClient: wrappedKeyClient,
                            wrappedKeyServer: ""
                        )
                        let plain = try SyncCrypto.decrypt(envelope: env, userId: userId, chatId: id, clientPrivate: deviceKey.privateKey)
                        guard let json = try JSONSerialization.jsonObject(with: plain) as? [String: Any],
                              let entry = Self.parseEntry(json, expectedId: id, ownerId: userId) else { continue }
                        if isCurrent(gen), try store.saveSynced(entry) {
                            merged = true
                        }
                    } catch {
                        // Skip undecryptable or malformed record without breaking remaining chats.
                    }
                }
            }
            let nextCursor = Self.int64(remote["nextCursor"]) ?? cursor
            if nextCursor > cursor {
                cursor = nextCursor
                defaults.set(NSNumber(value: cursor), forKey: cursorKey)
            }
            let hasMore = (remote["hasMore"] as? Bool) ?? false
            if !hasMore { break }
        }
        return merged
    }

    private func uploadEntry(
        _ entry: Recording,
        userId: String,
        clientKeyId: String,
        clientPublic: SecKey,
        token: String
    ) async throws {
        let payload = try Self.serializeEntry(entry)
        for attempt in 0..<2 {
            let (serverKeyId, serverPublic) = try await ensureServerKey(token: token)
            let env = try SyncCrypto.encrypt(
                plaintext: payload,
                userId: userId,
                chatId: entry.id,
                clientPublic: clientPublic,
                serverPublic: serverPublic
            )
            let body: [String: Any] = [
                "updatedAt": max(entry.updatedAt, max(entry.createdAt, 1)),
                "iv": env.iv,
                "ciphertext": env.ciphertext,
                "wrappedKeyClient": env.wrappedKeyClient,
                "wrappedKeyServer": env.wrappedKeyServer,
                "clientKeyId": clientKeyId,
                "serverKeyId": serverKeyId,
            ]
            do {
                _ = try await request(method: "PUT", path: "/sync/chats/\(entry.id)", body: body, token: token)
                return
            } catch let error as SyncHttpError {
                if error.status == 409 && attempt == 0 {
                    lock.withLock {
                        cachedServerKeyId = nil
                        cachedServerPublicKey = nil
                    }
                    continue
                }
                throw error
            }
        }
    }

    private func ensureServerKey(token: String) async throws -> (id: String, key: SecKey) {
        if let cached = lock.withLock({ () -> (String, SecKey)? in
            guard let id = cachedServerKeyId, let key = cachedServerPublicKey else { return nil }
            return (id, key)
        }) {
            return cached
        }
        let response = try await request(method: "GET", path: "/sync/public-key", body: nil, token: token)
        guard let pem = response["publicKeyPem"] as? String else {
            throw SyncCryptoError("Missing server publicKeyPem")
        }
        let key = try SyncCrypto.parsePublicPem(pem)
        let computedId = try SyncCrypto.keyId(key)
        guard computedId == (response["keyId"] as? String) else {
            throw SyncCryptoError("Server key fingerprint mismatch")
        }
        lock.withLock {
            cachedServerKeyId = computedId
            cachedServerPublicKey = key
        }
        return (computedId, key)
    }

    private func ensureDeviceKeyRegistered(userId: String, clientKeyId: String, publicKey: SecKey, token: String) async throws {
        let marker = "\(userId):\(clientKeyId)"
        if defaults.string(forKey: Self.registeredKey) == marker { return }
        let body: [String: Any] = ["publicKeyPem": try SyncCrypto.toPublicPem(publicKey)]
        _ = try await request(method: "POST", path: "/sync/device-key", body: body, token: token)
        defaults.set(marker, forKey: Self.registeredKey)
    }

    private var keyQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
        ]
    }

    private func loadOrCreateDeviceKey() throws -> SyncKeyPair {
        lock.lock(); defer { lock.unlock() }
        var readQuery = keyQuery
        readQuery[kSecReturnData as String] = true
        readQuery[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(readQuery as CFDictionary, &result)
        if status == errSecSuccess, var der = result as? Data {
            defer {
                if !der.isEmpty { der.resetBytes(in: der.startIndex..<der.endIndex) }
            }
            do {
                return try SyncCrypto.parsePrivateDer(der)
            } catch {
                SecItemDelete(keyQuery as CFDictionary)
                defaults.removeObject(forKey: Self.registeredKey)
            }
        } else if status != errSecItemNotFound {
            SecItemDelete(keyQuery as CFDictionary)
            defaults.removeObject(forKey: Self.registeredKey)
        }

        let created = try SyncCrypto.generateKeyPair()
        var der = try SyncCrypto.exportPrivateDer(created.privateKey)
        defer {
            if !der.isEmpty { der.resetBytes(in: der.startIndex..<der.endIndex) }
        }
        let updateStatus = SecItemUpdate(keyQuery as CFDictionary, [kSecValueData as String: der] as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addQuery = keyQuery
            addQuery[kSecValueData as String] = der
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess else {
                throw SyncCryptoError("Cannot persist device sync key")
            }
        } else if updateStatus != errSecSuccess {
            throw SyncCryptoError("Cannot persist device sync key")
        }
        defaults.removeObject(forKey: Self.registeredKey)
        return created
    }

    private func request(method: String, path: String, body: [String: Any]?, token: String) async throws -> [String: Any] {
        guard let url = URL(string: baseURL + path) else {
            throw SyncHttpError(status: 0, code: "network_error")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            #if DEBUG
            if request.url?.scheme == "https",
               let fallback = try? await AuthClient.resolveViaDoh(request.url?.host),
               let ipURL = URL(string: "https://\(fallback.ip)\(path)\(fallback.query)") {
                AuthClient.fallbackHost = fallback.host
                var ipRequest = request
                ipRequest.url = ipURL
                ipRequest.setValue(fallback.host, forHTTPHeaderField: "Host")
                (data, response) = try await session.data(for: ipRequest)
            } else {
                throw SyncHttpError(status: 0, code: "network_error")
            }
            #else
            throw SyncHttpError(status: 0, code: "network_error")
            #endif
        }
        guard let http = response as? HTTPURLResponse else {
            throw SyncHttpError(status: 0, code: "network_error")
        }
        guard data.count <= Self.maxResponseBytes else {
            throw SyncHttpError(status: http.statusCode, code: "response_too_large")
        }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw SyncHttpError(status: http.statusCode, code: http.statusCode >= 300 ? "network_error" : "invalid_response")
        }
        if http.statusCode >= 300 {
            throw SyncHttpError(status: http.statusCode, code: json["error"] as? String ?? "sync_error")
        }
        return json
    }

    private static func serializeEntry(_ entry: Recording) throws -> Data {
        let segments: [[String: Any]] = entry.segments.map { s in
            [
                "startMs": s.startMs,
                "endMs": s.endMs,
                "speaker": s.speaker,
                "text": s.text,
            ]
        }
        let json: [String: Any] = [
            "id": entry.id,
            "title": entry.title,
            "status": entry.status,
            "createdAt": entry.createdAt,
            "updatedAt": max(entry.updatedAt, entry.createdAt),
            "durationMs": entry.durationMs,
            "speakerCount": entry.speakerCount,
            "segments": segments,
        ]
        return try JSONSerialization.data(withJSONObject: json)
    }

    private static func sanitizeStatus(_ status: String?) -> String {
        switch status {
        case "completed", "speaker_error", "no_speech", "saved", "failed":
            return status!
        default:
            return "completed"
        }
    }

    private static func parseEntry(_ json: [String: Any], expectedId: String, ownerId: String) -> Recording? {
        guard (json["id"] as? String) == expectedId else { return nil }
        let title = json["title"] as? String ?? ""
        let status = sanitizeStatus(json["status"] as? String)
        let createdAt = int64(json["createdAt"]) ?? 0
        let updatedAt = max(int64(json["updatedAt"]) ?? createdAt, createdAt)
        let durationMs = int64(json["durationMs"]) ?? 0
        let speakerCount = int(json["speakerCount"]) ?? 0
        var segments: [Segment] = []
        if let rawSegments = json["segments"] as? [Any] {
            for raw in rawSegments {
                guard let item = raw as? [String: Any] else { return nil }
                segments.append(Segment(
                    startMs: int64(item["startMs"]) ?? 0,
                    endMs: int64(item["endMs"]) ?? 0,
                    speaker: item["speaker"] as? String ?? "",
                    text: item["text"] as? String ?? ""
                ))
            }
        }
        return Recording(
            id: expectedId,
            title: title,
            audioURL: nil,
            status: status,
            ownerId: ownerId,
            createdAt: createdAt,
            updatedAt: updatedAt,
            durationMs: durationMs,
            speakerCount: speakerCount,
            segments: segments
        )
    }

    private static func int64(_ value: Any?) -> Int64? {
        guard let num = value as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        return num.int64Value
    }

    private static func int(_ value: Any?) -> Int? {
        guard let num = value as? NSNumber, CFGetTypeID(num) != CFBooleanGetTypeID() else { return nil }
        return num.intValue
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest
        ) async -> URLRequest? { nil }

        #if DEBUG
        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            didReceive challenge: URLAuthenticationChallenge
        ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
               let trust = challenge.protectionSpace.serverTrust,
               let host = AuthClient.fallbackHost {
                var error: CFError?
                SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString))
                if SecTrustEvaluateWithError(trust, &error) {
                    return (.useCredential, URLCredential(trust: trust))
                }
                return (.cancelAuthenticationChallenge, nil)
            }
            return (.performDefaultHandling, nil)
        }
        #endif
    }
}
