import SwiftUI

/// Direct, accessible provider choice. No account is created until auth is configured.
struct LoginView: View {
    @ObservedObject var auth: AuthController
    var continueLocally: () -> Void
    @State private var selectedGoogle = true

    var body: some View {
        ZStack {
            AuroraBackground()
            GeometryReader { viewport in
                ScrollView(showsIndicators: false) {
                    WeightedVStack(minHeight: viewport.size.height - 48) {
                        Color.clear.layoutWeight(1.15, minimum: 28)
                        VStack(spacing: 0) {
                            Image("VoiceMark").resizable().frame(width: 72, height: 72).accessibilityHidden(true)
                            Color.clear.frame(height: 20)
                            Text("VoiceSpace").font(Theme.matter(28)).tracking(-0.7)
                                .foregroundStyle(Theme.light).accessibilityAddTraits(.isHeader)
                        }
                        .frame(maxWidth: .infinity)
                        Color.clear.layoutWeight(0.85, minimum: 28)
                        VStack(spacing: 12) {
                            provider(google: true)
                            provider(google: false)
                            Button("Продолжить без аккаунта", action: continueLocally).buttonStyle(LegacyButtonStyle())
                        }
                        .frame(maxWidth: 360)
                        .frame(maxWidth: .infinity)
                        Color.clear.layoutWeight(0.45, minimum: 28)
                    }
                    .padding(.horizontal, 28).padding(.vertical, 24)
                }
            }
        }
        .preferredColorScheme(.dark)
        .overlay {
            if auth.waiting {
                LegacyDialog(title: "Подтверждение входа", message: "Завершите вход в браузере и вернитесь в VoiceSpace.",
                             buttons: [("Отменить", { auth.cancel() })])
            } else if let code = auth.error {
                if code == "provider_not_configured" {
                    LegacyDialog(title: "Вход ещё не подключён",
                                 message: selectedGoogle
                                    ? "Вход через Google ещё не настроен: нужны Client ID и настройки провайдера на сервере. Сейчас вход не выполняется."
                                    : "Вход через Telegram ещё не настроен: нужны настройки Login в BotFather и Client ID на сервере. Сейчас вход не выполняется.",
                                 buttons: [("Понятно", { auth.error = nil })], dismiss: { auth.error = nil })
                } else {
                    LegacyDialog(title: "Вход не выполнен", message: AuthController.message(code),
                                 buttons: [("Закрыть", { auth.error = nil }),
                                           ("Повторить", { auth.error = nil; auth.begin(selectedGoogle ? "google" : "telegram") })],
                                 dismiss: { auth.error = nil })
                }
            }
        }
    }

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
                Image(google ? "google_logo" : "telegram_logo").resizable().scaledToFit().frame(height: 20).hidden()
            }
            .foregroundStyle(google ? Color(hex: 0x1F1F1F) : Color(hex: 0xF2F2F2))
            .padding(.horizontal, 20).padding(.vertical, 17)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(RoundedRectangle(cornerRadius: 14).fill(google ? Color(hex: 0xF2F2F2) : Color(hex: 0x292A2D)))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(google ? .clear : Color(hex: 0x505258), lineWidth: 1))
        }
        .buttonStyle(RippleStyle(radius: 14, color: google ? Color(hex: 0x808080).opacity(0.13) : Color.white.opacity(0.2)))
        .disabled(auth.busy)
        .opacity(auth.busy ? 0.65 : 1)
    }
}

/// android:Theme.Material (dark) default Button: grey, 2dp corners, 4/6dp insets.
struct LegacyButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Theme.sans(14, medium: true)).foregroundStyle(.white)
            .padding(.horizontal, 16).frame(maxWidth: .infinity, minHeight: 36)
            .background(RoundedRectangle(cornerRadius: 2).fill(Color(hex: 0x5A595B)))
            .overlay(RoundedRectangle(cornerRadius: 2).fill(configuration.isPressed ? Color.white.opacity(0.2) : .clear))
            .padding(.vertical, 6).padding(.horizontal, 4)
            .frame(minHeight: 48)
    }
}

/// android.app.AlertDialog in Theme.Material (dark).
struct LegacyDialog: View {
    let title: String
    let message: String
    let buttons: [(String, () -> Void)]
    var dismiss: (() -> Void)? = nil

    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea().onTapGesture { dismiss?() }
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(Theme.sans(20, medium: true)).foregroundStyle(.white)
                    .padding(.horizontal, 24).padding(.top, 24)
                Text(message).font(Theme.sans(16)).foregroundStyle(Color.white.opacity(0.7)).lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 24).padding(.top, 20)
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    ForEach(Array(buttons.enumerated()), id: \.offset) { _, button in
                        Button(action: button.1) {
                            Text(button.0.uppercased()).font(Theme.sans(14, medium: true)).foregroundStyle(Color(hex: 0xBFC1C5))
                                .padding(.horizontal, 8).frame(minWidth: 64, minHeight: 36).contentShape(Rectangle())
                        }
                        .buttonStyle(RippleStyle(radius: 2, color: Color.white.opacity(0.2)))
                    }
                }
                .padding(.horizontal, 12).padding(.top, 16).padding(.bottom, 8)
            }
            .background(RoundedRectangle(cornerRadius: 2).fill(Color(hex: 0x424242)))
            .padding(.horizontal, 24)
        }
        .accessibilityAddTraits(.isModal)
    }
}
