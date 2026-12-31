import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Prepares file URLs and, for a small valid PNG, its original image bytes.
struct ClipboardFilePasteboard {
    private static let maxPNGBytes = 32 * 1024 * 1024
    private let urls: [URL]
    private let png: Data?

    init(_ urls: [URL]) {
        self.urls = urls
        png = urls.count == 1 ? urls.first.flatMap(Self.readPNG) : nil
    }

    /// The caller clears the board after checking that it can be replaced.
    func write(to pasteboard: NSPasteboard) -> Bool {
        if let png, let url = urls.first {
            let item = NSPasteboardItem()
            if item.setString(url.absoluteString, forType: .fileURL),
               item.setData(png, forType: .png) {
                return pasteboard.writeObjects([item])
            }
        }
        return pasteboard.writeObjects(urls.map { $0 as NSURL })
    }

    private static func readPNG(_ url: URL) -> Data? {
        guard url.isFileURL, url.pathExtension.lowercased() == "png",
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize,
              (1...maxPNGBytes).contains(size),
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        // Also bound the read if the file grows after the size check.
        guard let data = try? file.read(upToCount: maxPNGBytes + 1),
              (1...maxPNGBytes).contains(data.count),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) == (UTType.png.identifier as CFString),
              CGImageSourceCreateImageAtIndex(source, 0, nil) != nil,
              NSImage(data: data) != nil else { return nil }
        return data
    }
}
