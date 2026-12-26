//
//  SoundController.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 4/24/25.
//

import SwiftUI
import CoreAudio
import Foundation


struct SoundController: View {
    @ObservedObject private var volumeManager = VolumeListenerManager.VolumeManager
    @State private var isPressed = false
    @State var isHovering: Bool = false
    
    var size: CGFloat = defaultMenuItemButtonSize
    let sizeR: CGFloat = defaultMenuItemButtonSizeR
    let hoverMaxTime: CGFloat = 1
    let BigSize: CGFloat = 3.9
    @State var BigType: Bool = false
    @State var timer: Timer?
    @State var volume: Double = Double(VolumeListenerManager.VolumeManager.volume)
    @State var isDragged: Bool = false
    
    var body: some View {
        let pressGesture = DragGesture(minimumDistance: 0)
            .onChanged { _ in
                guard !isPressed else { return }
                isPressed = true
                var mute = !VolumeFunc.isSystemMuted() || volumeManager.volume == 0
                if !volumeManager.canGetVolume { mute = !VolumeFunc.isSystemMuted() }
                VolumeFunc.setSystemMute(mute)
            }
            .onEnded { _ in
                isPressed = false
            }
        ZStack {
            RoundedRectangle(cornerRadius: defaultMenuItemButtonRadius)
                .fill(Color.gray.opacity(isHovering ? 0.6 : 0.0))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            ZStack{
                HStack{
                    Image(
                        systemName: getVolumeIcon(volumeManager)
                    )
                    .font(.system(size: size*sizeR))
                    .foregroundStyle(volumeManager.canGetVolume ? .white : .red)
                    .scaleEffect(isPressed ? 1.0 : defaultMenuItemButtonResizeMagin)
                    .gesture(pressGesture)
                    .offset(x: 0)
                    .help(volumeManager.canGetVolume ? "" : "無法取得聲音資訊")
                }
                .padding(.horizontal,4)
                .frame(maxWidth: .infinity, maxHeight: .infinity,alignment: .leading)
                if(BigType){
                    HStack{
                        SliderBar(progress: $volume, isDragging: $isDragged)
                            .onChange(of: volume) { _, newValue in
                                if !volumeManager.isMuted || newValue != 0 {
                                    VolumeFunc.setSystemVolume(Float(newValue))
                                }
                                VolumeFunc.setSystemMute(newValue == 0)
                            }.onChange(of: volumeManager.isMuted) { _, _ in
                                volume = volumeManager.isMuted ? 0.0 : Double(volumeManager.volume)
                            }.onChange(of: volumeManager.volume) { _, _ in
                                if !isDragged {
                                    volume = Double(volumeManager.volume)
                                }
                            }
                    }
                    .padding(.leading,size*sizeR)
                }
            }
            
        }.onHover { entered in
            entered ? self.startTimer() : self.stopTimer()
            withAnimation(.easeInOut(duration: 0.2)){
                BigType = entered ? BigType : false
                isHovering = entered
            }
        }
        .scaleEffect(x: isHovering ? defaultMenuItemButtonResizeMagin : 1.0 , y:isHovering ? defaultMenuItemButtonResizeMagin : 1.0)
        .frame(width: BigType ? size*BigSize : size, height: size)
        .offset(x: BigType ? size*(defaultMenuItemButtonResizeMagin-1)*(BigSize-1) : 0)
        .contextMenu {
            setOutputDeviceView()
        }
        .onChange(of: volumeManager.canGetVolume) { _, _ in
            volume = Double(volumeManager.volume)
        }
        .onAppear {
            volume = volumeManager.isMuted ? 0.0 : Double(volumeManager.volume)
        }
        .onDisappear {
            stopTimer()
        }
    }
    
    
    func getVolumeIcon(_ VLM: VolumeListenerManager) -> String {
        let IconArray: [String] = ["volume.1.fill", "volume.2.fill", "volume.3.fill", "volume.3.fill"]
        if !VLM.canGetVolume { return VLM.isMuted ? "speaker.badge.exclamationmark" : "speaker.badge.exclamationmark.fill" }
        if VLM.isMuted { return "volume.slash.fill" }
        if VLM.volume < 0.05 { return "volume.fill" }
        let idx = min(max(Int(VLM.volume * 3), 0), IconArray.count - 1)
        return IconArray[idx]
    }
    
    
    func getXExten(_ BigType:Bool, _ isHovering:Bool)->CGFloat{
        if(BigType){
            return (defaultMenuItemButtonResizeMagin-1)/BigSize+1
        }else if(isHovering){
            return defaultMenuItemButtonResizeMagin
        }else{
            return 1
        }
        
    }
    
    func startTimer() {
        stopTimer()
        if !volumeManager.canGetVolume { return }
        self.timer = Timer.scheduledTimer(withTimeInterval: hoverMaxTime, repeats: false) { _ in
            withAnimation(.easeInOut(duration: 0.2)){
                BigType = true
            }
        }
    }
    
    func stopTimer() {
        self.timer?.invalidate()
        self.timer = nil
    }
}



struct setOutputDeviceView: View {
    @State var COD = VolumeFunc.getCurrentOutputDeviceID()
    var body: some View {
        Text("設定輸出裝置")
        ForEach (getOutputDevice(), id:\.ID){device in
            Button(action: {
                VolumeFunc.setOutputDevice(device.ID)
                COD = VolumeFunc.getCurrentOutputDeviceID()
            }) {
                Text(device.name)
                if device.ID == COD {
                    Image(systemName: "checkmark")
                }
            }
            .onAppear {
                COD = VolumeFunc.getCurrentOutputDeviceID()
            }
        }
    }
    
    func getOutputDevice() -> [(ID:UInt32,name:String)] {
        var result: [(ID: UInt32, name: String)] = []
        if let devices = VolumeFunc.getAllAbleOutputDevice() {
            for (id, info) in devices {
                if info.type == .input || info.type == .unkown { continue }
                result.append((ID: id, name: info.name))
            }
        }
        return result
    }
}
