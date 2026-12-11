import AuthenticationServices
import Foundation
import UIKit

/// Browser OIDC coordinator; local session opens immediately, server sync runs in background.
@MainActor
final class AuthController: NSObject, ObservableObject {
    @Published private(set) var busy = false
    @Published private(set) var waiting = false
    @Published private(set) var user: AuthUser?
    @Published private(set) var signedOut = false
    @Published var error: String?

    let client: AuthClient
    private var resumed = false, running = false
    private var generation = 0
    private var poll: Task<Void, Never>?
    private var browserOpen = false

    init(client: AuthClient = AuthClient()) { self.client = client }

    var configured: Bool { client.configured }

    nonisolated static func loadLocal(_ client: AuthClient) -> AuthState {
        do { return try client.load() }
        catch { client.clear(); return AuthState() }
    }

    nonisolated static func hasPendingAuth(_ state: AuthState) -> Bool {
        state.requestId != nil && (state.expires ?? 0) > Int64(Date().timeIntervalSince1970 * 1000)
    }

    nonisolated static func hasToken(_ state: AuthState) -> Bool {
        !(state.token ?? "").isEmpty
    }

    nonisolated static func cachedUser(_ state: AuthState) -> AuthUser? {
        state.user
    }

    func resume() { resumed = true; restore() }
    func pause() { resumed = false; poll?.cancel(); poll = nil }

    func syncInBackground() {
        guard configured else { return }
        let version = generation
        let client = client
        Task.detached {
            var state = Self.loadLocal(client)
            guard Self.hasToken(state), let token = state.token else { return }
            do {
                let me = try await client.request("/me", body: nil, token: token)
                guard let signed = AuthUser(json: me["user"]) else { return }
                state.user = signed
                try? client.save(state)
                await MainActor.run {
                    guard version == self.generation else { return }
                    self.waiting = false
                    self.user = signed
                    self.signedOut = false
                }
            } catch let error as AuthError where error.code == "unauthorized" {
                client.clear()
                await MainActor.run {
                    guard version == self.generation else { return }
                    self.markSignedOut()
                }
            } catch {
                // Offline or transient failure: keep local session.
            }
        }
    }

    private func execute(_ work: @escaping () async throws -> (() -> Void)) {
        guard !running else { return }
        running = true
        busy = true
        let version = generation
        NSLog("VS execute start running=%d", running ? 1 : 0)
        Task {
            NSLog("VS execute task begin")
            let completion: () -> Void
            do { completion = try await work(); NSLog("VS execute work ok") }
            catch { NSLog("VS execute work error: %@", String(describing: error))
                let code = (error as? AuthError)?.code ?? "network_error"
                completion = { self.error = code }
            }
            running = false
            guard version == generation else { return }
            busy = false
            completion()
        }
    }

    func begin(_ provider: String) {
        guard configured else { error = "provider_not_configured"; return }
        // A fresh attempt must interrupt any leftover waiting loop (stale requestId in Keychain),
        // otherwise execute() below would be dropped while running stays busy.
        generation += 1
        poll?.cancel(); poll = nil
        waiting = false
        running = false
        busy = false
        error = nil
        execute { [client] in
            let verifier = AuthClient.random()
            let response = try await client.request("/auth/start", body: ["provider": provider, "challenge": AuthClient.challenge(verifier)])
            guard let requestId = response["requestId"] as? String else { throw AuthError("invalid_response") }
            try client.save(AuthState(requestId: requestId, verifier: verifier,
                                      expires: Int64(Date().timeIntervalSince1970 * 1000) + 600_000))
            let url = response["authorizationUrl"] as? String ?? ""
            return { self.openBrowser(url) }
        }
    }

    /// A failed network request must not discard a browser approval or an existing session.
    func retry(_ provider: String) {
        let state = (try? client.load()) ?? AuthState()
        if state.requestId != nil || state.token != nil {
            resumed = true
            restore()
        } else {
            begin(provider)
        }
    }

    func restore() {
        guard resumed, configured else { return }
        execute { [client] in
            var state: AuthState
            do { state = try client.load() } catch { client.clear(); throw AuthError("storage_error") }
            if let requestId = state.requestId, let verifier = state.verifier {
                if (state.expires ?? 0) <= Int64(Date().timeIntervalSince1970 * 1000) {
                    client.clear(); throw AuthError("expired")
                }
                let result: [String: Any]
                do {
                    result = try await client.request("/auth/exchange", body: ["requestId": requestId, "verifier": verifier])
                } catch let error as AuthError {
                    if error.code != "rate_limited" { client.clear() }
                    throw error
                }
                guard let token = result["token"] as? String else {
                    return { self.scheduleWaiting() }
                }
                state = AuthState(token: token)
                // Identity comes from a successful server exchange (no extra /me round trip).
                if let exchanged = AuthUser(json: result["user"]) {
                    state.user = exchanged
                    try client.save(state)
                    return { self.waiting = false; self.user = exchanged; self.signedOut = false }
                }
                try client.save(state)
            }
            guard let token = state.token else { return { self.markSignedOut() } }
            do {
                let me = try await client.request("/me", body: nil, token: token)
                guard let signed = AuthUser(json: me["user"]) else { throw AuthError("invalid_response") }
                state.user = signed
                try client.save(state)
                return { self.waiting = false; self.user = signed; self.signedOut = false }
            } catch let error as AuthError {
                if error.code == "unauthorized" { client.clear() }
                throw error
            }
        }
    }

    private func scheduleWaiting() {
        guard resumed else { return }
        waiting = true
        poll?.cancel()
        poll = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            self?.restore()
        }
    }

    private func markSignedOut() { waiting = false; user = nil; signedOut = true }

    func cancel() {
        // Clear locally before network cleanup so a fresh begin() cannot be clobbered.
        generation += 1
        poll?.cancel(); poll = nil
        browserOpen = false
        running = false
        let client = client
        let configured = configured
        let state = try? client.load()
        client.clear()
        if configured, let state {
            Task.detached {
                // Local cancellation must work offline; server requests expire.
                if let requestId = state.requestId, let verifier = state.verifier {
                    _ = try? await client.request("/auth/cancel", body: ["requestId": requestId, "verifier": verifier])
                }
                if let token = state.token { _ = try? await client.request("/auth/logout", body: [:], token: token) }
            }
        }
        busy = false
        markSignedOut()
    }

    func logout() {
        generation += 1
        let version = generation
        poll?.cancel(); poll = nil
        waiting = false
        running = false
        busy = false
        signedOut = false
        let client = client
        let configured = configured
        Task.detached {
            do {
                defer { client.clear() }
                if configured, let state = try? client.load(), let token = state.token, !token.isEmpty {
                    _ = try? await client.request("/auth/logout", body: [:], token: token)
                }
            }
            await MainActor.run {
                guard version == self.generation else { return }
                self.markSignedOut()
            }
        }
    }

    #if DEBUG
    func applyDebugState(_ state: String) {
        switch state {
        case "waiting":
            error = nil
            busy = false
            waiting = true
        case "error":
            waiting = false
            busy = false
            error = "network_error"
        case "unavailable":
            waiting = false
            busy = false
            error = "provider_not_configured"
        default: break
        }
    }
    #endif

    private func openBrowser(_ value: String) {
        guard let url = URL(string: value), url.scheme == "https",
              ["accounts.google.com", "oauth.telegram.org"].contains(url.host ?? "") else {
            cancel(); error = "browser_unavailable"; return
        }
        // The simulator's ASWebAuthenticationSession finishes immediately without presenting a
        // browser (iOS 27), so open Safari directly; the server page links back to
        // voicespace://auth/return, which the app routes to restore().
        NSLog("VS open browser: %@", url.absoluteString)
        UIApplication.shared.open(url) { [weak self] opened in
            NSLog("VS open browser result: %@", opened ? "ok" : "failed")
            if !opened {
                Task { @MainActor in self?.cancel(); self?.error = "browser_unavailable" }
            }
        }
    }

    static func message(_ code: String) -> String {
        switch code {
        case "cancelled": return L.s("entry_error_cancelled")
        case "expired", "invalid_request": return L.s("entry_error_expired")
        case "unauthorized": return L.s("entry_error_unauthorized")
        case "provider_failed": return L.s("entry_error_provider")
        case "browser_unavailable": return L.s("entry_error_browser")
        case "storage_error": return L.s("entry_error_storage")
        default: return L.s("entry_error_connection")
        }
    }
}

extension AuthController: ASWebAuthenticationPresentationContextProviding {
    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
                .flatMap(\.windows).first { $0.isKeyWindow } ?? ASPresentationAnchor()
        }
    }
}
