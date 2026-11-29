import SwiftUI

/// Direct, accessible provider choice. No account is created until auth is configured.
struct LoginView: View {
    @ObservedObject var auth: AuthController
    var continueLocally: () -> Void
    @State private var selectedGoogle = true

    var body: some View {
        ZStack {
            AuroraBackground()
            ScrollView(showsIndicators: false) {
                VStack(spacing: 0) {
                    Spacer(minLength: 28).frame(maxHeight: .infinity).layoutPriority(-1)
                    VStack(spacing: 20) {
                        Image("VoiceMark").resizable().frame(width: 72, height: 72).accessibilityHidden(true)
                        Text("VoiceSpace").font(Theme.matter(28, relativeTo: .largeTitle)).tracking(-0.7)
                            .foregroundStyle(Theme.light).accessibilityAddTraits(.isHeader)
                    }
                    Spacer(minLength: 28).frame(maxHeight: 220)
                    VStack(spacing: 12) {
                        provider(google: true)
                        provider(google: false)
                        Button("Продолжить без аккаунта", action: continueLocally)
                            .font(Theme.matter(15)).foregroundStyle(Color(hex: 0xCBCED4))
                            .frame(maxWidth: .infinity, minHeight: 48)
                    }
                    .frame(maxWidth: 360)
                    Spacer(minLength: 28).frame(maxHeight: 120)
                }
                .padding(.horizontal, 28).padding(.vertical, 24)
                .containerRelativeFrame(.vertical, alignment: .center) { length, _ in length }
            }
        }
        .preferredColorScheme(.dark)
        .alert("Подтверждение входа", isPresented: .constant(auth.waiting)) {
            Button("Отменить", role: .cancel) { auth.cancel() }
        } message: { Text("Завершите вход в браузере и вернитесь в VoiceSpace.") }
        .alert(alertTitle, isPresented: Binding(get: { auth.error != nil }, set: { if !$0 { auth.error = nil } })) {
            if auth.error == "provider_not_configured" {
                Button("Понятно", role: .cancel) { }
            } else {
                Button("Повторить") { auth.begin(selectedGoogle ? "google" : "telegram") }
                Button("Закрыть", role: .cancel) { }
            }
        } message: {
            if let code = auth.error {
                Text(code == "provider_not_configured"
                     ? (selectedGoogle ? "Вход через Google ещё не настроен: нужны Client ID и настройки провайдера на сервере. Сейчас вход не выполняется."
                                       : "Вход через Telegram ещё не настроен: нужны настройки Login в BotFather и Client ID на сервере. Сейчас вход не выполняется.")
                     : AuthController.message(code))
            }
        }
    }

    private var alertTitle: String { auth.error == "provider_not_configured" ? "Вход ещё не подключён" : "Вход не выполнен" }

    private func provider(google: Bool) -> some View {
        Button {
            selectedGoogle = google
            auth.begin(google ? "google" : "telegram")
        } label: {
            HStack(spacing: 12) {
                Image(google ? "google_logo" : "telegram_logo").resizable().scaledToFit().frame(height: 20)
                    .accessibilityHidden(true)
                Text(google ? "Войти через Google" : "Войти через Telegram").font(Theme.matter(15))
                // Balance the start icon so the label stays on the button's true center axis.
                Color.clear.frame(width: 20, height: 20)
            }
            .foregroundStyle(google ? Color(hex: 0x1F1F1F) : Color(hex: 0xF2F2F2))
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(RoundedRectangle(cornerRadius: 14).fill(google ? Color(hex: 0xF2F2F2) : Color(hex: 0x292A2D)))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(google ? .clear : Color(hex: 0x505258), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(auth.busy)
        .opacity(auth.busy ? 0.65 : 1)
    }
}
