// The single remote-control activity uses the same blue visual language as
// the combined compact activity, with the physical notch kept clear.
import SwiftUI

struct RemoteControlHint: View {
    private var deviceName: String {
        let peer = RemoteInputInterceptor.shared.clientInfo
        let name = peer.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? (peer.os.isEmpty ? "Windows" : peer.os) : name
    }

    private let blue = Color.blue.opacity(0.9)

    var body: some View {
        GeometryReader { geometry in
            let reserved = PhysicalNotchSpacer.reservedWidth(on: ScreenMonitor.getNowScreen())
            let gap = reserved > 0 ? reserved : 8
            let side = max(0, (geometry.size.width - gap) / 2)
            HStack(spacing: 0) {
                HStack(spacing: 5) {
                    Image(systemName: "desktopcomputer")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(blue)
                    Text(deviceName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(blue)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 4)
                .frame(width: side, alignment: .center)

                PhysicalNotchSpacer(width: gap)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 5) {
                        shortcut
                        Text("解除")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(.white.opacity(0.65))
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    shortcut
                }
                .padding(.horizontal, 4)
                .frame(width: side)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(deviceName) 通用控制中，按 Control Option Command U 解除")
    }

    private var shortcut: some View {
        Text("⌃⌥⌘ U")
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 5))
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(.white.opacity(0.16), lineWidth: 0.5)
            }
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }
}
