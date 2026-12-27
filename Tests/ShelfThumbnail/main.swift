import Foundation

let cases: [(URL, Bool)] = [
    (URL(fileURLWithPath: "/tmp/DynamicHelper-5.2.1.zip"), false),
    (URL(fileURLWithPath: "/tmp/archive.ZIP"), false),
    (URL(fileURLWithPath: "/tmp/archive.tar.gz"), false),
    (URL(fileURLWithPath: "/tmp/archive.7z"), false),
    (URL(fileURLWithPath: "/tmp/folder", isDirectory: true), false),
    (URL(fileURLWithPath: "/tmp/image.png"), true),
    (URL(fileURLWithPath: "/tmp/document.pdf"), true)
]
for (url, expected) in cases {
    guard ShelfThumbnailPolicy.shouldRequestThumbnail(url) == expected else {
        print("FAIL: \(url.lastPathComponent)")
        exit(1)
    }
}
print("Shelf thumbnail policy tests passed (\(cases.count) cases)")
