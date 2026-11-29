import SwiftUI

/// Charcoal background with an aurora rising from the bottom edge over 2.8 s; one-minute seamless loop.
/// Pauses when the scene is inactive and stays static when Reduce Motion is on.
struct AuroraBackground: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var start = Date()

    var body: some View {
        GeometryReader { proxy in
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion || scenePhase != .active)) { context in
                let elapsed = context.date.timeIntervalSince(start)
                let phase = reduceMotion ? 0 : (elapsed.truncatingRemainder(dividingBy: 60) / 60) * 2 * .pi
                let reveal = reduceMotion ? 1 : Self.ease(min(1, elapsed / 2.8))
                Rectangle()
                    .fill(Theme.charcoal)
                    .colorEffect(ShaderLibrary.aurora(.float2(proxy.size), .float(phase), .float(reveal)))
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }

    /// cubic-bezier(.16, 1, .3, 1), as the Android PathInterpolator.
    static func ease(_ x: Double) -> Double {
        let (x1, y1, x2, y2) = (0.16, 1.0, 0.3, 1.0)
        var t = x
        for _ in 0..<8 {
            let cx = 3 * x1 * t * (1 - t) * (1 - t) + 3 * x2 * t * t * (1 - t) + t * t * t - x
            let dx = 3 * x1 * (1 - t) * (1 - 3 * t) + 3 * x2 * t * (2 - 3 * t) + 3 * t * t
            if abs(dx) < 1e-6 { break }
            t = min(1, max(0, t - cx / dx))
        }
        return 3 * y1 * t * (1 - t) * (1 - t) + 3 * y2 * t * t * (1 - t) + t * t * t
    }
}
