// Converts changes in notification storage into read requests; does not open or parse notifications.
import Foundation
import CoreServices

final class IslandNotificationFileWatcher {
    private let databaseRoot: String
    private let remoteRoot: String
    private var stream: FSEventStreamRef?
    private var callback: ((Bool) -> Void)?
    private var observesLocal = false
    private var observesRemote = false
    var isRunning: Bool { stream != nil }

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        databaseRoot = home.appendingPathComponent("Library/Group Containers/group.com.apple.usernoted/db2").resolvingSymlinksInPath().path
        remoteRoot = home.appendingPathComponent("Library/Group Containers/group.com.apple.UserNotifications/Library/UserNotifications").resolvingSymlinksInPath().path
    }

    // Main-queue lifecycle. False means at least one requested root is unavailable.
    @discardableResult
    func start(local: Bool, remote: Bool, onChange: @escaping (Bool) -> Void) -> Bool {
        stop()
        let manager = FileManager.default
        observesLocal = local && manager.isReadableFile(atPath: databaseRoot)
        observesRemote = remote && manager.isReadableFile(atPath: remoteRoot)
        let paths = [observesLocal ? databaseRoot : nil, observesRemote ? remoteRoot : nil].compactMap { $0 }
        guard !paths.isEmpty else { return false }

        callback = onChange
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes |
                                             kFSEventStreamCreateFlagFileEvents |
                                             kFSEventStreamCreateFlagNoDefer |
                                             kFSEventStreamCreateFlagWatchRoot)
        guard let newStream = FSEventStreamCreate(nil, { _, info, count, rawPaths, eventFlags, _ in
            guard let info else { return }
            let owner = Unmanaged<IslandNotificationFileWatcher>.fromOpaque(info).takeUnretainedValue()
            let paths = unsafeBitCast(rawPaths, to: NSArray.self) as? [String] ?? []
            owner.receive(paths: paths, flags: Array(UnsafeBufferPointer(start: eventFlags, count: count)))
        }, &context, paths as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.1, flags) else {
            callback = nil
            return false
        }
        stream = newStream
        FSEventStreamSetDispatchQueue(newStream, .main)
        guard FSEventStreamStart(newStream) else {
            stop()
            return false
        }
        return (!local || observesLocal) && (!remote || observesRemote)
    }

    func stop() {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
        callback = nil
    }

    deinit { stop() }

    // A pure classifier also allows regression tests without access to FSEvents.
    static func classify(path: String, flag: FSEventStreamEventFlags,
                         localRoot: String?, remoteRoot: String?) -> (changed: Bool, restart: Bool) {
        let lost = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs |
                                          kFSEventStreamEventFlagUserDropped |
                                          kFSEventStreamEventFlagKernelDropped |
                                          kFSEventStreamEventFlagEventIdsWrapped)
        let restart = flag & FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged) != 0
        if restart || flag & lost != 0 { return (true, restart) }
        if let localRoot, [localRoot, localRoot + "/db", localRoot + "/db-wal", localRoot + "/db-journal"].contains(path) {
            return (true, false)
        }
        if let remoteRoot, path == remoteRoot || path.hasPrefix(remoteRoot + "/") {
            let dirChange = flag & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir) != 0
            if dirChange || path == remoteRoot || URL(fileURLWithPath: path).lastPathComponent == "DeliveredNotifications.plist" {
                return (true, false)
            }
        }
        return (false, false)
    }

    private func receive(paths: [String], flags: [FSEventStreamEventFlags]) {
        var changed = false
        var restart = false
        for (path, flag) in zip(paths, flags) {
            let event = Self.classify(path: path, flag: flag,
                                      localRoot: observesLocal ? databaseRoot : nil,
                                      remoteRoot: observesRemote ? remoteRoot : nil)
            changed = changed || event.changed
            restart = restart || event.restart
        }
        if changed { callback?(restart) }
    }
}
