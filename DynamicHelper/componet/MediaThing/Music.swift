//
//  Music.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/4/18.
//

import OSAKit
import Foundation // For DispatchQueue
import SwiftUI

struct MusicView: View {
    @ObservedObject private var iTM: IslandTypeManager = IslandTypeManager.shared
    @ObservedObject private var monitor: MusicPlaybackMonitor = MusicPlaybackMonitor.shared
    
    @State var currentTime: Double = MusicInfo.currentTime
    @State var progress: Double = MusicInfo.progress
    @State private var handleMusicPlaybackStateChange: Bool = false
    @State private var isDraggingButPause: Bool = false
    @State private var AfterDraggingButPause: Double = 0.0
    
    var body: some View {
        HStack(spacing: 0){
            if iTM.checkNowIslandTypeIs(.Music){
                MusicIconButton(artwork: monitor.artwork)
                    .padding(.vertical,20)
                    .padding(.horizontal,30)
            }
            MusicView
        }
    }
    
    private var MusicView: some View {
        VStack(spacing:0){
            if !iTM.checkNowIslandTypeIs(.Music){
                MusicIconButton(artwork: monitor.artwork)
            }
            
            let isMusicMode = iTM.checkNowIslandTypeIs(.Music)
            let font1: CGFloat = isMusicMode ? 20 : 13
            let font2: CGFloat = isMusicMode ? 15 : 10
            
            MarqueeText(text: monitor.trackName, speed: 20, delay: 0.5, font: .system(size: font1), shouldMask: true)
                .padding(.horizontal)
                .padding(.top,5)
            MarqueeText(text: monitor.artistAndAlbumName, speed: 20, delay: 0.5, TextColor: Color.gray, font: .system(size: font2), shouldMask: true)
                .padding(.horizontal)
                .padding(.bottom,5)
            SliderBar(progress: $progress, isDragging: $handleMusicPlaybackStateChange)
                .onChange(of: handleMusicPlaybackStateChange) {
                    if !handleMusicPlaybackStateChange {
                        let targetTime = monitor.totalTime * progress
                        AfterDraggingButPause = targetTime
                        isDraggingButPause = !monitor.isPlaying
                        monitor.seek(to: targetTime)
                    }
                }
                .onChange(of: progress) {
                    if handleMusicPlaybackStateChange {
                        currentTime = monitor.totalTime * progress
                    }
                }
                .padding(.vertical,3)
            ZStack{
                let size: CGFloat = isMusicMode ? 30.0 : 20.0
                let font: CGFloat = isMusicMode ? 14.0 : 9.0
                
                VStack(){
                    HStack{
                        Text(SecondToMMSS(currentTime))
                            .foregroundColor(.white)
                            .font(.system(size: font))
                        Spacer()
                        Text(SecondToMMSS(monitor.totalTime))
                            .foregroundColor(.white)
                            .font(.system(size: font))
                    }
                }.frame(alignment: .top)
                .padding(.horizontal)
                HStack(spacing:3){
                    MenuItemButton(systemName: "backward.fill", onTap: { ControlMusic(0) }, size: size, ResizeMagin: 1.2).padding(.vertical,3)
                    
                    MenuItemButton(systemName: monitor.isPlaying ? "pause.fill" : "play.fill", onTap: { ControlMusic(1) }, size: size, ResizeMagin: 1.2).padding(.vertical,3)
                    
                    MenuItemButton(systemName: "forward.fill", onTap: { ControlMusic(2) }, size: size, ResizeMagin: 1.2).padding(.vertical,3)
                }.frame(maxHeight: size)
                
            }
        }
        .frame(
            maxWidth: iTM.checkNowIslandTypeIs(.Music) ? .infinity : 180,
            maxHeight: .infinity
        )
        .onAppear {
            currentTime = monitor.currentTime
            progress = monitor.progress
            monitor.beginActiveMonitoring()
        }
        .onDisappear {
            monitor.endActiveMonitoring()
        }
        .onChange(of: monitor.currentTime) { _, newValue in
            if !handleMusicPlaybackStateChange {
                currentTime = newValue
            }
        }
        .onChange(of: monitor.progress) { _, newValue in
            if !handleMusicPlaybackStateChange {
                progress = newValue
            }
        }
    }
    
    func ControlMusic(_ function: Int){
        switch function {
        case 0:
            monitor.previous(currentTime: currentTime)
        case 1:
            let seekTarget = isDraggingButPause ? AfterDraggingButPause : nil
            isDraggingButPause = false
            monitor.togglePlayPause(seekAfterResume: seekTarget)
        case 2:
            monitor.next()
        default:
            return
        }
    }
}


//#Preview {
//    MusicView()
//}
