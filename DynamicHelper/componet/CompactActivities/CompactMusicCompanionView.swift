// The three hand-designed music combinations. The left artwork/spectrum
// establishes both side widths, and progress occupies the entire lower edge.
import SwiftUI

struct CompactMusicCompanionView: View {
    let layout: CompactActivityLayout
    let combination: CompactMusicCombination
    @ObservedObject private var music = MusicPlaybackMonitor.shared
    @ObservedObject private var countdown = ClockCountdownStore.shared

    var body: some View {
        Group {
            if combination.hasCountdown {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    composition(at: context.date)
                }
            } else {
                composition(at: .now)
            }
        }
        .onAppear { music.beginActiveMonitoring() }
        .onDisappear { music.endActiveMonitoring() }
    }

    private func composition(at date: Date) -> some View {
        let progressHeight = combination.progressHeight
        let topHeight = max(0, layout.height - progressHeight)
        return VStack(spacing: 0) {
            NotchCenteredLayout {
                HStack(spacing: CompactActivityLayout.musicIconSpacing) {
                    artwork
                    AudioSpectrumView(isPlaying: .constant(music.isPlaying))
                        .frame(width: CompactActivityLayout.musicSpectrumWidth, height: 24)
                }
                .frame(width: layout.leadingWidth, height: topHeight, alignment: .trailing)
                PhysicalNotchSpacer(width: layout.musicCenterGap)
                trailing(at: date)
                    .frame(width: layout.trailingWidth, height: topHeight, alignment: .leading)
            }
            .frame(height: topHeight)

            // A black one-point separator keeps the two tracks distinct.
            CompactFullWidthProgress(value: music.progress, tint: .white)
            if combination.hasCountdown {
                Color.black.frame(height: combination.progressGap)
                    .accessibilityHidden(true)
                CompactFullWidthProgress(value: countdownProgress(at: date), tint: .orange)
            }
        }
        .frame(width: layout.innerWidth, height: layout.height, alignment: .top)
    }

    private var artwork: some View {
        Group {
            if let image = music.artwork {
                Image(nsImage: image).resizable()
            } else {
                AppIcon(for: "com.apple.Music").resizable()
            }
        }
        .scaledToFill()
        .frame(width: CompactActivityLayout.musicArtworkWidth,
               height: CompactActivityLayout.musicArtworkWidth)
        .clipShape(RoundedRectangle(cornerRadius: 5))
    }

    @ViewBuilder
    private func trailing(at date: Date) -> some View {
        switch combination {
        case .remote:
            remoteWithOptionalDetail
        case .countdown:
            countdownWithOptionalTime(at: date)
        case .agent:
            AgentActivityView(detail: .iconOnly, badgeSize: 24)
        case .remoteAndCountdown:
            HStack(spacing: 6) {
                remoteIcon
                countdownIcon
            }
            .accessibilityLabel("通用控制與倒數計時")
        case .remoteAndAgent:
            HStack(spacing: 5) {
                remoteIcon
                AgentActivityView(detail: .iconOnly, badgeSize: 22)
            }
            .accessibilityLabel("通用控制與 Agent 任務")
        case .countdownAndAgent:
            HStack(spacing: 5) {
                countdownIcon
                AgentActivityView(detail: .iconOnly, badgeSize: 22)
            }
            .accessibilityLabel("倒數計時與 Agent 任務")
        }
    }

    private var remoteIcon: some View {
        Image(systemName: "desktopcomputer")
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(Color.blue.opacity(0.9))
            .accessibilityLabel("通用控制")
    }

    private var countdownIcon: some View {
        Image(systemName: "timer")
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.orange)
            .accessibilityLabel("倒數計時")
    }

    private var remoteName: String {
        let peer = RemoteInputInterceptor.shared.clientInfo
        return peer.name.isEmpty ? (peer.os.isEmpty ? "Windows" : peer.os) : peer.name
    }

    private var remoteWithOptionalDetail: some View {
        // ViewThatFits measures the real text (including the actual peer name)
        // rather than making the island wider to accommodate it.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 3) {
                remoteIcon
                VStack(alignment: .leading, spacing: 1) {
                    Text(remoteName)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color.blue.opacity(0.9))
                    Text("⌃⌥⌘U")
                        .font(.system(size: 8, weight: .medium))
                        .foregroundStyle(.white.opacity(0.75))
                }
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
            }
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityLabel("\(remoteName)，按 Control Option Command U 解除通用控制")

            HStack(spacing: 3) {
                remoteIcon
                Text(remoteName)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.blue.opacity(0.9))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .fixedSize(horizontal: true, vertical: false)

            remoteIcon
        }
    }

    private func countdownWithOptionalTime(at date: Date) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 3) {
                countdownIcon
                Text(ClockCountdownStore.formatted(countdown.remainingSeconds(at: date)))
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.orange)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .fixedSize(horizontal: true, vertical: false)
            countdownIcon
        }
    }

    private func countdownProgress(at date: Date) -> Double {
        guard countdown.durationSeconds > 0 else { return 0 }
        return Double(countdown.remainingSeconds(at: date)) / Double(countdown.durationSeconds)
    }
}

private struct CompactFullWidthProgress: View {
    let value: Double
    let tint: Color

    var body: some View {
        GeometryReader { geometry in
            let fraction = value.isFinite ? min(1, max(0, value)) : 0
            ZStack(alignment: .leading) {
                Rectangle().fill(tint.opacity(0.18))
                Rectangle().fill(tint)
                    .frame(width: geometry.size.width * CGFloat(fraction))
            }
        }
        .frame(height: 1)
        .clipped()
        .accessibilityHidden(true)
    }
}
