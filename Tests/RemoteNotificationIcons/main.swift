// Synthetic local placeholder cache; no personal notification data is read.
import Foundation
import AppKit
import ImageIO
import UniformTypeIdentifiers

let fm = FileManager.default
let home = fm.temporaryDirectory.appendingPathComponent("DHRemoteIconTests-\(UUID())", isDirectory: true)
defer { try? fm.removeItem(at: home) }

func expect(_ condition: @autoclosure () -> Bool, _ description: String) {
    guard condition() else { print("FAIL: " + description); exit(1) }
}

let cache = home.appendingPathComponent("Library/Daemon Containers/\(UUID())/Data/Library/Caches/Placeholders-v2.noindex")
func makeStub(_ name: String, id: String, icon: Bool) throws {
    let bundle = cache.appendingPathComponent(name + ".app")
    try fm.createDirectory(at: bundle, withIntermediateDirectories: true)
    let info = ["CFBundleIdentifier": id, "CFBundleIconFiles": ["AppIcon"]] as [String: Any]
    let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try plist.write(to: bundle.appendingPathComponent("Info.plist"))
    if icon {
        let context = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(red: 0.1, green: 0.5, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let dest = CGImageDestinationCreateWithURL(bundle.appendingPathComponent("AppIcon@2x.png") as CFURL,
                                                   UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, context.makeImage()!, nil)
        expect(CGImageDestinationFinalize(dest), "test image encode")
    }
}

try makeStub("Example", id: "ABCDEFGHIJ.com.example.one", icon: true)
try makeStub("Other", id: "com.example.unrequested", icon: true)
try makeStub("Missing", id: "com.example.missing", icon: false)

let result = IslandRemoteIconScanner.scan(home: home, identifiers: ["com.example.one", "com.example.missing"])
expect(result.caches == 1, "find only known placeholder cache")
expect(result.matched == 2, "match exact requested IDs and normalized team prefix")
expect(result.icons.count == 1 && result.icons["com.example.one"]?.width == 64, "decode actual icon")
expect(result.icons["com.example.unrequested"] == nil, "do not collect unrelated apps")
expect(result.icons["com.example.missing"] == nil, "missing icon falls back")
let absent = IslandRemoteIconScanner.scan(home: home.appendingPathComponent("absent"), identifiers: ["com.example.one"])
expect(absent.icons.isEmpty && absent.caches == 0, "missing directory fails open")
expect(IslandRemoteIconScanner.readRegisteredPlaceholder(cache.appendingPathComponent("Example.app"))?.width == 64,
       "decode the registered placeholder's actual icon")
expect(IslandRemoteIconScanner.readRegisteredPlaceholder(cache.appendingPathComponent("Missing.app")) == nil,
       "registered placeholder with no image falls back")
expect(IslandRemoteIconScanner.readRegisteredPlaceholder(cache.appendingPathComponent("Example.app/Info.plist")) == nil,
       "registered lookup accepts only app bundles")
let minimal = cache.appendingPathComponent("Minimal.app/Resources")
try fm.createDirectory(at: minimal, withIntermediateDirectories: true)
try fm.copyItem(at: cache.appendingPathComponent("Example.app/AppIcon@2x.png"),
                to: minimal.appendingPathComponent("icon-128.png"))
expect(IslandRemoteIconScanner.readRegisteredPlaceholder(minimal.deletingLastPathComponent())?.width == 64,
       "registered minimal placeholder without plist can decode a named icon in Resources")
print("PASS: synthetic remote icon cache, exact matching, actual PNG, registered/minimal placeholder, missing icon and missing cache")
