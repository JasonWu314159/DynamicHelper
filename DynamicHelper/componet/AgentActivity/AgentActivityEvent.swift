import Foundation
import Darwin

struct AgentActivityProcess: Codable, Equatable {
    let pid: Int32
    let startedSeconds: UInt64
    let startedMicroseconds: UInt64

    init?(pid: Int32) {
        guard let info = Self.info(for: pid), info.pbi_status != SZOMB else { return nil }
        self.init(info)
    }

    private init(_ info: proc_bsdinfo) {
        pid = Int32(info.pbi_pid)
        startedSeconds = info.pbi_start_tvsec
        startedMicroseconds = info.pbi_start_tvusec
    }

    var isAlive: Bool {
        if let info = Self.info(for: pid) {
            return info.pbi_status != SZOMB && self == Self(info)
        }
        // A temporary failure to read process metadata is not proof of an exit.
        return pid > 1 && (kill(pid, 0) == 0 || errno == EPERM)
    }

    static func codexAncestor() -> Self? {
        var pid = getppid()
        var path = [CChar](repeating: 0, count: 4096)
        while let info = info(for: pid) {
            if proc_pidpath(pid, &path, UInt32(path.count)) > 0 {
                let name = URL(fileURLWithPath: String(cString: path)).lastPathComponent.lowercased()
                if name == "codex" || name == "codex-cli" ||
                    name == "codex-aarch64-apple-darwin" || name == "codex-x86_64-apple-darwin" {
                    return Self(info)
                }
            }
            let parent = Int32(info.pbi_ppid)
            guard parent != pid else { break }
            pid = parent
        }
        return nil
    }

    private static func info(for pid: Int32) -> proc_bsdinfo? {
        guard pid > 1 else { return nil }
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info
    }
}

enum AgentActivityState: String, Codable {
    case running, waiting, ended, interrupted

    var isActive: Bool {
        self == .running || self == .waiting
    }

    var isTerminal: Bool {
        self == .ended || self == .interrupted
    }

    var title: String {
        switch self {
        case .running: return "執行中"
        case .waiting: return "待核准"
        case .ended: return "已結束"
        case .interrupted: return "已中斷"
        }
    }
}

struct AgentActivityEvent: Codable, Equatable {
    struct TaskID: Codable, Hashable {
        let source: String
        let session: String
        let turn: String
    }

    static let retention: TimeInterval = 6 * 60 * 60
    static let untrackedActivityDuration: TimeInterval = 30 * 60
    static let endedDisplayDuration: TimeInterval = 4.2
    static let terminalDisplayDuration: TimeInterval = 12
    static let maximumBytes = 4096

    var version = 1
    let task: TaskID
    let state: AgentActivityState
    var recordedAt = Date()
    var summary: String?
    var icon: String?
    var owner: AgentActivityProcess?

    var displayUntil: Date {
        switch state {
        case .running, .waiting:
            return recordedAt.addingTimeInterval(owner == nil ? Self.untrackedActivityDuration : Self.retention)
        case .ended:
            return recordedAt.addingTimeInterval(Self.endedDisplayDuration)
        case .interrupted:
            return recordedAt.addingTimeInterval(Self.terminalDisplayDuration)
        }
    }

    var isValid: Bool {
        version == 1 && [task.source, task.session, task.turn].allSatisfy {
            !$0.isEmpty && $0.utf8.count <= 128 && !$0.unicodeScalars.contains {
                CharacterSet.controlCharacters.contains($0)
            }
        } && (summary?.utf8.count ?? 0) <= 1024 && (icon.map {
            !$0.isEmpty && $0.utf8.count <= 512 && !$0.unicodeScalars.contains {
                CharacterSet.controlCharacters.contains($0)
            }
        } ?? true) && (owner.map { $0.pid > 1 && $0.startedSeconds > 0 && $0.startedMicroseconds < 1_000_000 } ?? true)
    }

    static func currentEvents(_ events: [Self], at now: Date) -> [Self] {
        var latest: [TaskID: Self] = [:]
        var latestOwners: [TaskID: Self] = [:]
        for event in events {
            if event.state.isActive, event.owner != nil,
               latestOwners[event.task].map({ $0.recordedAt < event.recordedAt }) ?? true {
                latestOwners[event.task] = event
            }
            if let previous = latest[event.task] {
                // An interrupt can race with Stop, and a manual progress update can arrive late.
                if previous.state == .interrupted && event.state != .interrupted { continue }
                if previous.state.isTerminal && event.state.isActive { continue }
                if (previous.state == event.state || (previous.state.isActive && event.state.isActive)) &&
                    previous.recordedAt >= event.recordedAt { continue }
            }
            latest[event.task] = event
        }
        return latest.values.compactMap { event -> Self? in
            var event = event
            if event.state.isActive {
                event.owner = event.owner ?? latestOwners[event.task]?.owner
                if event.owner?.isAlive == false { return nil }
            }
            return event.displayUntil > now ? event : nil
        }.sorted {
            if $0.recordedAt != $1.recordedAt { return $0.recordedAt > $1.recordedAt }
            if $0.task.source != $1.task.source { return $0.task.source < $1.task.source }
            if $0.task.session != $1.task.session { return $0.task.session < $1.task.session }
            return $0.task.turn < $1.task.turn
        }
    }
}

struct AgentNotificationRequest: Codable, Equatable {
    static let lifetime: TimeInterval = 300
    static let filePrefix = "notification-"

    var version = 1
    var id = UUID()
    var recordedAt = Date()
    let source: String
    let title: String
    let message: String?
    var icon: String? = nil

    var expiresAt: Date { recordedAt.addingTimeInterval(Self.lifetime) }
    var filename: String { Self.filePrefix + id.uuidString + ".json" }

    var isValid: Bool {
        version == 1 && validText(source, limit: 128) && validText(title, limit: 512) &&
            (message.map { validText($0, limit: 2048) } ?? true) &&
            (icon.map { validText($0, limit: 512) } ?? true)
    }

    private func validText(_ text: String, limit: Int) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf8.count <= limit &&
            !text.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }
}

enum AgentActivityInbox {
    static var url: URL {
        if let path = ProcessInfo.processInfo.environment["DYNAMICHELPER_AGENT_INBOX"], path.hasPrefix("/") {
            return URL(fileURLWithPath: path, isDirectory: true)
        }
        return URL.applicationSupportDirectory
            .appending(path: "DynamicHelper/AgentActivity", directoryHint: .isDirectory)
    }

    static func prepare(_ folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let attributes = try FileManager.default.attributesOfItem(atPath: folder.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == getuid(),
              let permissions = attributes[.posixPermissions] as? NSNumber,
              permissions.intValue & 0o077 == 0 else {
            throw CocoaError(.fileWriteNoPermission)
        }
    }

    static func publish(_ event: AgentActivityEvent) throws {
        guard event.isValid else { throw CocoaError(.fileWriteInvalidFileName) }
        try write(event, filename: UUID().uuidString + ".json")
    }

    static func publish(_ notification: AgentNotificationRequest) throws {
        guard notification.isValid else { throw CocoaError(.fileWriteInvalidFileName) }
        try write(notification, filename: notification.filename)
    }

    private static func write<T: Encodable>(_ record: T, filename: String) throws {
        let data = try JSONEncoder().encode(record)
        guard data.count <= AgentActivityEvent.maximumBytes else { throw CocoaError(.fileWriteUnknown) }
        let folder = url
        try prepare(folder)
        try data.write(to: folder.appending(path: filename), options: .atomic)
    }
}
