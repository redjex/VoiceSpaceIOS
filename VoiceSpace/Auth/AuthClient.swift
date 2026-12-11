import CryptoKit
import Foundation
import Security

struct AuthUser: Codable, Equatable {
    let id: String
    let name: String
    var avatarUrl: String? = nil
    var provider: String? = nil

    init(id: String, name: String, avatarUrl: String? = nil, provider: String? = nil) {
        self.id = id; self.name = name; self.avatarUrl = avatarUrl; self.provider = provider
    }
    init?(json: Any?) {
        guard let user = json as? [String: Any], let id = user["id"] as? String, !id.isEmpty else { return nil }
        self.init(id: id, name: user["name"] as? String ?? "",
                  avatarUrl: user["avatarUrl"] as? String,
                  provider: user["provider"] as? String)
    }
}

struct AuthError: Error, Equatable {
    let code: String
    init(_ code: String) { self.code = code }
}

/// Session state, protected by the Keychain (this device only, never backed up).
struct AuthState: Codable, Equatable {
    var requestId: String?
    var verifier: String?
    var expires: Int64?
    var token: String?
    var user: AuthUser? = nil
}

/// Provider secrets never enter the application.
final class AuthClient {
    static let baseURL: String = {
        let raw = (Bundle.main.object(forInfoDictionaryKey: "VSAuthBaseURL") as? String ?? "")
            .trimmingCharacters(in: .whitespaces)
        if raw.range(of: "^https://[A-Za-z0-9.:-]+$", options: .regularExpression) != nil { return raw }
        #if DEBUG
        // Simulator talking to a local development server.
        if raw.range(of: "^http://(localhost|127\\.0\\.0\\.1)(:[0-9]+)?$", options: .regularExpression) != nil { return raw }
        #endif
        return ""
    }()

    private let base: String
    private let service: String
    private let session: URLSession

    init(base: String = AuthClient.baseURL, service: String = "com.voicespace.app.session") {
        self.base = base
        self.service = service
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        #if DEBUG
        // Local CONNECT proxy (scripts/dev-proxy) resolves names on the host, where the DNS
        // works even when the simulator is behind a TUN VPN. TLS keeps its SNI through CONNECT.
        let proxyPort = UserDefaults.standard.integer(forKey: "VSPROXY")
        if proxyPort > 0 {
            configuration.connectionProxyDictionary = [
                "HTTPEnable": 1, "HTTPProxy": "127.0.0.1", "HTTPPort": proxyPort,
                "HTTPSEnable": 1, "HTTPSProxy": "127.0.0.1", "HTTPSPort": proxyPort,
            ]
        }
        #endif
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    var configured: Bool { !base.isEmpty }

    static func random() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        precondition(SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess)
        return base64url(Data(bytes))
    }
    static func challenge(_ verifier: String) -> String { base64url(Data(SHA256.hash(data: Data(verifier.utf8)))) }
    static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    func request(_ path: String, body: [String: String]?, token: String? = nil) async throws -> [String: Any] {
        guard let url = URL(string: base + path) else { throw AuthError("network_error") }
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch {
            NSLog("VS request error %@: %@", path, String(describing: error))
            #if DEBUG
            if let fallback = try? await Self.resolveViaDoh(request.url?.host) {
                Self.fallbackHost = fallback.host
                var ipRequest = request
                ipRequest.url = URL(string: "https://\(fallback.ip)\(path)\(fallback.query)")!
                ipRequest.setValue(fallback.host, forHTTPHeaderField: "Host")
                (data, response) = try await session.data(for: ipRequest)
            } else { throw AuthError("network_error") }
            #else
            throw AuthError("network_error")
            #endif
        }
        guard let http = response as? HTTPURLResponse else { throw AuthError("network_error") }
        guard data.count <= 65536,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AuthError(http.statusCode >= 300 ? "network_error" : "invalid_response")
        }
        if http.statusCode >= 300 { throw AuthError(json["error"] as? String ?? "network_error") }
        return json
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: "state"]
    }

    func save(_ state: AuthState) throws {
        let data = try JSONEncoder().encode(state)
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw AuthError("storage_error") }
        } else if update != errSecSuccess { throw AuthError("storage_error") }
    }

    func load() throws -> AuthState {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return AuthState() }
        guard status == errSecSuccess, let data = result as? Data else { throw AuthError("storage_error") }
        return try JSONDecoder().decode(AuthState.self, from: data)
    }

    func clear() { SecItemDelete(query as CFDictionary) }

    #if DEBUG
    /// Simulators behind a TUN VPN cannot resolve names (only IP traffic flows); resolve over
    /// Google DoH and connect by IP, validating the certificate against the real host name.
    static var fallbackHost: String?

    static func resolveViaDoh(_ host: String?) async throws -> (host: String, ip: String, query: String)? {
        guard let host, let url = URL(string: "https://8.8.8.8/resolve?name=\(host)&type=A") else { return nil }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let answers = json["Answer"] as? [[String: Any]] else { return nil }
        guard let ip = answers.compactMap({ $0["data"] as? String }).first(where: { !$0.contains(":") }) else { return nil }
        return (host, ip, "")
    }
    #endif

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
        #if DEBUG
        func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
               let trust = challenge.protectionSpace.serverTrust,
               let host = AuthClient.fallbackHost {
                var error: CFError?
                SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString))
                if SecTrustEvaluateWithError(trust, &error) {
                    return (.useCredential, URLCredential(trust: trust))
                }
                NSLog("VS trust failed for %@: %@", host, String(describing: error))
                return (.cancelAuthenticationChallenge, nil)
            }
            return (.performDefaultHandling, nil)
        }
        #endif
    }
}
