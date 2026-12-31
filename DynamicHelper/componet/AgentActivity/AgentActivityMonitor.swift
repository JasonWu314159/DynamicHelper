import Combine
import Foundation

@MainActor
final class AgentActivityMonitor: ObservableObject {
    static let shared = AgentActivityMonitor()
    @Published private(set) var events: [AgentActivityEvent] = []
    @Published private(set) var pendingNotifications: [AgentNotificationRequest] = []

    private let folder: URL
    private var watcher: DispatchSourceFileSystemObject?
    private var deadline: DispatchWorkItem?

    init(folder: URL = AgentActivityInbox.url) {
        self.folder = folder
    }

    func start() {
        guard watcher == nil else { return }
        do {
            try AgentActivityInbox.prepare(folder)
            let fd = open(folder.path, O_EVTONLY | O_CLOEXEC)
            if fd >= 0 {
                let source = DispatchSource.makeFileSystemObjectSource(
                    fileDescriptor: fd, eventMask: [.write, .delete, .rename, .revoke], queue: .main
                )
                source.setEventHandler { [weak self] in
                    guard let self, let source = self.watcher else { return }
                    if !source.data.intersection([.delete, .rename, .revoke]).isEmpty {
                        self.watcher?.cancel()
                        self.watcher = nil
                        self.retry()
                    } else {
                        self.reload()
                    }
                }
                source.setCancelHandler { close(fd) }
                watcher = source
                source.resume()
                reload()
                return
            }
        } catch {
            // The inbox may be temporarily unavailable during login or a move.
        }
        retry()
    }

    func stop() {
        watcher?.cancel()
        watcher = nil
        deadline?.cancel()
        deadline = nil
    }

    func takeNotifications(at now: Date = Date()) -> [AgentNotificationRequest] {
        let pending = pendingNotifications
        guard !pending.isEmpty else { return [] }
        pendingNotifications = []
        return pending.filter { request in
            // Claim the file once, including if another instance is running.
            do {
                try FileManager.default.removeItem(at: folder.appending(path: request.filename))
                return request.expiresAt > now
            } catch {
                return false
            }
        }
    }

    private func retry() {
        if !events.isEmpty { events = [] }
        if !pendingNotifications.isEmpty { pendingNotifications = [] }
        schedule(after: 5) { [weak self] in self?.start() }
    }

    private func reload() {
        let now = Date()
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles
        )) ?? []
        let cutoff = now.addingTimeInterval(-AgentActivityEvent.retention)
        let decoder = JSONDecoder()
        var input: [AgentActivityEvent] = []
        var requests: [AgentNotificationRequest] = []
        for file in files {
            guard file.pathExtension == "json" else { continue }
            let name = file.deletingPathExtension().lastPathComponent
            let isRequest = name.hasPrefix(AgentNotificationRequest.filePrefix)
            let id = isRequest ? String(name.dropFirst(AgentNotificationRequest.filePrefix.count)) : name
            guard UUID(uuidString: id) != nil,
                  let properties = try? file.resourceValues(forKeys: keys),
                  properties.isRegularFile == true,
                  let modified = properties.contentModificationDate else { continue }
            let fileCutoff = isRequest ? now.addingTimeInterval(-AgentNotificationRequest.lifetime) : cutoff
            if modified <= fileCutoff {
                try? FileManager.default.removeItem(at: file)
                continue
            }
            guard let size = properties.fileSize, size <= AgentActivityEvent.maximumBytes,
                  let data = try? Data(contentsOf: file) else { continue }
            if isRequest {
                guard let request = try? decoder.decode(AgentNotificationRequest.self, from: data),
                      request.filename == file.lastPathComponent, request.isValid,
                      request.expiresAt > now, request.recordedAt <= now.addingTimeInterval(5)
                else {
                    try? FileManager.default.removeItem(at: file)
                    continue
                }
                requests.append(request)
            } else if let event = try? decoder.decode(AgentActivityEvent.self, from: data),
                      event.isValid, event.recordedAt > cutoff, event.recordedAt <= now.addingTimeInterval(5) {
                input.append(event)
            }
        }
        requests.sort {
            $0.recordedAt == $1.recordedAt ? $0.filename < $1.filename : $0.recordedAt < $1.recordedAt
        }
        if requests != pendingNotifications { pendingNotifications = requests }
        let current = AgentActivityEvent.currentEvents(input, at: now)
        if current != events { events = current }
        // Keep terminal records until retention expires to prevent late updates reviving a task.
        var deadlines = current.map(\.displayUntil) + input.map {
            $0.recordedAt.addingTimeInterval(AgentActivityEvent.retention)
        } + requests.map(\.expiresAt)
        if current.contains(where: { $0.state.isActive && $0.owner != nil }) {
            deadlines.append(now.addingTimeInterval(5))
        }
        deadline?.cancel()
        if let next = deadlines.min() {
            schedule(after: next.timeIntervalSince(now)) { [weak self] in self?.reload() }
        }
    }

    private func schedule(after delay: TimeInterval, action: @escaping @MainActor () -> Void) {
        deadline?.cancel()
        let work = DispatchWorkItem { action() }
        deadline = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.25, delay), execute: work)
    }
}
