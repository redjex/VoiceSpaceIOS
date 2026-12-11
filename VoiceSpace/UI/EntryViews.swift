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
    var stroke: Color? = nil
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Fonts.entry(size, weight: 600)).foregroundStyle(foreground)
            .frame(maxWidth: .infinity, minHeight: height)
            .background(Capsule().fill(fill))
            .overlay {
                if let stroke { Capsule().strokeBorder(stroke, lineWidth: 1) }
            }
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
                    WeightedVStack(minHeight: root.size.height + root.safeAreaInsets.bottom - Fonts.androidInset(root.safeAreaInsets.bottom) - 44) {
                        Color.clear.frame(height: max(16, (fullHeight * 148 / 874).rounded() - root.safeAreaInsets.top - 24))
                        EntryBrand()
                        EntryText(text: L.s("entry_onboarding_title"), size: 42, weight: 600)
                            .padding(.horizontal, 10).padding(.top, 20).padding(.bottom, 21)
                            .accessibilityAddTraits(.isHeader)
                        questions.padding(.horizontal, 10)
                        Color.clear.layoutWeight(2, minimum: 36)
                        EntryDots(current: page, navigate: navigate).frame(maxWidth: .infinity).padding(.bottom, 8)
                        Button(L.s("entry_next")) { navigate(page + 1) }.buttonStyle(EntryButtonStyle())
                    }
                    .padding(.horizontal, 28).padding(.top, 24).padding(.bottom, 20 + Fonts.androidInset(root.safeAreaInsets.bottom))
                }
                .ignoresSafeArea(.container, edges: .bottom)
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
                    .frame(height: Fonts.entryLine(20, weight: 400) + 10).contentShape(Rectangle())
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

/// MainActivity.showLogin: Registration with Google / Telegram, inline status, and the start button.
struct LoginView: View {
    @ObservedObject var auth: AuthController
    var returnToWorkspace: Bool
    var signedOutFlow: Bool
    var initialWaiting: Bool = false
    var editQuestion: (Int) -> Void
    var onContinueLocal: () -> Void
    @State private var selectedGoogle = false
    @State private var providerSelected = false
    @State private var pendingWaiting: Bool

    init(auth: AuthController, returnToWorkspace: Bool, signedOutFlow: Bool,
         initialWaiting: Bool = false, editQuestion: @escaping (Int) -> Void,
         onContinueLocal: @escaping () -> Void) {
        self.auth = auth
        self.returnToWorkspace = returnToWorkspace
        self.signedOutFlow = signedOutFlow
        self.initialWaiting = initialWaiting
        self.editQuestion = editQuestion
        self.onContinueLocal = onContinueLocal
        self._pendingWaiting = State(initialValue: initialWaiting)
    }

    var body: some View {
        GeometryReader { root in
            let fullHeight = root.size.height + root.safeAreaInsets.top + root.safeAreaInsets.bottom
            ZStack {
                ConceptBackground()
                ScrollView(showsIndicators: false) {
                    WeightedVStack(minHeight: root.size.height + root.safeAreaInsets.bottom - Fonts.androidInset(root.safeAreaInsets.bottom) - 48, alignment: .center) {
                        Color.clear.frame(height: max(16, (fullHeight * 290 / 874).rounded() - root.safeAreaInsets.top - 24))
                        EntryBrand(color: Color(hex: 0xFFF3F3F3))
                        EntryText(text: L.s("entry_registration"), size: 38, weight: 600, alignment: .center).frame(maxWidth: .infinity)
                            .padding(.top, 20).accessibilityAddTraits(.isHeader)
                        VStack(spacing: 0) {
                            VStack(spacing: 7) { provider(google: true); provider(google: false) }
                            statusBox
                        }
                        .frame(width: min(343, max(0, root.size.width - 56))).padding(.top, 24)
                        Color.clear.layoutWeight(1.5, minimum: 28)
                        if !signedOutFlow {
                            EntryDots(current: 2) { if $0 != 2 && !auth.busy { editQuestion($0) } }
                        }
                        Button(L.s("entry_start")) {
                            pendingWaiting = false
                            auth.error = nil
                            if providerSelected {
                                auth.begin(selectedGoogle ? "google" : "telegram")
                            } else {
                                onContinueLocal()
                            }
                        }
                        .buttonStyle(EntryButtonStyle()).disabled(auth.busy).padding(.top, signedOutFlow ? 0 : 8)
                    }
                    .padding(.horizontal, 28).padding(.top, 24).padding(.bottom, 24 + Fonts.androidInset(root.safeAreaInsets.bottom))
                }
                .ignoresSafeArea(.container, edges: .bottom)
            }
        }
        .modifier(BackSwipe {
            guard !auth.busy, !signedOutFlow else { return }
            if returnToWorkspace { onContinueLocal() } else { editQuestion(1) }
        })
        .preferredColorScheme(.dark)
        .onChange(of: auth.signedOut) { _, out in
            if out { pendingWaiting = false }
        }
        .onChange(of: auth.error) { _, code in
            if code != nil { pendingWaiting = false }
        }
        .onChange(of: initialWaiting) { _, waiting in
            if waiting { pendingWaiting = true }
        }
    }

    @ViewBuilder private var statusBox: some View {
        if let code = auth.error {
            VStack(spacing: 0) {
                Text(code == "provider_not_configured" ? L.s("auth_unavailable_title") : L.s("entry_sign_in_failed"))
                    .font(Fonts.entry(16, weight: 600))
                    .foregroundStyle(Color(hex: 0xFFFF6B6B))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                Text(code == "provider_not_configured"
                     ? L.s(selectedGoogle ? "google_unavailable" : "telegram_unavailable")
                     : AuthController.message(code))
                    .font(Fonts.entry(14, weight: 400))
                    .foregroundStyle(Color(hex: 0xFFB5B5BC))
                    .multilineTextAlignment(.center)
                    .lineSpacing(3.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
                if code != "provider_not_configured" {
                    Button(L.s("entry_retry")) {
                        pendingWaiting = false
                        auth.error = nil
                        auth.retry(selectedGoogle ? "google" : "telegram")
                    }
                    .buttonStyle(EntryButtonStyle(fill: Color(hex: 0xFF3AA8FD), foreground: .white, height: 52, size: 16))
                    .padding(.top, 14)
                }
            }
            .padding(.top, 18)
        } else if auth.waiting || pendingWaiting {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    ProgressView().tint(Color(hex: 0xFF3AA8FD)).scaleEffect(0.8).frame(width: 16, height: 16)
                    Text(L.s("entry_auth_confirmation"))
                        .font(Fonts.entry(16, weight: 600))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                Text(L.s("entry_auth_browser_message"))
                    .font(Fonts.entry(14, weight: 400))
                    .foregroundStyle(Color(hex: 0xFFB5B5BC))
                    .multilineTextAlignment(.center)
                    .lineSpacing(3.5)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
                Button(L.s("entry_cancel")) {
                    pendingWaiting = false
                    auth.cancel()
                }
                .buttonStyle(EntryButtonStyle(fill: Color(hex: 0xFF292A2B), foreground: Color(hex: 0xFFF2F2F2),
                                              height: 52, size: 16, stroke: Color(hex: 0xFF424347)))
                .padding(.top, 14)
            }
            .padding(.top, 18)
        }
    }

    private func provider(google: Bool) -> some View {
        Button {
            pendingWaiting = false
            auth.error = nil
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

/// FigmaEntryTypography with a line height below the font's natural one: line pitch is
/// size * lineHeight and only the first line keeps the full ascent (includeFontPadding=false).
struct EntryText: View {
    let text: String
    let size: CGFloat
    let weight: Int
    var lineHeight: CGFloat = 1.07
    var alignment: NSTextAlignment = .natural

    var body: some View {
        GreedyText(text: text, font: Fonts.entryUIFont(size, weight: weight), color: .white, pitch: size * lineHeight, alignment: alignment)
            .padding(.top, max(0, Fonts.entryLine(size, weight: weight) - size * lineHeight))
    }
}

/// Android TextView wrapping: greedy line breaks, without iOS's balancing of short last lines.
struct GreedyText: UIViewRepresentable {
    let text: String
    let font: UIFont
    var color: UIColor
    var pitch: CGFloat? = nil
    var alignment: NSTextAlignment = .natural
    var kern: CGFloat = 0
    var lines = 0

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.lineBreakMode = .byWordWrapping
        label.lineBreakStrategy = []
        label.clipsToBounds = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }
    func updateUIView(_ label: UILabel, context: Context) {
        let style = NSMutableParagraphStyle()
        if let pitch { style.minimumLineHeight = pitch; style.maximumLineHeight = pitch }
        style.alignment = alignment; style.lineBreakMode = .byWordWrapping; style.lineBreakStrategy = []
        label.numberOfLines = lines; label.lineBreakMode = lines > 0 ? .byTruncatingTail : .byWordWrapping
        label.attributedText = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style, .kern: kern])
        label.accessibilityLabel = text
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        let width = proposal.width ?? .greatestFiniteMagnitude
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: min(width, ceil(size.width)), height: size.height)
    }
}

/// Workspace TextView: Matter, greedy wrapping and Android's whole-pixel line height.
struct WText: View {
    @ObservedObject private var theme = AppTheme.shared
    let text: String
    let size: CGFloat
    let bold: Bool
    let color: Color
    var lines = 0
    init(_ text: String, size: CGFloat, bold: Bool, color: Color, lines: Int = 0) {
        self.text = text; self.size = size; self.bold = bold; self.color = color; self.lines = lines
    }
    var body: some View {
        GreedyText(text: text, font: theme.uiFont(size, bold: bold), color: UIColor(color), pitch: theme.line(size), lines: lines)
    }
}

/// GreedyText that can be selected like a TextView with setTextIsSelectable(true).
struct SelectableGreedyText: UIViewRepresentable {
    let text: String
    let font: UIFont
    var color: UIColor
    var pitch: CGFloat? = nil

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false; view.isSelectable = true; view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero; view.textContainer.lineFragmentPadding = 0
        view.textContainer.lineBreakMode = .byWordWrapping
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byWordWrapping; style.lineBreakStrategy = []
        if let pitch { style.minimumLineHeight = pitch; style.maximumLineHeight = pitch }
        view.attributedText = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        view.tintColor = color
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let width = proposal.width ?? .greatestFiniteMagnitude
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: proposal.width ?? size.width, height: size.height)
    }
}
