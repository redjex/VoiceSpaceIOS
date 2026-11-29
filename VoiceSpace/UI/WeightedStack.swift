import SwiftUI

private struct LayoutWeight: LayoutValueKey { static let defaultValue: CGFloat = 0 }
private struct LayoutMinimum: LayoutValueKey { static let defaultValue: CGFloat = 0 }

extension View {
    /// LinearLayout weight: takes a share of the remaining height (at least `minimum`).
    func layoutWeight(_ weight: CGFloat, minimum: CGFloat = 0) -> some View {
        layoutValue(key: LayoutWeight.self, value: weight).layoutValue(key: LayoutMinimum.self, value: minimum)
    }
}

/// Vertical LinearLayout with weights; grows beyond `minHeight` when content needs it (inside a ScrollView).
struct WeightedVStack: Layout {
    var minHeight: CGFloat = 0
    var alignment: HorizontalAlignment = .leading

    private func fixedHeight(_ subviews: Subviews, width: CGFloat) -> (fixed: CGFloat, weights: CGFloat, minimums: CGFloat) {
        var fixed: CGFloat = 0, weights: CGFloat = 0, minimums: CGFloat = 0
        for view in subviews {
            let weight = view[LayoutWeight.self]
            if weight > 0 { weights += weight; minimums += view[LayoutMinimum.self] }
            else { fixed += view.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        }
        return (fixed, weights, minimums)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 0
        let n = fixedHeight(subviews, width: width)
        return CGSize(width: width, height: max(minHeight, n.fixed + n.minimums))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let n = fixedHeight(subviews, width: bounds.width)
        let remaining = max(0, bounds.height - n.fixed)
        var y = bounds.minY
        for view in subviews {
            let weight = view[LayoutWeight.self]
            let size = view.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            let height = weight > 0 ? max(view[LayoutMinimum.self], n.weights > 0 ? remaining * weight / n.weights : 0) : size.height
            let x: CGFloat
            switch alignment {
            case .center: x = bounds.midX - min(size.width, bounds.width) / 2
            case .trailing: x = bounds.maxX - min(size.width, bounds.width)
            default: x = bounds.minX
            }
            let fill = weight > 0 || alignment == .leading
            view.place(at: CGPoint(x: fill ? bounds.minX : x, y: y),
                       proposal: ProposedViewSize(width: fill ? bounds.width : min(size.width, bounds.width), height: height))
            y += height
        }
    }
}
