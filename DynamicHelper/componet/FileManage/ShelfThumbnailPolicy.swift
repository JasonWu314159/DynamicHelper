// Avoid launching Quick Look for archive containers, even when the local
// LaunchServices database does not report the expected UTType conformance.
import Foundation
import UniformTypeIdentifiers

enum ShelfThumbnailPolicy {
    private static let archiveExtensions: Set<String> = [
        "zip", "7z", "rar", "tar", "gz", "bz2", "xz", "tgz", "tbz",
        "tbz2", "txz", "zst", "xip", "dmg", "iso"
    ]

    static func isArchive(_ url: URL) -> Bool {
        archiveExtensions.contains(url.pathExtension.lowercased()) ||
            UTType(filenameExtension: url.pathExtension)?.conforms(to: .archive) == true
    }

    static func shouldRequestThumbnail(_ url: URL) -> Bool {
        !url.hasDirectoryPath && !isArchive(url)
    }
}
