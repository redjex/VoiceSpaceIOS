import SwiftUI

/// Three short, skippable pages. Benefits planned but not shipped are explicitly labelled.
struct OnboardingView: View {
    var finish: () -> Void
    @SceneStorage("onboarding.page") private var page = 0
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var offset: CGFloat = 0
    @State private var opacity: Double = 1

    private static let art = ["onboarding_lock_dark", "onboarding_gift_dark", "onboarding_computer_dark"]
    private static let titles = ["Приватность", "Бесплатно", "На всех устройствах"]
    private static let copy = [
        "Обработка голоса на устройстве — в разработке. Подключение к серверу нужно для входа в аккаунт.",
        "Создайте аккаунт без оплаты. Банковская карта не нужна.",
        "Сейчас VoiceSpace работает на Android и iOS. Версии для компьютера и браузера — в планах.",
    ]

    var body: some View {
        let large = typeSize >= .accessibility1
        ZStack {
            Theme.charcoal.ignoresSafeArea()
            AuroraBackground().opacity(0.16)
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    if large {
                        Image("VoiceMark").resizable().scaledToFit().frame(height: 32).frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityLabel("VoiceSpace")
                    } else {
                        Image("VoiceMark").resizable().frame(width: 40, height: 40).padding(.trailing, 10).accessibilityHidden(true)
                        Text("VoiceSpace").font(Theme.matter(18)).foregroundStyle(Theme.light)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Button("Пропустить", action: finish).buttonStyle(QuietButtonStyle(horizontalPadding: 16))
                }
                GeometryReader { viewport in
                    ScrollView(showsIndicators: false) {
                        WeightedVStack(minHeight: viewport.size.height - 32) {
                            Image(Self.art[page]).resizable().scaledToFit().saturation(0)
                                .frame(width: large ? 144 : 264, height: large ? 144 : 264)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .contentShape(Rectangle())
                                .gesture(swipe)
                                .accessibilityHidden(true)
                                .layoutWeight(1, minimum: large ? 160 : 280)
                            Color.clear.frame(height: 24)
                            Text(Self.titles[page]).font(Theme.matter(28)).tracking(-0.98)
                                .foregroundStyle(Theme.light).accessibilityAddTraits(.isHeader)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Color.clear.frame(height: 16)
                            Text(Self.copy[page]).font(Theme.matter(15, medium: false)).lineSpacing(5)
                                .foregroundStyle(Color(hex: 0xB9BDC5))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
                        }
                        .padding(.top, 20).padding(.bottom, 12)
                        .offset(x: offset)
                        .opacity(opacity)
                    }
                }
                HStack(spacing: 0) {
                    Button("Назад") { show(page - 1) }.buttonStyle(QuietButtonStyle())
                        .frame(maxWidth: .infinity, alignment: .leading).opacity(page == 0 ? 0 : 1).disabled(page == 0)
                    HStack(spacing: 6) {
                        ForEach(0..<3, id: \.self) { index in
                            RoundedRectangle(cornerRadius: 1).fill(index == page ? Color(hex: 0xE0E4E8) : Color(hex: 0x45484C))
                                .frame(width: 14, height: 2)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .accessibilityElement().accessibilityLabel("Страница \(page + 1) из 3")
                    Button(page == 2 ? "Начать" : "Далее") { page < 2 ? show(page + 1) : finish() }
                        .buttonStyle(QuietButtonStyle(color: Color(hex: 0xF2F2F2)))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .accessibilityHint("Страница \(page + 1) из 3")
                }
                .padding(.top, 8)
            }
            .padding(.horizontal, 28).padding(.top, 12).padding(.bottom, 20)
        }
        .preferredColorScheme(.dark)
    }

    // Swipe is supplementary: every action is also a labelled native button.
    private var swipe: some Gesture {
        DragGesture(minimumDistance: 20).onEnded { value in
            let dx = value.translation.width
            if abs(dx) > 56 && abs(dx) > abs(value.translation.height) { show(max(0, min(2, page + (dx < 0 ? 1 : -1)))) }
        }
    }

    private func show(_ index: Int) {
        guard index != page, (0...2).contains(index) else { return }
        page = index
        guard !reduceMotion else { return }
        offset = 14; opacity = 0.2
        withAnimation(.easeOut(duration: 0.24)) { offset = 0; opacity = 1 }
    }
}

struct QuietButtonStyle: ButtonStyle {
    var color = Color(hex: 0xCBCED4)
    var horizontalPadding: CGFloat = 0
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Theme.matter(14)).foregroundStyle(color)
            .padding(.horizontal, horizontalPadding).padding(.vertical, 14)
            .frame(minHeight: 52).contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 4).fill(configuration.isPressed ? Color(hex: 0x80BFF0).opacity(0.2) : .clear))
    }
}
