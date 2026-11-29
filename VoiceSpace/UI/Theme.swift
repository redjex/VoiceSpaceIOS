import SwiftUI

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
                  blue: Double(hex & 255) / 255, opacity: 1)
    }
}

enum Theme {
    static let charcoal = Color(hex: 0x1D1D1D)
    static let bg = Color.white
    static let border = Color(hex: 0xE6E7E9)
    static let ink = Color(hex: 0x151619)
    static let muted = Color(hex: 0x656970)
    static let surface = Color(hex: 0xF4F4F2)
    static let selected = Color(hex: 0xF2F3F5)
    static let recording = Color(hex: 0xAD342D)
    static let error = Color(hex: 0xB3261E)
    static let light = Color(hex: 0xF3F3F3)
    static let focus = Color(hex: 0x8FC9F8)

    static func matter(_ size: CGFloat, medium: Bool = true, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom(medium ? "Matter-Medium" : "Matter-Regular", size: size, relativeTo: style)
    }
}

struct Divider1: View {
    var body: some View { Rectangle().fill(Theme.border).frame(height: 1).accessibilityHidden(true) }
}

struct PrimaryButtonStyle: ButtonStyle {
    var primary = true
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15))
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 12)
            .foregroundStyle(enabled ? (primary ? Theme.bg : Theme.ink) : Color(hex: 0x737373))
            .background(RoundedRectangle(cornerRadius: 12).fill(primary ? (enabled ? Theme.ink : Theme.border) : Theme.bg))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(primary ? .clear : Theme.border, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(Rectangle())
    }
}

enum Format {
    static func time(_ ms: Int64) -> String {
        let seconds = max(0, ms) / 1000
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ru")
        formatter.dateFormat = "d MMM yyyy · HH:mm"
        return formatter
    }()
    static func date(_ timestamp: Int64) -> String {
        timestamp > 0 ? dateFormatter.string(from: Date(timeIntervalSince1970: Double(timestamp) / 1000)) : "Дата не указана"
    }
}
