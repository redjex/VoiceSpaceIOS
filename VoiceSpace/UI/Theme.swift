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
    static let accent = Color(hex: 0x202124)
    /// Material 3 baseline surfaceContainerHigh (not overridden by the Android theme).
    static let dialog = Color(hex: 0xECE6F0)
    static let disabled = Color(hex: 0x737373)

    /// Android "sans-serif" / "sans-serif-medium" (Roboto).
    static func sans(_ size: CGFloat, medium: Bool = false) -> Font {
        .custom(medium ? "Roboto-Medium" : "Roboto-Regular", size: size, relativeTo: .body)
    }

    static func matter(_ size: CGFloat, medium: Bool = true, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom(medium ? "Matter-Medium" : "Matter-Regular", size: size, relativeTo: style)
    }
}

/// Android TextView metrics: setLineSpacing(dp(3), 1.05f), includeFontPadding=false.
struct MText: View {
    let value: String
    var size: CGFloat
    var color = Theme.ink
    var medium = false
    init(_ value: String, _ size: CGFloat, _ color: Color = Theme.ink, medium: Bool = false) {
        self.value = value; self.size = size; self.color = color; self.medium = medium
    }
    var body: some View {
        Text(value).font(Theme.sans(size, medium: medium)).foregroundStyle(color)
            .lineSpacing(3 + size * 0.06)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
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
            .font(Theme.sans(13))
            .frame(maxWidth: .infinity, minHeight: 48)
            .padding(.horizontal, 12)
            .foregroundStyle(enabled ? (primary ? Theme.bg : Theme.ink) : Theme.disabled)
            .background(RoundedRectangle(cornerRadius: 12).fill(primary ? (enabled ? Theme.ink : Theme.ink.opacity(0.12)) : Theme.bg))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(primary ? .clear : Theme.border, lineWidth: 1))
            .overlay(RoundedRectangle(cornerRadius: 12).fill(configuration.isPressed ? (primary ? Color.white.opacity(0.2) : Color.black.opacity(0.08)) : .clear))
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
