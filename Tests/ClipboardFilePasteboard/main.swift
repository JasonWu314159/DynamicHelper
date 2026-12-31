import AppKit
import Foundation

let folder = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: folder) }

let board = NSPasteboard(name: NSPasteboard.Name(UUID().uuidString))
defer { board.releaseGlobally() }
let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2,
                              bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                              isPlanar: false, colorSpaceName: .deviceRGB,
                              bytesPerRow: 0, bitsPerPixel: 0)!
let blue = NSColor(deviceRed: 0, green: 0, blue: 1, alpha: 1)
for y in 0..<2 {
    for x in 0..<2 { bitmap.setColor(blue, atX: x, y: y) }
}
let png = bitmap.representation(using: .png, properties: [:])!
let valid = folder.appendingPathComponent("截圖 test.PNG")
try png.write(to: valid)
let text = folder.appendingPathComponent("notes.txt")
try Data("text".utf8).write(to: text)
let directory = folder.appendingPathComponent("folder.png", isDirectory: true)
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
let corrupt = folder.appendingPathComponent("corrupt.png")
try png.prefix(24).write(to: corrupt)
let disguised = folder.appendingPathComponent("disguised.png")
try bitmap.tiffRepresentation!.write(to: disguised)
let large = folder.appendingPathComponent("large.png")
try png.write(to: large)
let largeFile = try FileHandle(forWritingTo: large)
try largeFile.truncate(atOffset: 32 * 1024 * 1024 + 1)
try largeFile.close()
let limit = folder.appendingPathComponent("limit.png")
try png.write(to: limit)
let limitFile = try FileHandle(forWritingTo: limit)
try limitFile.truncate(atOffset: 32 * 1024 * 1024)
try limitFile.close()
let limitPNG = try Data(contentsOf: limit)

func verify(_ urls: [URL], expectedPNG: Data? = nil) {
    board.clearContents()
    precondition(ClipboardFilePasteboard(urls).write(to: board), "Could not write \(urls)")
    let readBack = board.readObjects(forClasses: [NSURL.self],
                                     options: [.urlReadingFileURLsOnly: true]) as? [URL]
    precondition(readBack?.map(\.path) == urls.map(\.path), "File URLs must round-trip")
    precondition(board.data(forType: .png) == expectedPNG, "Unexpected PNG data for \(urls)")
    if expectedPNG != nil {
        precondition(board.pasteboardItems?.count == 1)
        precondition(board.pasteboardItems?.first?.types.contains(.fileURL) == true)
        precondition(board.pasteboardItems?.first?.types.contains(.png) == true)
        precondition(NSImage(pasteboard: board) != nil)
    }
}

verify([valid], expectedPNG: png)
verify([limit], expectedPNG: limitPNG)
verify([valid, text])
for url in [text, directory, corrupt, disguised, large] { verify([url]) }
print("PNG data and file URLs round-trip together; multiple files, folders, oversized and invalid PNGs remain file URLs.")
