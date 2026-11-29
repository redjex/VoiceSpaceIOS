import SwiftUI

/// Figma artwork occupies (0, 188, 402, 686) in the 402 x 874 frame, with a 16 s wave.
struct ConceptBackground: View {
    @Environment(\.scenePhase) private var scenePhase
    private static let start = Date()

    var body: some View {
        GeometryReader { proxy in
            let top = (proxy.size.height * 188 / 874).rounded()
            TimelineView(.animation(paused: !AppTheme.shared.motion || scenePhase != .active)) { context in
                let phase = context.date.timeIntervalSince(Self.start).truncatingRemainder(dividingBy: 16) / 16
                ZStack(alignment: .topLeading) {
                    Color(hex: 0xFF1D1D1D)
                    Image("figma_device_background").resizable()
                        .frame(width: proxy.size.width, height: proxy.size.height - top)
                        .offset(y: top)
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .distortionEffect(ShaderLibrary.conceptWave(.float2(proxy.size), .float(top), .float(AppTheme.shared.motion ? phase : 0)),
                                  maxSampleOffset: CGSize(width: 0, height: proxy.size.height * 0.1))
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

/// EntryNavigation.dots: three 8dp dots in a #292A2B pill; every dot is a step target.
struct EntryDots: View {
    let current: Int
    let navigate: (Int) -> Void
    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<3, id: \.self) { i in
                Button { navigate(i) } label: {
                    Circle().fill(i == current ? Color.white : Color(hex: 0xFF969797)).frame(width: 8, height: 8)
                        .padding(.leading, 3.5 + (i == 0 ? 12.5 : 0)).padding(.trailing, 3.5 + (i == 2 ? 12.5 : 0))
                        .padding(.vertical, 8.5).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L.s("entry_step", i + 1, 3))
                .accessibilityAddTraits(i == current ? .isSelected : [])
            }
        }
        .background(Capsule().fill(Color(hex: 0xFF292A2B)))
    }
}

struct EntryBrand: View {
    var color: Color = .white
    var body: some View {
        HStack(spacing: 0) {
            Image("figma_voice_mark").resizable().frame(width: 19, height: 20.25).accessibilityHidden(true)
            Text("VoiceSpace").font(Fonts.entry(15, weight: 400)).foregroundStyle(color).padding(.leading, 7)
                .accessibilityAddTraits(.isHeader)
        }
        .frame(maxWidth: .infinity)
    }
}

struct EntryButtonStyle: ButtonStyle {
    var fill = Color(hex: 0xFF292A2B)
    var foreground = Color.white
    var height: CGFloat = 70
    var size: CGFloat = 21
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Fonts.entry(size, weight: 600)).foregroundStyle(foreground)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(Capsule().fill(fill))
            .overlay(Capsule().fill(configuration.isPressed ? Color.white.opacity(0.2) : .clear))
            .opacity(enabled ? 1 : 0.65)
            .contentShape(Capsule())
    }
}

/// Right swipe goes back (EntryNavigation.SwipeRoot): 72dp, mostly horizontal.
struct BackSwipe: ViewModifier {
    let back: () -> Void
    func body(content: Content) -> some View {
        content.simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { value in
            let dx = value.translation.width, dy = abs(value.translation.height)
            if dx >= 72 && dx > 2 * dy { back() }
        })
    }
}

/// android.app.AlertDialog in Theme.Material (dark), accent #3AA8FD.
struct LegacyDialog: View {
    let title: String
    let message: String
    let buttons: [(String, () -> Void)]
    var dismiss: (() -> Void)? = nil

    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea().onTapGesture { dismiss?() }
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(Fonts.sans(20, medium: true)).foregroundStyle(.white)
                    .padding(.horizontal, 24).padding(.top, 24)
                Text(message).font(Fonts.sans(16)).foregroundStyle(Color.white.opacity(0.7)).lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 24).padding(.top, 20)
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    ForEach(Array(buttons.enumerated()), id: \.offset) { _, button in
                        Button(action: button.1) {
                            Text(button.0.uppercased()).font(Fonts.sans(14, medium: true)).foregroundStyle(Color(hex: 0xFF3AA8FD))
                                .padding(.horizontal, 8).frame(minWidth: 64, minHeight: 36).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12).padding(.top, 16).padding(.bottom, 8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 2).fill(Color(hex: 0xFF424242)))
            .padding(.horizontal, 24)
        }
        .accessibilityAddTraits(.isModal)
    }
}

/// Android Toast.
struct Toast: View {
    let text: String
    var body: some View {
        Text(text).font(Fonts.sans(14)).foregroundStyle(.white)
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(Capsule().fill(Color(hex: 0xFF3C3C3C)))
            .frame(maxHeight: .infinity, alignment: .bottom).padding(.bottom, 64)
            .transition(.opacity).allowsHitTesting(false)
    }
}

/// Two locally persisted questions followed by the real provider sign-in screen.
struct OnboardingView: View {
    @State var page: Int
    var complete: () -> Void
    @State private var choice: Int = -1
    @State private var other = ""
    @State private var toast: String?
    @State private var otherError = false
    @FocusState private var otherFocused: Bool
    private let store = UserDefaults.standard
    // Keep persisted answers compatible regardless of the display language.
    private static let answers = [["Студент", "Школьник", "Преподаватель", "Свой вариант"], ["Да", "Не знаю", "Нет", "Другой ответ"]]
    private static let labels = [["entry_student", "entry_school_student", "entry_teacher", "entry_custom_option"],
                                 ["entry_yes", "entry_unsure", "entry_no", "entry_other_answer"]]

    private var key: String { page == 0 ? "role" : "device_power" }

    var body: some View {
        GeometryReader { root in
            let fullHeight = root.size.height + root.safeAreaInsets.top + root.safeAreaInsets.bottom
            ZStack {
                ConceptBackground()
                ScrollView(showsIndicators: false) {
                    WeightedVStack(minHeight: root.size.height - 44) {
                        Color.clear.frame(height: max(16, (fullHeight * 148 / 874).rounded() - root.safeAreaInsets.top - 24))
                        EntryBrand()
                        Text(L.s("entry_onboarding_title")).font(Fonts.entry(42, weight: 600))
                            .lineSpacing(Fonts.entrySpacing(42, weight: 600, lineHeight: 1.07))
                            .foregroundStyle(.white).fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 10).padding(.top, 20).padding(.bottom, 21)
                            .accessibilityAddTraits(.isHeader)
                        questions.padding(.horizontal, 10)
                        Color.clear.layoutWeight(2, minimum: 36)
                        EntryDots(current: page, navigate: navigate).frame(maxWidth: .infinity).padding(.bottom, 8)
                        Button(L.s("entry_next")) { navigate(page + 1) }.buttonStyle(EntryButtonStyle())
                    }
                    .padding(.horizontal, 28).padding(.top, 24).padding(.bottom, 20)
                }
                .scrollDismissesKeyboard(.interactively)
                if let toast { Toast(text: toast) }
            }
        }
        .modifier(BackSwipe { if page > 0 { navigate(page - 1) } })
        .preferredColorScheme(.dark)
        .onAppear(perform: load)
    }

    private var questions: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L.s(page == 0 ? "entry_role_question" : "entry_device_question")).font(Fonts.entry(20, weight: 400))
                .foregroundStyle(.white).padding(.bottom, 8)
            ForEach(0..<4, id: \.self) { i in
                Button { select(i) } label: {
                    HStack(spacing: 16) {
                        RoundedRectangle(cornerRadius: 5).fill(Color(hex: i == choice ? 0xFF36A4F5 : 0xFF1D1D1D))
                            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color(hex: i == choice ? 0xFFB9E2FF : 0xFF343434), lineWidth: 3))
                            .frame(width: 29, height: 29)
                        Text(L.s(Self.labels[page][i])).font(Fonts.entry(20, weight: 400)).foregroundStyle(.white)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 5).frame(minHeight: 39).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(i == choice ? .isSelected : [])
            }
            if choice == 3 {
                VStack(alignment: .leading, spacing: 4) {
                    TextField("", text: $other, prompt: Text(L.s(page == 0 ? "entry_custom_option_hint" : "entry_other_answer_hint"))
                        .foregroundStyle(Color(hex: 0xFFBDBDBD)))
                        .font(Fonts.entry(18, weight: 400)).foregroundStyle(.white).tint(Color(hex: 0xFF3AA8FD))
                        .textInputAutocapitalization(.sentences).focused($otherFocused)
                        .padding(.horizontal, 16).padding(.vertical, 12).frame(minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: 16).fill(Color(hex: 0xFF303030)))
                        .onChange(of: other) { _, value in store.set(value, forKey: "onboarding.\(key)_other"); otherError = false }
                    if otherError { Text(L.s("entry_enter_answer")).font(Fonts.sans(13)).foregroundStyle(Color(hex: 0xFFFF6E6E)) }
                }
            }
        }
    }

    private func load() {
        store.set(page, forKey: "onboarding.page"); store.set(false, forKey: "onboarding.complete")
        choice = store.object(forKey: "onboarding.\(key)_choice") as? Int ?? -1
        other = store.string(forKey: "onboarding.\(key)_other") ?? ""
        otherError = false
    }

    private func select(_ index: Int) {
        choice = index
        store.set(index, forKey: "onboarding.\(key)_choice"); store.set(Self.answers[page][index], forKey: "onboarding.\(key)")
    }

    private func validAnswer() -> Bool {
        if choice < 0 {
            withAnimation { toast = L.s("entry_choose_answer") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { withAnimation { toast = nil } }
            return false
        }
        if choice == 3 && other.trimmingCharacters(in: .whitespaces).isEmpty { otherError = true; otherFocused = true; return false }
        return true
    }

    private func navigate(_ target: Int) {
        if page == target { return }
        if target > page && !validAnswer() { return }
        otherFocused = false
        if target < 2 || page == 0 {
            page = min(target, 1); load()
            if target == 2 && !validAnswer() { return }
        }
        if target == 2 { store.set(true, forKey: "onboarding.complete"); complete() }
    }
}

/// MainActivity.showLogin: Registration with Google / Telegram and the start button.
struct LoginView: View {
    @ObservedObject var auth: AuthController
    var editQuestion: (Int) -> Void
    @State private var selectedGoogle = false
    @State private var providerSelected = false
    @State private var choose = false

    var body: some View {
        GeometryReader { root in
            let fullHeight = root.size.height + root.safeAreaInsets.top + root.safeAreaInsets.bottom
            ZStack {
                ConceptBackground()
                ScrollView(showsIndicators: false) {
                    WeightedVStack(minHeight: root.size.height - 48, alignment: .center) {
                        Color.clear.frame(height: max(16, (fullHeight * 290 / 874).rounded() - root.safeAreaInsets.top - 24))
                        EntryBrand(color: Color(hex: 0xFFF3F3F3))
                        Text(L.s("entry_registration")).font(Fonts.entry(38, weight: 600))
                            .lineSpacing(Fonts.entrySpacing(38, weight: 600, lineHeight: 1.07))
                            .foregroundStyle(.white).multilineTextAlignment(.center).frame(maxWidth: .infinity)
                            .padding(.top, 20).accessibilityAddTraits(.isHeader)
                        VStack(spacing: 7) { provider(google: true); provider(google: false) }
                            .frame(width: min(343, max(0, root.size.width - 56))).padding(.top, 24)
                        Color.clear.layoutWeight(1.5, minimum: 28)
                        EntryDots(current: 2) { if $0 != 2 && !auth.busy { editQuestion($0) } }
                        Button(L.s("entry_start")) {
                            if providerSelected { auth.begin(selectedGoogle ? "google" : "telegram") } else { choose = true }
                        }
                        .buttonStyle(EntryButtonStyle()).disabled(auth.busy).padding(.top, 8)
                    }
                    .padding(.horizontal, 28).padding(.vertical, 24)
                }
            }
        }
        .modifier(BackSwipe { if !auth.busy { editQuestion(1) } })
        .preferredColorScheme(.dark)
        .overlay { dialogs }
    }

    @ViewBuilder private var dialogs: some View {
        if auth.waiting {
            LegacyDialog(title: L.s("entry_auth_confirmation"), message: L.s("entry_auth_browser_message"),
                         buttons: [(L.s("entry_cancel"), { auth.cancel() })])
        } else if choose {
            LegacyDialog(title: L.s("entry_choose_provider"), message: L.s("entry_choose_provider_message"),
                         buttons: [(L.s("ok"), { choose = false })], dismiss: { choose = false })
        } else if let code = auth.error {
            if code == "provider_not_configured" {
                LegacyDialog(title: L.s("auth_unavailable_title"), message: L.s(selectedGoogle ? "google_unavailable" : "telegram_unavailable"),
                             buttons: [(L.s("ok"), { auth.error = nil })], dismiss: { auth.error = nil })
            } else {
                LegacyDialog(title: L.s("entry_sign_in_failed"), message: AuthController.message(code),
                             buttons: [(L.s("entry_close"), { auth.error = nil }),
                                       (L.s("entry_retry"), { auth.error = nil; auth.retry(selectedGoogle ? "google" : "telegram") })],
                             dismiss: { auth.error = nil })
            }
        }
    }

    private func provider(google: Bool) -> some View {
        Button {
            selectedGoogle = google; providerSelected = true
            auth.begin(google ? "google" : "telegram")
        } label: {
            HStack(spacing: 10) {
                Image(google ? "figma_google" : "figma_telegram").resizable().frame(width: 22, height: google ? 22 : 18.23)
                    .accessibilityHidden(true)
                Text(L.s(google ? "entry_google" : "entry_telegram"))
            }
        }
        .buttonStyle(EntryButtonStyle(fill: google ? .white : Color(hex: 0xFF3AA8FD),
                                      foreground: google ? Color(hex: 0xFF1F1F1F) : Color(hex: 0xFFF2F2F2), height: 60, size: 20))
        .disabled(auth.busy)
    }
}
