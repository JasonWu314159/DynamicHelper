//
//  FileProcess.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 4/23/25.
//
import AppKit
import QuickLookThumbnailing
import UniformTypeIdentifiers
import ImageIO



var fileStorage:FileStorage = FileStorage()

class FileStorage: ObservableObject {
//    static let shared = FileStorage()
    
    static let mainDir = "CopiedItems"
    static var storageFolder: URL {
        let baseURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let appDataDirectory = baseURL
            .appendingPathComponent("DynamicHelper")
            .appendingPathComponent(Self.mainDir)
        return appDataDirectory
    }
    
    var lastScrollFileID:UUID? = nil
    
    struct FileEntry: Identifiable, Equatable {
        let id: UUID
        let RealUrl: URL
        let fileName: String
        let addedAt = Date()
        let storageURL: URL
        
        var isClicked: Bool = false
        
        var icon: NSImage = NSImage()
        

        init?(url: URL) {
            let entryID = UUID()
            self.id = entryID
            self.RealUrl = url
            self.fileName = url.lastPathComponent
            // Separate copies by entry, so expiring one file cannot delete
            // a different file with the same name or a newly re-added item.
            let folder = FileStorage.storageFolder.appendingPathComponent("local-\(entryID.uuidString)", isDirectory: true)
            self.storageURL = folder.appendingPathComponent(fileName)
            guard StorageRetentionPolicy.owns(storageURL, within: FileStorage.storageFolder) else { return nil }
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: url, to: storageURL)
            } catch {
                try? FileManager.default.removeItem(at: folder)
                return nil
            }
        }

        /// The remote receiver has already atomically stored this file in a
        /// unique batch directory inside CopiedItems. Do not copy it again.
        fileprivate init(alreadyStored url: URL) {
            id = UUID()
            RealUrl = url
            fileName = url.lastPathComponent
            storageURL = url
            icon = NSImage(systemSymbolName: "doc", accessibilityDescription: nil) ?? NSImage()
        }

        // A lightweight placeholder is available immediately. No icon
        // server or Quick Look IPC is permitted on the import/drag path.
        static func placeholder(for url: URL) -> NSImage {
            let type = UTType(filenameExtension: url.pathExtension)
            let symbol: String
            if url.hasDirectoryPath { symbol = "folder.fill" }
            else if ShelfThumbnailPolicy.isArchive(url) { symbol = "doc.zipper" }
            else if type?.conforms(to: .image) == true { symbol = "photo" }
            else { symbol = "doc" }
            return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                ?? NSImage(systemSymbolName: "doc", accessibilityDescription: nil) ?? NSImage()
        }

        static func requestThumbnail(for url: URL, completion: @escaping (NSImage) -> Void) {
            let type = UTType(filenameExtension: url.pathExtension)
            // Archives only need a generic archive glyph. Generating a ZIP
            // thumbnail provides no useful preview and can invoke extensions.
            guard ShelfThumbnailPolicy.shouldRequestThumbnail(url) else { return }
            let size = CGSize(width: 64, height: 64)
            DispatchQueue.global(qos: .utility).async {
                if type?.conforms(to: .image) == true,
                   let image = loadUncroppedImage(for: url, size: size) {
                    DispatchQueue.main.async { completion(image) }
                    return
                }
                let request = QLThumbnailGenerator.Request(fileAt: url, size: size, scale: 2.0,
                                                            representationTypes: .all)
                QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { thumbnail, _ in
                    guard let cgImage = thumbnail?.cgImage else { return }
                    DispatchQueue.main.async {
                        completion(NSImage(cgImage: cgImage, size: size))
                    }
                }
            }
        }

        static func loadUncroppedImage(for url: URL, size: CGSize) -> NSImage? {
            if let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
                let maxPixel = Int(max(size.width, size.height) * 2)
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceShouldCacheImmediately: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: maxPixel
                ]
                if let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                    return NSImage(cgImage: cgImage, size: size)
                }
            }
            return nil
        }
        
    //    var isSelected: Bool = false
    }
    
    
    @Published var Files: [FileEntry] = []
    var lastScrollPos: CGFloat = 0
    private var inFlightURLs: Set<URL> = []
    private var expiryProtectedUntil: [UUID: Date] = [:]
    
    init(){
//        appendFileEntry
    }
    
    func handleDrop(providers: [NSItemProvider] , airDropViewSpace:ViewSpace) -> Bool {
        if airDropViewSpace.frame.contains(getMousePoint()) {
            return AirDropFunc.handleAirDrop(providers: providers)
        }
        
        var found = false
        
        for provider in providers {
            print("🔍 Registered type identifiers: \(provider.registeredTypeIdentifiers)")
            if provider.hasItemConformingToTypeIdentifier("public.rtf"){
                
            }
            else if provider.hasItemConformingToTypeIdentifier("public.html"){
                
            }
            else if provider.hasItemConformingToTypeIdentifier("public.item") {
                print("haha")
                found = true
                provider.loadItem(forTypeIdentifier: "public.item", options: nil) { (item, error) in
                    DispatchQueue.main.async {
                        if let data = item as? Data,
                           let url = NSURL(absoluteURLWithDataRepresentation: data, relativeTo: nil) as URL? {
                            self.appendFileEntry(from: url)
                        } else if let url = item as? URL {
                            self.appendFileEntry(from: url)
                            print("is URL")
                        }
                    }
                }
            } 
        }
        
        return found
    }
    
    
    func appendFileEntry(from url: URL) {
        let storagePrefix = FileStorage.storageFolder.resolvingSymlinksInPath().path
        if url.resolvingSymlinksInPath().path.hasPrefix(storagePrefix) { return }
        if self.FileisExist(url: url) || self.inFlightURLs.contains(url) { return }
        
        self.inFlightURLs.insert(url)
        DispatchQueue.global(qos: .userInitiated).async {
            let entry = FileEntry(url: url)
            DispatchQueue.main.async {
                self.inFlightURLs.remove(url)
                if var entry, !self.FileisExist(url: url) {
                    entry.icon = FileEntry.placeholder(for: entry.storageURL)
                    self.Files.append(entry)
                    self.requestThumbnail(for: entry)
                    RemoteFileTransfer.shared.offerShelfFiles([entry.storageURL])
                }
            }
        }
    }
    
    
    /// Register completed remote drag files on main immediately, then create
    /// thumbnails off the main thread as in the regular drag workflow.
    func appendReceivedFiles(_ urls: [URL]) {
        let root = Self.storageFolder.resolvingSymlinksInPath().path + "/"
        let newEntries = urls.filter {
            $0.resolvingSymlinksInPath().path.hasPrefix(root) &&
                FileManager.default.fileExists(atPath: $0.path) && !FileisExist(url: $0)
        }.map { url -> FileEntry in
            var entry = FileEntry(alreadyStored: url)
            entry.icon = FileEntry.placeholder(for: url)
            return entry
        }
        Files.append(contentsOf: newEntries)
        if let last = newEntries.last { lastScrollFileID = last.id }
        for entry in newEntries { requestThumbnail(for: entry) }
    }

    private func requestThumbnail(for entry: FileEntry) {
        FileEntry.requestThumbnail(for: entry.storageURL) { [weak self] icon in
            guard let self, let index = self.Files.firstIndex(where: { $0.id == entry.id }) else { return }
            self.Files[index].icon = icon
        }
    }

    func protectFromExpiry(id: UUID) {
        expiryProtectedUntil[id] = Date().addingTimeInterval(60)
    }

    func expireShelf(hours: Int, now: Date = Date()) {
        // A provider can read an imported file after the drop completes.
        // Do not remove shelf copies during mouse drags or active transfers.
        guard !ShelfDragSession.shared.isDragging, NSEvent.pressedMouseButtons == 0,
              !RemoteFileTransfer.shared.isTransferInProgress else { return }
        expiryProtectedUntil = expiryProtectedUntil.filter { $0.value > now }
        let expired = Files.filter {
            (expiryProtectedUntil[$0.id] ?? .distantPast) <= now &&
            StorageRetentionPolicy.isExpired($0.addedAt, hours: hours, now: now)
        }
        guard !expired.isEmpty else { return }
        let ids = Set(expired.map(\.id))
        Files.removeAll { ids.contains($0.id) }
        if let lastScrollFileID, ids.contains(lastScrollFileID) { self.lastScrollFileID = nil }
        let remainingURLs = Set(Files.map { $0.storageURL.standardizedFileURL })
        let root = Self.storageFolder
        // Do not use RealUrl here: local shelf items point to original files.
        // Expiry is local; it does not issue remove commands to Windows.
        let urls = Set(expired.map { $0.storageURL.standardizedFileURL }).subtracting(remainingURLs)
        DispatchQueue.global(qos: .utility).async {
            for url in urls where StorageRetentionPolicy.owns(url, within: root) {
                try? FileManager.default.removeItem(at: url)
                let parent = url.deletingLastPathComponent()
                if parent.lastPathComponent.hasPrefix("local-"),
                   StorageRetentionPolicy.owns(parent, within: root),
                   (try? FileManager.default.contentsOfDirectory(atPath: parent.path).isEmpty) == true {
                    try? FileManager.default.removeItem(at: parent)
                }
            }
        }
    }

    func removeRemoteSyncedFile(named fileName: String) {
        let key = fileName.precomposedStringWithCanonicalMapping.lowercased()
        let toRemove = Files.filter { $0.fileName.precomposedStringWithCanonicalMapping.lowercased() == key }
        Files.removeAll { $0.fileName.precomposedStringWithCanonicalMapping.lowercased() == key }
        let urls = toRemove.map { $0.storageURL }
        if !urls.isEmpty {
            DispatchQueue.global(qos: .utility).async {
                for url in urls {
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }
    }

    func clearRemoteSyncedFiles() {
        Files.removeAll()
        let folder = FileStorage.storageFolder
        DispatchQueue.global(qos: .utility).async {
            if FileManager.default.fileExists(atPath: folder.path) {
                try? FileManager.default.removeItem(at: folder)
            }
        }
    }

    func FileisExist(url: URL) -> Bool {
        return self.Files.contains(where: { $0.RealUrl == url })
    }
    

}

class AirDropFunc{
    
    static func handleAirDrop(providers: [NSItemProvider]) -> Bool {
        var fileURLs: [URL] = []
        let lock = NSLock()
        let group = DispatchGroup()
        
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier("public.item") {
                group.enter()
                provider.loadItem(forTypeIdentifier: "public.item", options: nil) { (item, error) in
                    let resolvedURL: URL?
                    if let data = item as? Data,
                       let url = NSURL(absoluteURLWithDataRepresentation: data, relativeTo: nil) as URL? {
                        resolvedURL = url
                    } else if let url = item as? URL {
                        resolvedURL = url
                    } else {
                        resolvedURL = nil
                    }
                    if let url = resolvedURL {
                        lock.lock()
                        fileURLs.append(url)
                        lock.unlock()
                    }
                    group.leave()
                }
            }
        }
        
        group.notify(queue: .main) {
            if !fileURLs.isEmpty {
                sendFilesViaAirDrop(fileURLs)
            }
        }
        
        return true
    }
    
    static func sendFilesViaAirDrop(_ urls: [URL]) {
        if let service = NSSharingService(named: .sendViaAirDrop) {
            service.perform(withItems: urls)
        } else {
            print("❌ 無法啟用 AirDrop 傳送")
        }
    }
    
}




