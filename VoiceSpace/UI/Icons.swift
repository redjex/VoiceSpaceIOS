import SwiftUI

/// Exact ports of the Android vector drawables (24x24 viewport).
enum AppIcon {
    case list, mic, stop, importAudio, back

    var strokeWidth: CGFloat { self == .back ? 1.8 : 1.7 }

    func path(in rect: CGRect) -> Path {
        let s = min(rect.width, rect.height) / 24
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
        var path = Path()
        func line(_ points: (CGFloat, CGFloat)...) {
            path.move(to: p(points[0].0, points[0].1))
            for point in points.dropFirst() { path.addLine(to: p(point.0, point.1)) }
        }
        switch self {
        case .list: // M8,6h12M8,12h12M8,18h12M4,6h0.1M4,12h0.1M4,18h0.1
            for y: CGFloat in [6, 12, 18] { line((8, y), (20, y)); line((4, y), (4.1, y)) }
        case .mic: // M9,5a3,3 0,0 1,6 0v7a3,3 0,0 1,-6 0z M5,11v1a7,7 0,0 0,14 0v-1 M12,19v3 M8,22h8
            path.move(to: p(9, 5))
            path.addArc(center: p(12, 5), radius: 3 * s, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
            path.addLine(to: p(15, 12))
            path.addArc(center: p(12, 12), radius: 3 * s, startAngle: .degrees(0), endAngle: .degrees(180), clockwise: false)
            path.closeSubpath()
            path.move(to: p(5, 11))
            path.addLine(to: p(5, 12))
            path.addArc(center: p(12, 12), radius: 7 * s, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: true)
            path.addLine(to: p(19, 11))
            line((12, 19), (12, 22))
            line((8, 22), (16, 22))
        case .importAudio: // M12,3v12M8,11l4,4 4,-4M4,15v5h16v-5
            line((12, 3), (12, 15)); line((8, 11), (12, 15), (16, 11)); line((4, 15), (4, 20), (20, 20), (20, 15))
        case .back: // M19,12H5M12,5L5,12L12,19
            line((19, 12), (5, 12)); line((12, 5), (5, 12), (12, 19))
        case .stop: // M7,6h10a1,1 0,0 1,1 1v10a1,1 0,0 1,-1 1H7a1,1 0,0 1,-1 -1V7a1,1 0,0 1,1 -1
            path.addRoundedRect(in: CGRect(origin: p(6, 6), size: CGSize(width: 12 * s, height: 12 * s)),
                                cornerSize: CGSize(width: s, height: s))
        }
        return path
    }
}

struct IconView: View {
    let icon: AppIcon
    var size: CGFloat = 24
    var color: Color

    var body: some View {
        Canvas { context, canvasSize in
            let path = icon.path(in: CGRect(origin: .zero, size: canvasSize))
            if icon == .stop { context.fill(path, with: .color(color)) }
            else {
                context.stroke(path, with: .color(color),
                               style: StrokeStyle(lineWidth: icon.strokeWidth * canvasSize.width / 24, lineCap: .round, lineJoin: .round))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
