// A physical notch is an obstruction, not a flexible Spacer. SwiftUI measures
// each activity group and lays it immediately next to this reserved region.
import SwiftUI
import AppKit

struct PhysicalNotchSpacer: View {
    let width: CGFloat

    // A little clearance prevents an icon from touching the actual cutout;
    // the extra padding at the *outside* of the capsule is handled separately.
    static func reservedWidth(on screen: NSScreen) -> CGFloat {
        guard screen.safeAreaInsets.top > 0 else { return 0 }
        let clearance: CGFloat = 3
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            return max(0, screen.frame.width - 2 * min(left.width, right.width)) + 2 * clearance
        }
        return 190 * max(1, screen.safeAreaInsets.top / 32) + 2 * clearance
    }

    var body: some View {
        Color.clear
            .frame(width: max(0, width), height: 0)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

/// Three children: leading activity group, physical notch, trailing group.
/// The notch stays centered regardless of unequal intrinsic group widths.
struct NotchCenteredLayout: Layout {
    private func measured(_ subviews: Subviews) -> (leading: CGSize, notch: CGSize, trailing: CGSize) {
        (subviews[0].sizeThatFits(.unspecified),
         subviews[1].sizeThatFits(.unspecified),
         subviews[2].sizeThatFits(.unspecified))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 3 else { return .zero }
        let sizes = measured(subviews)
        return CGSize(
            width: NotchLayoutGeometry.totalWidth(leading: sizes.leading.width,
                trailing: sizes.trailing.width, notch: sizes.notch.width),
            height: max(sizes.leading.height, sizes.trailing.height)
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let sizes = measured(subviews)
        let midpoint = CGPoint(x: bounds.midX, y: bounds.midY)
        subviews[1].place(at: midpoint, anchor: .center,
                          proposal: ProposedViewSize(sizes.notch))
        subviews[0].place(at: CGPoint(x: midpoint.x - sizes.notch.width / 2, y: midpoint.y),
                          anchor: .trailing, proposal: ProposedViewSize(sizes.leading))
        subviews[2].place(at: CGPoint(x: midpoint.x + sizes.notch.width / 2, y: midpoint.y),
                          anchor: .leading, proposal: ProposedViewSize(sizes.trailing))
    }
}
