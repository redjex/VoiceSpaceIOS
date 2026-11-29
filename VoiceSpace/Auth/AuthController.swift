import AuthenticationServices
import Foundation
import UIKit

/// Browser OIDC coordinator; a session is accepted only after a successful server /me.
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
    private var browser: ASWebAuthenticationSession?

    init(client: AuthClient = AuthClient()) { self.client = client }

    var configured: Bool { client.configured }

    func resume() { resumed = true; restore() }
    func pause() { resumed = false; poll?.cancel(); poll = nil }

    private func execute(_ work: @escaping () async throws -> (() -> Void)) {
        guard !running else { return }
        running = true
        busy = true
        let version = generation
        Task {
            let completion: () -> Void
            do { completion = try await work() }
            catch {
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
                try client.save(state)
            }
            guard let token = state.token else { return { self.markSignedOut() } }
            do {
                let me = try await client.request("/me", body: nil, token: token)
                guard let user = me["user"] as? [String: Any] else { throw AuthError("invalid_response") }
                let signed = AuthUser(id: user["id"] as? String ?? "", name: user["name"] as? String ?? "VoiceSpace")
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
        // Serial: the queued clear wins even if an exchange is in progress.
        generation += 1
        poll?.cancel(); poll = nil
        browser?.cancel(); browser = nil
        let client = client
        Task.detached {
            // Local cancellation must work offline; server requests expire.
            if let state = try? client.load() {
                if let requestId = state.requestId, let verifier = state.verifier {
                    _ = try? await client.request("/auth/cancel", body: ["requestId": requestId, "verifier": verifier])
                }
                if let token = state.token { _ = try? await client.request("/auth/logout", body: [:], token: token) }
            }
            client.clear()
        }
        busy = false
        markSignedOut()
    }

    func logout() {
        execute { [client] in
            let state = try client.load()
            if let token = state.token {
                do { _ = try await client.request("/auth/logout", body: [:], token: token) }
                catch let error as AuthError where error.code == "unauthorized" { }
            }
            client.clear()
            return { self.markSignedOut() }
        }
    }

    private func openBrowser(_ value: String) {
        guard let url = URL(string: value), url.scheme == "https",
              ["accounts.google.com", "oauth.telegram.org"].contains(url.host ?? "") else {
            cancel(); error = "browser_unavailable"; return
        }
        let session = ASWebAuthenticationSession(url: url, callbackURLScheme: "voicespace") { [weak self] _, _ in
            Task { @MainActor in
                self?.browser = nil
                // The server page links back to voicespace://auth/return; either way, ask the server.
                self?.restore()
            }
        }
        session.presentationContextProvider = self
        session.prefersEphemeralWebBrowserSession = false
        browser = session
        if !session.start() { cancel(); error = "browser_unavailable" }
    }

    static func message(_ code: String) -> String {
        switch code {
        case "cancelled": return "Вход отменён. Можно попробовать снова."
        case "expired", "invalid_request": return "Время входа истекло. Начните заново."
        case "unauthorized": return "Сессия истекла. Войдите снова."
        case "provider_failed": return "Провайдер не подтвердил вход. Попробуйте ещё раз."
        case "browser_unavailable": return "Не удалось открыть браузер."
        case "storage_error": return "Не удалось безопасно сохранить вход на устройстве."
        default: return "Не удалось связаться с сервером. Проверьте подключение и повторите попытку."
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
