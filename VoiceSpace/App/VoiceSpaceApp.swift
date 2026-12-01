import SwiftUI

@main
struct VoiceSpaceApp: App {
    var body: some Scene {
        WindowGroup { RootView() }
    }
}

/// MainActivity routing: questions (once) → registration → account workspace.
@MainActor
struct RootView: View {
    enum Screen: Equatable { case checking, onboarding(Int), login, workspace(AuthUser) }

    @StateObject private var auth = AuthController()
    @ObservedObject private var theme = AppTheme.shared
    @State private var screen: Screen = .checking
    @State private var workspace: WorkspaceModel?
    @State private var failure: String?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            switch screen {
            case .checking:
                ZStack { Color(hex: 0xFF1D1D1D).ignoresSafeArea(); ProgressView().tint(Color(hex: 0xFF3AA8FD)).controlSize(.large) }
            case .onboarding(let page):
                OnboardingView(page: page) { screen = .login }.id(page)
            case .login:
                LoginView(auth: auth) { page in screen = .onboarding(page) }
            case .workspace:
                if let workspace { WorkspaceView(model: workspace) } else {
                    Text(failure ?? L.s("op_opening_recordings")).foregroundStyle(theme.MUTED)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(theme.BG)
                }
            }
        }
        .id(theme.language)
        .onAppear(perform: start)
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { workspace?.sceneBackgrounded() }
            if case .workspace = screen { return }
            phase == .active ? auth.resume() : auth.pause()
        }
        .onChange(of: auth.user) { _, user in
            if let user { open(user) }
        }
        .onChange(of: auth.signedOut) { _, out in
            guard out else { return }
            if case .workspace = screen { workspace = nil }
            if case .onboarding = screen { return }
            screen = .login
        }
        .onChange(of: auth.error) { _, code in
            // Errors while checking a stored session fall back to the registration screen.
            if code != nil, screen == .checking { screen = .login }
        }
        .onOpenURL { url in if url.scheme == "voicespace", url.host == "auth" { auth.restore() } }
    }

    private func start() {
        #if DEBUG
        // Debug-only entry for UI checks: -VSScreen onboarding|login|workspace, -VSTab 0...3, -VSDialog models|message|signin|incomplete, -VSOpen <id>, -VSPage 1...6
        switch UserDefaults.standard.string(forKey: "VSScreen") {
        case "onboarding": screen = .onboarding(0); return
        case "login":
            screen = .login
            if let provider = UserDefaults.standard.string(forKey: "VSLogin") {
                NSLog("VS login debug provider: %@", provider)
                Task { try? await Task.sleep(nanoseconds: 1_500_000_000); NSLog("VS login begin: %@", provider); auth.begin(provider) }
            }
            return
        case "workspace": open(AuthUser(id: "device", name: L.s("op_local_account")), local: true); return
        default: break
        }
        #endif
        if !UserDefaults.standard.bool(forKey: "onboarding.complete") {
            screen = .onboarding(min(1, max(0, UserDefaults.standard.integer(forKey: "onboarding.page")))); return
        }
        if !auth.configured { screen = .login; return }
        screen = .checking
        auth.resume()
    }

    private func open(_ user: AuthUser, local: Bool = false) {
        auth.pause()
        if workspace?.owner != user.id {
            do {
                let model = try WorkspaceModel(owner: user.id, displayName: user.name, avatarUrl: user.avatarUrl, local: local)
                model.onSignOut = { auth.logout() }
                model.onSignIn = { workspace = nil; screen = .login }
                #if DEBUG
                if UserDefaults.standard.object(forKey: "VSTab") != nil { model.tab = UserDefaults.standard.integer(forKey: "VSTab") }
                if let id = UserDefaults.standard.string(forKey: "VSOpen") { model.openRecording(id) }
                switch UserDefaults.standard.string(forKey: "VSDialog") {
                case "models": model.models()
                case "message": model.message(L.s("op_models_downloaded"), L.s("op_models_downloaded_detail"))
                case "signin": model.signOut()
                case "record": model.record()
                case "incomplete": model.message(L.s("op_download_incomplete"), "/data/user/0/com.voicespace.app/no_backup/speech-compact-v2/v3_e2e_rnnt_encoder.int8.onnx: open failed: EACCES (Permission denied)")
                default: break
                }
                #endif
                workspace = model; failure = nil
            } catch { workspace = nil; failure = L.s("op_import_error_detail") }
        } else { workspace?.avatarUrl = user.avatarUrl }
        screen = .workspace(user)
    }
}
