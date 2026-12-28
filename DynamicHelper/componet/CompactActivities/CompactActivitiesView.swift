// Persistent island composition. Slots are laid out around the physical notch,
// or as a continuous capsule on displays without a notch.
import SwiftUI

struct CompactActivitiesView: View {
    let layout: CompactActivityLayout

    var body: some View {
        Group {
            if let combination = layout.musicCombination {
                CompactMusicCompanionView(layout: layout, combination: combination)
            } else if layout.notchGap > 0 {
                NotchCenteredLayout {
                    group(layout.leading, alignment: .trailing)
                    PhysicalNotchSpacer(width: layout.notchGap)
                    group(layout.trailing, alignment: .leading)
                }
            } else {
                HStack(spacing: CompactActivityLayout.spacing) {
                    if !layout.leading.isEmpty { group(layout.leading) }
                    if !layout.trailing.isEmpty { group(layout.trailing) }
                }
            }
        }
        .frame(height: layout.height)
        .padding(.horizontal, CompactActivityLayout.contentInset)
        .foregroundStyle(.white)
    }

    private func group(_ slots: [CompactActivitySlot], alignment: Alignment = .center) -> some View {
        HStack(spacing: CompactActivityLayout.spacing) {
            ForEach(slots) { slot in
                tile(slot)
                    .frame(width: slot.width, height: layout.height - 4, alignment: alignment)
            }
        }
    }

    @ViewBuilder
    private func tile(_ slot: CompactActivitySlot) -> some View {
        if slot.kind == .agent {
            AgentActivityView(detail: .iconOnly)
        } else if slot.detail == .iconOnly && slot.kind != .music {
            // A truly icon-only slot: no text, timer or hardware polling.
            Image(systemName: slot.kind.icon)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(iconColor(slot.kind))
                .accessibilityLabel(slot.kind.title)
        } else {
            switch slot.kind {
            case .music: CompactMusicActivity(detail: slot.detail)
            case .remote: CompactRemoteActivity(detail: slot.detail)
            case .game: GameModeHardwareInfoView(compactDetail: slot.detail)
            case .countdown: CompactCountdownActivity(detail: slot.detail)
            case .agent: EmptyView()
            }
        }
    }

    private func iconColor(_ kind: CompactActivityKind) -> Color {
        switch kind {
        case .remote: return .blue
        case .countdown: return .orange
        case .game: return .white
        case .music: return .purple
        case .agent: return .cyan
        }
    }
}

private struct CompactMusicActivity: View {
    let detail: CompactActivityDetail
    @ObservedObject private var music = MusicPlaybackMonitor.shared

    var body: some View {
        Group {
            if detail == .iconOnly {
                artwork.accessibilityLabel("音樂播放")
            } else if detail == .minimal {
                VStack(spacing: 1) {
                    HStack(spacing: 4) {
                        artwork
                        spectrum
                    }
                    progress
                }
                .accessibilityLabel("音樂播放")
            } else {
                HStack(spacing: 5) {
                    artwork
                    metadata
                    spectrum
                }
            }
        }
        .onAppear { music.beginActiveMonitoring() }
        .onDisappear { music.endActiveMonitoring() }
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
        .frame(width: artworkSize, height: artworkSize)
        .clipShape(RoundedRectangle(cornerRadius: 5))
    }

    private var artworkSize: CGFloat {
        switch detail {
        case .iconOnly: return 24
        case .minimal, .balanced: return 21
        case .full: return 28
        }
    }

    private var spectrum: some View {
        AudioSpectrumView(isPlaying: .constant(music.isPlaying))
            .frame(width: detail == .full ? 25 : 18, height: 24)
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 2) {
            MarqueeText(text: music.trackName.isEmpty ? "音樂" : music.trackName,
                        speed: 18, font: .system(size: 11, weight: .semibold), shouldMask: true)
                .frame(height: 13)
            if detail == .full && !music.artistAndAlbumName.isEmpty {
                Text(music.artistAndAlbumName)
                    .font(.system(size: 9))
                    .foregroundStyle(.white.opacity(0.60))
                    .lineLimit(1)
            }
            progress
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var progress: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.18))
                Capsule().fill(.white.opacity(0.85))
                    .frame(width: geometry.size.width * CGFloat(min(1, max(0, music.progress))))
            }
        }
        .frame(height: 2)
    }
}

private struct CompactRemoteActivity: View {
    let detail: CompactActivityDetail
    private var name: String {
        let peer = RemoteInputInterceptor.shared.clientInfo
        return peer.name.isEmpty ? (peer.os.isEmpty ? "Windows" : peer.os) : peer.name
    }

    var body: some View {
        HStack(spacing: 5) {
            symbol
            VStack(alignment: .leading, spacing: 2) {
                if detail == .minimal {
                    Text("遠端").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.blue.opacity(0.9))
                } else {
                    deviceName
                }
                if detail == .full {
                    Text("⌃⌥⌘U 結束")
                        .font(.system(size: 9))
                        .foregroundStyle(.white.opacity(0.65))
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var symbol: some View {
        Image(systemName: "desktopcomputer")
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(Color.blue.opacity(0.9))
    }
    private var deviceName: some View {
        Text(name)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Color.blue.opacity(0.9))
            .lineLimit(1)
    }
}

private struct CompactCountdownActivity: View {
    let detail: CompactActivityDetail
    @ObservedObject private var countdown = ClockCountdownStore.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 3) {
                if detail != .minimal { symbol }
                readout(countdown.remainingSeconds(at: context.date))
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var symbol: some View {
        Image(systemName: "timer")
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.orange)
    }
    private func readout(_ remaining: Int) -> some View {
        Text(ClockCountdownStore.formatted(remaining))
            .font(.system(size: 12, weight: .semibold, design: .monospaced))
            .foregroundStyle(.orange)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }
}


// A temporary second row below the physical notch. The activity header
// stays mounted, so track changes do not remove the timer/remote/game tiles.
struct CompactTrackBanner: View {
    let isVisible: Bool
    let width: CGFloat
    @ObservedObject private var music = MusicPlaybackMonitor.shared

    var body: some View {
        Text(music.trackName)
            .font(.system(size: 13))
            .lineLimit(1)
            .truncationMode(.tail)
            .minimumScaleFactor(0.85)
            .contentTransition(.identity)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .frame(width: width, height: IslandTypeManager.trackBannerHeight)
            .clipped()
            // Disable text layout/position animation, keeping only the
            // outer banner opacity animated.
            .transaction { $0.animation = nil; $0.disablesAnimations = true }
            .opacity(isVisible ? 1 : 0)
            .accessibilityHidden(!isVisible)
            .allowsHitTesting(false)
    }
}
