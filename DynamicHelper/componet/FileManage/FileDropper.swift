//
//  FileDropper.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 4/23/25.
//

import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Inspect

struct DroppableIslandView: View {
    @ObservedObject var storedFiles:FileStorage = fileStorage
    @ObservedObject var fileDropViewSpace = ViewSpace.FileDrop
    var width:CGFloat = 360
    var height:CGFloat = 100
    
    @State private var offsetX:CGFloat = 0
    
    
    var body: some View {
        GeometryReader { geo in
            ZStack() {
                if !storedFiles.Files.isEmpty {
                    FileContainerView(storedFiles:storedFiles)
                    .frame(maxHeight: .infinity)
                    .onTapGesture {
                        for i in 0..<storedFiles.Files.count {
                            storedFiles.Files[i].isClicked = false
                        }
                    }
                }
                RoundedRectangle(cornerRadius: 30)
                    .stroke(
                        Color(red: 0.5, green: 0.5, blue: 0.5),
                        lineWidth: ViewSpace.FileDrop.isHovering ? 10 : 5
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if(storedFiles.Files.isEmpty ){
                    Text("將檔案拖曳到這裡").foregroundColor(.gray)
                }
            }
            .padding()
            .cornerRadius(30)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear {
                ViewSpace.FileDrop.isHovering = false
            }
            .onChange(of: geo.frame(in: .global)) { 
                ViewSpace.FileDrop.frame = geo.frame(in: .global)
            }
            
        }
    }

    
}


struct FileContainerView: View {
    @ObservedObject var storedFiles:FileStorage
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach($storedFiles.Files) {$file in
                        FileInfoView(file: $file, storedFiles: storedFiles).id($file.id)
                        
                    }
                    Color.clear
                        .onAppear{
                            withAnimation {
                                proxy.scrollTo(
                                    storedFiles.lastScrollFileID, anchor: .center
                                )
                            }
                        }
                }
                .padding()
                
            }
            .inspect { (nsScrollView: NSScrollView) in
                nsScrollView.hasHorizontalScroller = false
                nsScrollView.hasVerticalScroller = false
            }
        }
    }
}


struct FileInfoView: View  {
    @Binding var file: FileStorage.FileEntry
    @ObservedObject var storedFiles:FileStorage
    @State private var isHovered: Bool = false
    @State private var isExist = true
    var body: some View {
        ZStack{
            if(file.isClicked){
                RoundedRectangle(cornerRadius: 5)
                    .stroke(
                        Color.gray,
                        lineWidth: 2
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(
                        RoundedRectangle(cornerRadius: 5)
                            .fill(Color.gray.opacity(0.4))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    )
            }
            else if(isHovered){
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.gray.opacity(0.4))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            VStack {
                Image(nsImage: file.icon)
                    .resizable()
                    .frame(width: 50, height: 50)
                    .cornerRadius(6)
                ZStack{
                    MarqueeText(text: file.RealUrl.lastPathComponent, speed: 20, delay: 0.5,font: .system(size: 13))
                        .padding(.vertical,0)
                    Color.clear
                        .contentShape(Rectangle()) 
                        .frame(maxHeight: 14)
                }
            }
            .clipped()
            .padding(.horizontal,6)
            .overlay {
                ShelfDragSource(file: file, onClick: { flags in
                    let c = file.isClicked
                    if flags.contains(.command) {
                        NSWorkspace.shared.open(file.RealUrl)
                    } else if flags.contains(.option) {
                        NSWorkspace.shared.activateFileViewerSelecting([file.RealUrl])
                    } else if !flags.contains(.shift) {
                        for i in storedFiles.Files.indices {
                            storedFiles.Files[i].isClicked = false
                        }
                    }
                    file.isClicked = !c
                }, onStart: {
                    storedFiles.protectFromExpiry(id: file.id)
                }, onFinish: { dragged, remove, operation in
                    storedFiles.protectFromExpiry(id: dragged.id)
                    guard remove, !operation.isEmpty else { return }
                    storedFiles.Files.removeAll { $0.id == dragged.id }
                    // A received remote file is itself the source. Keep its
                    // bytes until shelf cleanup, even after a successful drop.
                    if dragged.RealUrl.standardizedFileURL != dragged.storageURL.standardizedFileURL {
                        DispatchQueue.global(qos: .utility).async {
                            try? FileManager.default.removeItem(at: dragged.storageURL)
                        }
                    }
                }, onRemove: {
                    removeEntry()
                })
            }
            
            if(isHovered){
                HStack{
                    Spacer()
                    VStack{
                        ZStack{
                            Circle()
                                .fill(Color.black) // 填滿藍色
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                
                            Image(systemName: "x.circle.fill")
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .foregroundStyle(.gray)
                                .onTapGesture {
                                    isExist = false
                                    let targetURL = file.storageURL
                                    let targetFile = file
                                    withAnimation(.linear){
                                        storedFiles.Files.removeAll { $0 == targetFile }
                                    }
                                    DispatchQueue.global(qos: .utility).async {
                                        try? FileManager.default.removeItem(at: targetURL)
                                    }
                                }
                        }.frame(width: 16, height: 16)
                            .offset(x:8, y:-8)
                        Spacer()
                    }
                }
            }
        }
        .onHover{ hovering in
            isHovered = hovering
            if isExist {
                storedFiles.lastScrollFileID = file.id
            }
        }
    }
    private func removeEntry() {
        isExist = false
        let targetFile = file
        storedFiles.Files.removeAll { $0.id == targetFile.id }
        RemoteFileTransfer.shared.notifyShelfRemove(fileName: targetFile.fileName)
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.removeItem(at: targetFile.storageURL)
        }
    }

}


extension AppDelegate{
    func DeleteAllCopyFile() {
        fileStorage.Files.removeAll()
        RemoteFileTransfer.shared.notifyShelfClear()
        let folder = FileStorage.storageFolder
        if FileManager.default.fileExists(atPath: folder.path) {
            try? FileManager.default.removeItem(at: folder)
        }
    }
}
