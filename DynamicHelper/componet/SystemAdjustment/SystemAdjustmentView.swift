// Compact HUD: both icons sit beside the camera cutout; the bar runs below it.
import SwiftUI

struct SystemAdjustmentView: View {
    let snapshot: SystemAdjustmentSnapshot
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var obstructed: Bool { IslandTypeManager.hasObstructedCenter }

    private var icons: (String, String) {
        snapshot.kind == .volume ? ("speaker.slash.fill", "speaker.wave.3.fill") : ("sun.min.fill", "sun.max.fill")
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Image(systemName: icons.0)
                    .frame(maxWidth: .infinity, alignment: obstructed ? .center : .leading)
                PhysicalNotchSpacer(width: obstructed
                    ? PhysicalNotchSpacer.reservedWidth(on: ScreenMonitor.getNowScreen()) : 0)
                Image(systemName: icons.1)
                    .frame(maxWidth: .infinity, alignment: obstructed ? .center : .trailing)
            }
            .padding(.horizontal, obstructed ? 0 : 5)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(.white)
            .frame(height: IslandTypeManager.getBaseWindowSize(.onMusicPlaying).height)

            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.22))
                    Capsule().fill(.white)
                        .frame(width: geometry.size.width * snapshot.progress)
                }
                .animation(reduceMotion || InteractionPreferences.animationSeconds == 0 ? nil : .easeOut(duration: 0.15), value: snapshot.progress)
            }
            .frame(height: 5)
            .padding(.horizontal, 5)
            .padding(.bottom, 3)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(snapshot.kind == .volume ? "音量" : "螢幕亮度")
        .accessibilityValue(snapshot.muted ? "靜音" : "\(Int((snapshot.progress * 100).rounded()))%")
    }
}
