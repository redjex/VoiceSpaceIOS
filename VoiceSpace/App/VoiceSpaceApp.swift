import SwiftUI

@main
struct VoiceSpaceApp: App {
    var body: some Scene {
        WindowGroup { RootView() }
    }
}

/// Server-independent default: opens the local library. Login is reachable from the menu.
@MainActor
struct RootView: View {
    enum Screen: Equatable { case local, onboarding, login, account(AuthUser) }

    @StateObject private var auth = AuthController()
    @State private var screen: Screen = .local
    @State private var workspace: WorkspaceModel?
    @State private var failure: String?
    @State private var confirmLogout = false
    @AppStorage("onboarding.complete") private var onboardingComplete = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            switch screen {
            case .local, .account:
                if let workspace {
                    WorkspaceView(model: workspace, account: accountAction)
                } else {
                    VStack(spacing: 12) {
                        Text(failure ?? "Открываем записи…").foregroundStyle(Theme.muted).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.bg).padding()
                }
            case .onboarding:
                OnboardingView { onboardingComplete = true; screen = .login }
            case .login:
                LoginView(auth: auth) { screen = .local }
            }
        }
        .task(id: screen) { openWorkspace() }
        #if DEBUG
        // Debug-only entry for UI checks: -VSScreen onboarding|login, -VSOpen <recording id>
        .onAppear {
            switch UserDefaults.standard.string(forKey: "VSScreen") {
            case "onboarding": screen = .onboarding
            case "login": screen = .login
            default: break
            }
        }
        #endif
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { workspace?.sceneBackgrounded() }
            if screen == .login { phase == .active ? auth.resume() : auth.pause() }
        }
        .onChange(of: screen) { _, value in value == .login ? auth.resume() : auth.pause() }
        .onChange(of: auth.user) { _, user in
            if let user, screen == .login { screen = user.id.isEmpty ? .login : .account(user) }
        }
        .onChange(of: auth.signedOut) { _, out in
            if out, case .account = screen { screen = .login }
        }
        .onOpenURL { url in
            if url.scheme == "voicespace", url.host == "auth", screen == .login { auth.restore() }
        }
        .alert("Выйти из аккаунта?", isPresented: $confirmLogout) {
            Button("Выйти", role: .destructive) { auth.logout() }
            Button("Отмена", role: .cancel) { }
        } message: { Text("Записи останутся на этом устройстве и будут доступны после входа в тот же аккаунт.") }
    }

    private func openWorkspace() {
        let target: (owner: String, name: String, local: Bool)
        switch screen {
        case .local: target = ("device", "Без аккаунта · только на устройстве", true)
        case .account(let user): target = (user.id, user.name, false)
        default: workspace = nil; return
        }
        if let workspace, workspace.localMode == target.local, workspace.owner == target.owner { return }
        do {
            workspace = try WorkspaceModel(owner: target.owner, displayName: target.name, local: target.local)
            failure = nil
            #if DEBUG
            if let id = UserDefaults.standard.string(forKey: "VSOpen") { workspace?.open(id) }
            #endif
        } catch {
            workspace = nil
            failure = "Не удалось открыть хранилище записей. Проверьте свободное место."
        }
    }

    private func accountAction() {
        guard let workspace else { return }
        if workspace.working || workspace.importing {
            workspace.alert = WorkspaceAlert(title: "Идёт обработка", message: "Дождитесь завершения или отмените текущую операцию.")
            return
        }
        workspace.sceneBackgrounded()
        if workspace.localMode { screen = onboardingComplete ? .login : .onboarding }
        else { confirmLogout = true }
    }
}
