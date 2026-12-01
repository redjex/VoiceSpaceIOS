import SwiftUI
import UIKit

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
                  blue: Double(hex & 255) / 255, opacity: Double((hex >> 24) & 255 == 0 ? 255 : (hex >> 24) & 255) / 255)
    }
}

/// Port of Android AppTheme: palette, accent, text size and motion. Dark unless the user picks otherwise.
final class AppTheme: ObservableObject {
    static let shared = AppTheme()
    static let accents: [UInt32] = [0xFF3AA8FD, 0xFF7C6CFF, 0xFF22A862, 0xFFF08A00, 0xFFFF5C8A, 0xFF0FA3B5]
    static let textScales: [CGFloat] = [0.88, 1, 1.15, 1.3]
    private static let dark: [[UInt32]] = [[0xFF1D1D1D, 0xFF2C2C2E], [0xFF000000, 0xFF1C1C1E], [0xFF10141F, 0xFF1D2433]]
    private static let lightTones: [[UInt32]] = [[0xFFF2F2F7, 0xFFFFFFFF], [0xFFF6F1EA, 0xFFFFFDF9], [0xFFE9F0F7, 0xFFFFFFFF]]
    private let store = UserDefaults.standard

    @Published private(set) var light: Bool
    @Published private(set) var animations: Bool
    @Published private(set) var accent: Int
    @Published private(set) var tone: Int
    @Published private(set) var text: Int
    @Published private(set) var language: String

    private init() {
        light = store.bool(forKey: "interface.light")
        animations = store.object(forKey: "interface.animations") as? Bool ?? true
        accent = Self.clamp(store.integer(forKey: "interface.accent"), Self.accents.count)
        tone = Self.clamp(store.integer(forKey: "interface.tone"), Self.dark.count)
        text = Self.clamp(store.object(forKey: "interface.text") as? Int ?? 1, Self.textScales.count)
        language = L.language
    }

    private static func clamp(_ value: Int, _ size: Int) -> Int { value < 0 || value >= size ? 0 : value }

    func setLight(_ value: Bool) { light = value; store.set(value, forKey: "interface.light") }
    func setAccent(_ value: Int) { accent = Self.clamp(value, Self.accents.count); store.set(accent, forKey: "interface.accent") }
    func setTone(_ value: Int) { tone = Self.clamp(value, Self.dark.count); store.set(tone, forKey: "interface.tone") }
    func setText(_ value: Int) { text = Self.clamp(value, Self.textScales.count); store.set(text, forKey: "interface.text") }
    func setAnimations(_ value: Bool) { animations = value; store.set(value, forKey: "interface.animations") }
    func toggleLanguage() {
        language = language == "en" ? "ru" : "en"
        store.set(language, forKey: "interface.language")
    }

    var motion: Bool { animations && !UIAccessibility.isReduceMotionEnabled }
    var scale: CGFloat { Self.textScales[text] }
    static func background(light: Bool, index: Int) -> UInt32 { (light ? lightTones : dark)[index][0] }
    static var tones: Int { dark.count }

    static func mix(_ from: UInt32, _ to: UInt32, _ amount: Double) -> UInt32 {
        var result: UInt32 = 0xFF000000
        for shift in stride(from: 0, through: 16, by: 8) {
            let a = Double(from >> UInt32(shift) & 255), b = Double(to >> UInt32(shift) & 255)
            result |= UInt32((a + (b - a) * amount).rounded()) << UInt32(shift)
        }
        return result
    }

    var accentHex: UInt32 { Self.accents[accent] }
    var bgHex: UInt32 { (light ? Self.lightTones : Self.dark)[tone][0] }
    var surfaceHex: UInt32 { (light ? Self.lightTones : Self.dark)[tone][1] }
    var inkHex: UInt32 { light ? 0xFF1C1C1E : 0xFFFFFFFF }
    var dockHex: UInt32 {
        if tone == 0 { return light ? 0xFFFFFFFF : 0xFF252527 }
        return light ? surfaceHex : Self.mix(bgHex, surfaceHex, 0.5)
    }

    var ACCENT: Color { Color(hex: accentHex) }
    var BG: Color { Color(hex: bgHex) }
    var SURFACE: Color { Color(hex: surfaceHex) }
    var INK: Color { Color(hex: inkHex) }
    var MUTED: Color { Color(hex: light ? 0xFF6E6E73 : 0xFF99989E) }
    var ON: Color { .white }
    var RIPPLE: Color { light ? Color.black.opacity(0x1F / 255) : Color.white.opacity(0x28 / 255) }
    var LINE: Color { Color(hex: tone == 0 ? (light ? 0xFFE3E3E8 : 0xFF414146) : Self.mix(surfaceHex, inkHex, light ? 0.11 : 0.12)) }
    var PRESSED: Color { Color(hex: tone == 0 ? (light ? 0xFFE5E5EA : 0xFF414146) : Self.mix(surfaceHex, inkHex, 0.11)) }
    var OFF: Color { Color(hex: tone == 0 ? (light ? 0xFFE5E5EA : 0xFF3A3A3C) : Self.mix(surfaceHex, inkHex, light ? 0.10 : 0.08)) }
    var DOCK: Color { Color(hex: dockHex) }
    var STROKE: Color { Color(hex: tone == 0 ? (light ? 0xFFDCDCE1 : 0xFF414143) : Self.mix(dockHex, inkHex, light ? 0.14 : 0.12)) }
    var SELECTED: Color { Color(hex: tone == 0 ? (light ? 0xFFE9E9EE : 0xFF2C2C2E) : (light ? Self.mix(surfaceHex, inkHex, 0.09) : surfaceHex)) }
    /// MaterialAlertDialog surface: Material 3 baseline surfaceContainerHigh (not overridden in the Android theme).
    var DIALOG: Color { Color(hex: light ? 0xFFECE6F0 : 0xFF2B2930) }
    var DIALOG_BUTTON: Color { Color(hex: light ? 0xFF1E8FE6 : 0xFF3AA8FD) }

    /// Workspace text (Matter): sp sizes follow the in-app text size.
    func uiFont(_ size: CGFloat, bold: Bool) -> UIFont {
        UIFont(name: bold ? "Matter-SemiBold" : "Matter-Regular", size: size * scale) ?? .systemFont(ofSize: size * scale)
    }
    /// Android TextView line height for Matter (includeFontPadding=false): FontMetricsInt rounds
    /// ascent (0.95em, Math.round on the negative value) and descent (0.24em) to whole pixels.
    func line(_ size: CGFloat) -> CGFloat {
        let px = size * scale * UIScreen.main.scale
        return (-(-0.95 * px + 0.5).rounded(.down) + (0.24 * px + 0.5).rounded(.down)) / UIScreen.main.scale
    }
    func font(_ size: CGFloat, bold: Bool) -> Font {
        .custom(bold ? "Matter-SemiBold" : "Matter-Regular", fixedSize: size * scale)
    }
}

enum Fonts {
    /// FigmaEntryTypography: Matter by weight; line height as a multiple of the size.
    static func entry(_ size: CGFloat, weight: Int) -> Font {
        .custom(weight >= 600 ? "Matter-SemiBold" : weight >= 500 ? "Matter-Medium" : "Matter-Regular", fixedSize: size)
    }
    static func entryUIFont(_ size: CGFloat, weight: Int) -> UIFont {
        UIFont(name: weight >= 600 ? "Matter-SemiBold" : weight >= 500 ? "Matter-Medium" : "Matter-Regular", size: size) ?? .systemFont(ofSize: size)
    }
    /// Android's gesture navigation bar is 24dp; the home indicator area is 34pt but stays clear above 24.
    static func androidInset(_ safeBottom: CGFloat) -> CGFloat { min(safeBottom, 24) }
    /// Android single-line height with includeFontPadding=false: descent - ascent.
    static func entryLine(_ size: CGFloat, weight: Int) -> CGFloat {
        guard let font = UIFont(name: weight >= 600 ? "Matter-SemiBold" : weight >= 500 ? "Matter-Medium" : "Matter-Regular", size: size) else { return size }
        return font.ascender - font.descender
    }
    /// Android "sans-serif" (Roboto), used by Material dialogs.
    static func sansUI(_ size: CGFloat, medium: Bool = false) -> UIFont {
        UIFont(name: medium ? "Roboto-Medium" : "Roboto-Regular", size: size) ?? .systemFont(ofSize: size)
    }
    static func sans(_ size: CGFloat, medium: Bool = false) -> Font {
        .custom(medium ? "Roboto-Medium" : "Roboto-Regular", fixedSize: size)
    }
}

/// Vector or bitmap drawable from the asset catalog.
struct Icon: View {
    let name: String
    var tint: Color? = nil
    var body: some View {
        if let tint { Image(name).renderingMode(.template).resizable().scaledToFit().foregroundStyle(tint) }
        else { Image(name).renderingMode(.original).resizable().scaledToFit() }
    }
}

/// Android row press state: a flat PRESSED fill on the row, not the card.
struct RowPressStyle: ButtonStyle {
    @ObservedObject var theme = AppTheme.shared
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? theme.PRESSED : .clear)
            .animation(theme.motion ? .easeOut(duration: configuration.isPressed ? 0.1 : 0.16) : nil, value: configuration.isPressed)
    }
}

/// RecordingsView.button(): MaterialButton, 32dp corners, press scale .96.
struct VSButtonStyle: ButtonStyle {
    var primary = true
    var size: CGFloat = 15
    var minHeight: CGFloat = 48
    var fill: Color? = nil
    var foreground: Color? = nil
    var horizontal: CGFloat = 18
    /// LayoutParams(MATCH_PARENT, WRAP_CONTENT)
    var wide = false
    /// MaterialButton with an explicit setTextColor: disabled state keeps the colour (alpha is applied by the caller).
    var keepsColorWhenDisabled = false
    @ObservedObject var theme = AppTheme.shared
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(theme.font(size, bold: true))
            .foregroundStyle(enabled || keepsColorWhenDisabled ? (foreground ?? (primary ? theme.ON : theme.INK)) : theme.MUTED)
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .padding(.horizontal, horizontal).padding(.vertical, 14)
            .frame(maxWidth: wide ? .infinity : nil, minHeight: minHeight)
            .background(RoundedRectangle(cornerRadius: 32).fill(fill ?? (primary ? theme.ACCENT : theme.SURFACE)))
            .overlay(RoundedRectangle(cornerRadius: 32).fill(configuration.isPressed ? (primary ? Color.white.opacity(0.16) : theme.RIPPLE) : .clear))
            .scaleEffect(configuration.isPressed && enabled && theme.motion ? 0.96 : 1)
            .animation(.easeOut(duration: configuration.isPressed ? 0.09 : 0.16), value: configuration.isPressed)
            .contentShape(RoundedRectangle(cornerRadius: 32))
    }
}

/// Recording-local account picture: HTTPS photo or initials on #393940.
struct AvatarView: View {
    let name: String
    let url: String?
    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color(hex: 0xFF393940)
                Text(Self.initials(name)).font(.custom("Roboto-Medium", fixedSize: min(proxy.size.width, proxy.size.height) * 0.36))
                    .foregroundStyle(Color(hex: 0xFFF2F2F7))
                if let url, let address = URL(string: url), address.scheme == "https" {
                    AsyncImage(url: address) { phase in
                        if let image = phase.image { image.resizable().scaledToFill() }
                    }
                }
            }
            .clipShape(Circle())
        }
        .accessibilityHidden(true)
    }

    static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: \.isWhitespace)
        guard let first = words.first?.first else { return "VS" }
        let last = words.count > 1 ? String(words.last!.first!) : ""
        return (String(first) + last).uppercased()
    }
}

extension Format {
    static func clock(_ ms: Int64) -> String {
        String(format: "%02d:%02d", max(0, ms) / 60000, max(0, ms) / 1000 % 60)
    }
}

enum Format {
    static func duration(_ ms: Int64) -> String {
        let seconds = max(0, ms) / 1000
        return seconds >= 3600 ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
                               : String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}
