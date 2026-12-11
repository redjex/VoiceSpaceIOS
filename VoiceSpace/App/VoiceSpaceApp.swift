import SwiftUI

@main
struct VoiceSpaceApp: App {
    var body: some Scene {
        WindowGroup { RootView() }
    }
}

/// MainActivity routing: questions (once) → registration / local-first workspace.
@MainActor
struct RootView: View {
    enum Screen: Equatable {
        case onboarding(Int)
        case login(returnToWorkspace: Bool, signedOutFlow: Bool, waiting: Bool)
        case workspace
    }

    @StateObject private var auth = AuthController()
    @ObservedObject private var theme = AppTheme.shared
    @State private var screen: Screen = .workspace
    @State private var workspace: WorkspaceModel?
    @State private var failure: String?
    @State private var signingOut = false
    @State private var started = false
    #if DEBUG
    @State private var appliedDebugWorkspaceArgs = false
    #endif
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            switch screen {
            case .onboarding(let page):
                OnboardingView(page: page) {
                    screen = .login(returnToWorkspace: false, signedOutFlow: false, waiting: false)
                }.id(page)
            case .login(let returnToWorkspace, let signedOutFlow, let waiting):
                LoginView(
                    auth: auth,
                    returnToWorkspace: returnToWorkspace,
                    signedOutFlow: signedOutFlow,
                    initialWaiting: waiting,
                    editQuestion: { page in screen = .onboarding(page) },
                    onContinueLocal: {
                        auth.pause()
                        UserDefaults.standard.set(false, forKey: "onboarding.signed_out")
                        openWorkspaceFromLocal(AuthController.loadLocal(auth.client))
                    }
                )
            case .workspace:
                if let workspace {
                    WorkspaceView(model: workspace)
                } else if let failure {
                    Text(failure).foregroundStyle(theme.MUTED)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(theme.BG)
                } else {
                    theme.BG.ignoresSafeArea()
                }
            }
        }
        .id(theme.language)
        .onAppear(perform: start)
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { workspace?.sceneBackgrounded() }
            if case .login = screen {
                if phase == .active {
                    if AuthController.hasPendingAuth(AuthController.loadLocal(auth.client)) {
                        auth.resume()
                    }
                } else {
                    auth.pause()
                }
            }
        }
        .onChange(of: auth.user) { _, user in
            guard let user else { return }
            let localState = AuthController.loadLocal(auth.client)
            let token = AuthController.hasToken(localState) ? localState.token : nil
            if case .workspace = screen, let workspace {
                workspace.setAccount(displayName: user.name, avatarUrl: user.avatarUrl, local: false, userId: user.id, token: token)
                workspace.triggerSync()
            } else {
                UserDefaults.standard.set(false, forKey: "onboarding.signed_out")
                openWorkspace(displayName: user.name, avatarUrl: user.avatarUrl, local: false, userId: user.id, token: token, sync: true)
            }
        }
        .onChange(of: auth.signedOut) { _, out in
            guard out else { return }
            if signingOut {
                signingOut = false
                UserDefaults.standard.set(true, forKey: "onboarding.signed_out")
                workspace?.cancelSync()
                workspace = nil
                screen = .login(returnToWorkspace: false, signedOutFlow: true, waiting: false)
                return
            }
            if case .workspace = screen, let workspace {
                workspace.cancelSync()
                workspace.setAccount(displayName: L.s("op_local_account"), avatarUrl: nil, local: true, userId: nil, token: nil)
            }
        }
        .onOpenURL { url in
            guard url.scheme == "voicespace", url.host == "auth" else { return }
            auth.error = nil
            if case .login(let ret, let signedOut, _) = screen {
                screen = .login(returnToWorkspace: ret, signedOutFlow: signedOut, waiting: true)
            } else {
                screen = .login(returnToWorkspace: workspace != nil, signedOutFlow: false, waiting: true)
            }
            auth.resume()
        }
    }

    private func start() {
        guard !started else { return }
        started = true
        #if DEBUG
        // Debug-only entry for UI checks:
        // -VSScreen onboarding|login|workspace, -VSSignedOut 1, -VSLoginState waiting|error|unavailable,
        // -VSLogin google|telegram, -VSSignedIn 1|<name>, -VSTab 0...3, -VSPage 1...10, -VSOpen <id>, -VSBanner 1|<text>
        switch UserDefaults.standard.string(forKey: "VSScreen") {
        case "onboarding":
            screen = .onboarding(0)
            return
        case "login":
            let signedOut = UserDefaults.standard.bool(forKey: "VSSignedOut")
            let loginState = UserDefaults.standard.string(forKey: "VSLoginState")
            screen = .login(returnToWorkspace: false, signedOutFlow: signedOut, waiting: loginState == "waiting")
            if let loginState { auth.applyDebugState(loginState) }
            if let provider = UserDefaults.standard.string(forKey: "VSLogin") {
                NSLog("VS login debug provider: %@", provider)
                Task { try? await Task.sleep(nanoseconds: 1_500_000_000); NSLog("VS login begin: %@", provider); auth.begin(provider) }
            }
            return
        case "workspace":
            let raw = UserDefaults.standard.string(forKey: "VSSignedIn")
            let signedIn = UserDefaults.standard.bool(forKey: "VSSignedIn")
                || (raw != nil && raw != "0" && raw?.lowercased() != "false" && raw?.lowercased() != "no")
            if signedIn {
                let name: String
                if let raw, !["1", "true", "yes"].contains(raw.lowercased()) { name = raw } else { name = "Alex" }
                openWorkspace(displayName: name, avatarUrl: nil, local: false, userId: "debug-user", token: "debug-token", sync: false)
            } else {
                openWorkspace(displayName: L.s("op_local_account"), avatarUrl: nil, local: true, userId: nil, token: nil, sync: false)
            }
            return
        default: break
        }
        #endif
        if !UserDefaults.standard.bool(forKey: "onboarding.complete") {
            screen = .onboarding(min(1, max(0, UserDefaults.standard.integer(forKey: "onboarding.page"))))
            return
        }
        let localState = AuthController.loadLocal(auth.client)
        let hasToken = AuthController.hasToken(localState)
        let signedOutFlow = UserDefaults.standard.bool(forKey: "onboarding.signed_out") && !hasToken
        let pendingAuth = AuthController.hasPendingAuth(localState)
        if !signedOutFlow && !pendingAuth {
            openWorkspaceFromLocal(localState)
        } else {
            screen = .login(returnToWorkspace: false, signedOutFlow: signedOutFlow, waiting: pendingAuth)
            if pendingAuth { auth.resume() }
        }
    }

    private func openWorkspaceFromLocal(_ localState: AuthState) {
        let hasToken = AuthController.hasToken(localState)
        let cached = AuthController.cachedUser(localState)
        if hasToken {
            openWorkspace(
                displayName: cached?.name ?? "",
                avatarUrl: cached?.avatarUrl,
                local: false,
                userId: cached?.id,
                token: localState.token,
                sync: true
            )
            auth.syncInBackground()
        } else {
            openWorkspace(
                displayName: L.s("op_local_account"),
                avatarUrl: nil,
                local: true,
                userId: nil,
                token: nil,
                sync: false
            )
        }
    }

    private func openWorkspace(displayName: String, avatarUrl: String?, local: Bool,
                               userId: String?, token: String?, sync: Bool) {
        auth.pause()
        UserDefaults.standard.set(false, forKey: "onboarding.signed_out")
        if let existing = workspace {
            existing.setAccount(displayName: displayName, avatarUrl: avatarUrl, local: local, userId: userId, token: token)
            if sync { existing.triggerSync() }
            screen = .workspace
            return
        }
        do {
            let model = try WorkspaceModel(displayName: displayName, avatarUrl: avatarUrl, local: local, userId: userId, token: token)
            model.onConfirmSignOut = {
                signingOut = true
                workspace?.cancelSync()
                auth.logout()
            }
            model.onOpenLogin = {
                workspace?.cancelSync()
                workspace = nil
                screen = .login(returnToWorkspace: true, signedOutFlow: false, waiting: false)
            }
            #if DEBUG
            if !appliedDebugWorkspaceArgs {
                appliedDebugWorkspaceArgs = true
                if UserDefaults.standard.object(forKey: "VSTab") != nil {
                    model.tab = UserDefaults.standard.integer(forKey: "VSTab")
                }
                let page = UserDefaults.standard.integer(forKey: "VSPage")
                if page > 0 { model.openPage(page) }
                if let id = UserDefaults.standard.string(forKey: "VSOpen") { model.openRecording(id) }
                if let banner = UserDefaults.standard.string(forKey: "VSBanner"),
                   banner != "0", banner.lowercased() != "false", banner.lowercased() != "no" {
                    if banner == "incomplete" {
                        model.showBanner(L.s("op_download_incomplete"), "/data/user/0/com.voicespace.app/no_backup/speech-compact-v2/v3_e2e_rnnt_encoder.int8.onnx: open failed: EACCES (Permission denied)")
                    } else if ["1", "true", "yes"].contains(banner.lowercased()) {
                        model.showBanner(L.s("op_models_downloaded"), L.s("op_models_downloaded_detail"))
                    } else {
                        model.showBanner(L.s("op_models_downloaded"), banner)
                    }
                }
                if UserDefaults.standard.string(forKey: "VSDialog") == "record" { model.record() }
            }
            #endif
            workspace = model
            failure = nil
            if sync { model.triggerSync() }
        } catch {
            workspace = nil
            failure = L.s("op_import_error_detail")
        }
        screen = .workspace
    }
}
