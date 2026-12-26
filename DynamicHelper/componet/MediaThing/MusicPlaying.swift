//
//  MusicPlaying.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/9/25.
//

import SwiftUI

struct MusicPlaying: View {
    @ObservedObject private var monitor: MusicPlaybackMonitor = MusicPlaybackMonitor.shared
    @ObservedObject private var island: IslandTypeManager = IslandTypeManager.shared
    
    @State private var isPlay: Bool = MusicPlaybackMonitor.shared.isPlaying
    @State private var lastTrackName: String = MusicPlaybackMonitor.shared.trackName
    @State private var hideWorkItem: DispatchWorkItem?
    @State private var collapseTitleWorkItem: DispatchWorkItem?
    
    private let TextSize: CGFloat = 13
    
    var body: some View {
        VStack(spacing: 0){
            HStack{
                Group {
                    if let image = monitor.artwork {
                        Image(nsImage: image).resizable()
                    } else {
                        AppIcon(for: "com.apple.Music").resizable()
                    }
                }
                .frame(width: 25, height: 25)
                .scaledToFit()
                .cornerRadius(5)
                .padding(5)
                if !IslandTypeManager.hasNotch{
                    MarqueeText(text: monitor.trackName, speed: 20, font: .system(size: TextSize), shouldMask: true)
                    .padding(.vertical,1)
                    .padding(.horizontal,1)
                }else{
                    Spacer()
                }
                AudioSpectrumView(isPlaying: $isPlay)
                    .frame(width: 25, height: 25)
                    .padding(.bottom,10)
            }
            .frame(height: IslandTypeManager.NotchHeight+1)
            if island.getNowIslandType() == .onMusicChanging{
                MarqueeText(text: monitor.trackName, speed: 20, font: .system(size: TextSize))
                    .padding(.horizontal,5)
                    .padding(.vertical,1)
            }
            else{
                GeometryReader{ geo in
                    Capsule()
                        .fill(.white)
                        .frame(width: geo.size.width * monitor.progress, height: 1)
                }
                .padding(.horizontal,5)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            isPlay = monitor.isPlaying
            lastTrackName = monitor.trackName
            monitor.beginActiveMonitoring()
            if !monitor.isPlaying {
                scheduleAutoHide()
            }
        }
        .onDisappear {
            hideWorkItem?.cancel()
            hideWorkItem = nil
            collapseTitleWorkItem?.cancel()
            collapseTitleWorkItem = nil
            monitor.endActiveMonitoring()
        }
        .onChange(of: monitor.isPlaying) { _, playing in
            isPlay = playing
            if playing {
                hideWorkItem?.cancel()
                hideWorkItem = nil
            } else {
                scheduleAutoHide()
            }
        }
        .onChange(of: monitor.trackName) { _, newTrack in
            guard !newTrack.isEmpty, newTrack != lastTrackName else { return }
            lastTrackName = newTrack
            if IslandTypeManager.hasNotch {
                island.OutsideChangeIslandType(to: .onMusicChanging)
                collapseTitleWorkItem?.cancel()
                let work = DispatchWorkItem {
                    if IslandTypeManager.shared.getNowIslandType() == .onMusicChanging {
                        IslandTypeManager.shared.OutsideChangeIslandType(to: .onMusicPlaying)
                    }
                }
                collapseTitleWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 7.0, execute: work)
            }
        }
    }
    
    private func scheduleAutoHide() {
        hideWorkItem?.cancel()
        let work = DispatchWorkItem {
            if !MusicPlaybackMonitor.shared.isPlaying {
                let nowType = IslandTypeManager.shared.getNowIslandType()
                if nowType == .onMusicPlaying || nowType == .onMusicChanging {
                    IslandTypeManager.shared.OutsideChangeIslandType(to: .hide)
                }
            }
        }
        hideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }
}


