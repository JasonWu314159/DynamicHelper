import Foundation

enum AgentActivityCLI {
    private struct CodexHook: Decodable {
        let session_id: String
        let turn_id: String
        let hook_event_name: String
    }

    static func run(_ arguments: [String]) -> Int32? {
        switch arguments.first {
        case "codex-hook":
            receiveHook()
            // Empty JSON leaves Codex's lifecycle and decisions alone.
            print("{}")
            return 0
        case "codex-hooks":
            if arguments.count == 1 {
                do {
                    let executable = URL(fileURLWithPath: CommandLine.arguments[0])
                    try print(codexHookConfiguration(executable: executable))
                    return 0
                } catch {
                    return fail(error.localizedDescription)
                }
            }
            return fail("Usage: DynamicHelper codex-hooks")
        case "task":
            if arguments == ["task", "--help"] {
                print(taskUsage)
                return 0
            }
            return updateTask(arguments)
        case "notification":
            if arguments == ["notification", "--help"] {
                print(notificationUsage)
                return 0
            }
            return sendNotification(arguments)
        default:
            return nil
        }
    }

    private static let taskUsage = """
        Usage:
          DynamicHelper task update SOURCE SESSION TURN running|waiting|ended|interrupted [SUMMARY] [--icon APP_OR_IMAGE_OR_BUNDLE_ID] [--pid AGENT_PID]
          DynamicHelper task request SOURCE SESSION TURN [SUMMARY] [--icon APP_OR_IMAGE_OR_BUNDLE_ID] [--pid AGENT_PID]
        """
    private static let notificationUsage = "Usage: DynamicHelper notification send SOURCE TITLE [MESSAGE] [--icon APP_OR_IMAGE_OR_BUNDLE_ID]"

    private static func extractOptions(_ args: [String], allowPID: Bool = false)
        -> (positional: [String], icon: String?, pid: Int32?)? {
        var positional: [String] = []
        var icon: String?
        var pid: Int32?
        var i = 0
        while i < args.count {
            if args[i] == "--icon" {
                guard i + 1 < args.count else { return nil }
                icon = args[i + 1]
                i += 2
            } else if allowPID && args[i] == "--pid" {
                guard pid == nil, i + 1 < args.count, let value = Int32(args[i + 1]), value > 1 else { return nil }
                pid = value
                i += 2
            } else {
                positional.append(args[i])
                i += 1
            }
        }
        return (positional, icon, pid)
    }

    private static func sendNotification(_ rawArgs: [String]) -> Int32 {
        guard let parsed = extractOptions(rawArgs) else { return fail(notificationUsage) }
        let args = parsed.positional
        guard (4...5).contains(args.count), args[1] == "send" else { return fail(notificationUsage) }
        let request = AgentNotificationRequest(source: args[2], title: args[3],
                                               message: args.count == 5 ? args[4] : nil,
                                               icon: parsed.icon)
        guard request.isValid else {
            return fail("Use nonempty, single-line fields. Maximum UTF-8 sizes: source 128, title 512, message 2048 bytes.")
        }
        do {
            try AgentActivityInbox.publish(request)
            return 0
        } catch {
            return fail("Could not send agent notification: \(error.localizedDescription)")
        }
    }

    private static func updateTask(_ rawArgs: [String]) -> Int32 {
        guard let parsed = extractOptions(rawArgs, allowPID: true) else { return fail(taskUsage) }
        let args = parsed.positional
        guard args.count >= 2 else { return fail(taskUsage) }

        let source: String
        let session: String
        let turn: String
        let state: AgentActivityState
        let summary: String?

        if args[1] == "request" {
            guard (5...6).contains(args.count) else { return fail(taskUsage) }
            source = args[2]
            session = args[3]
            turn = args[4]
            state = .waiting
            summary = args.count == 6 ? String(args[5].prefix(100)) : nil
        } else if args[1] == "update" {
            guard (6...7).contains(args.count),
                  let parsedState = AgentActivityState(rawValue: args[5]) else { return fail(taskUsage) }
            source = args[2]
            session = args[3]
            turn = args[4]
            state = parsedState
            summary = args.count == 7 ? String(args[6].prefix(100)) : nil
        } else {
            return fail(taskUsage)
        }

        let task = AgentActivityEvent.TaskID(source: source, session: session, turn: turn)
        var event = AgentActivityEvent(task: task, state: state, summary: summary, icon: parsed.icon)
        if state.isActive, let pid = parsed.pid {
            guard let owner = AgentActivityProcess(pid: pid) else {
                return fail("Could not track agent process \(pid). Supply the PID of the running agent.")
            }
            event.owner = owner
        }
        do {
            try AgentActivityInbox.publish(event)
            return 0
        } catch {
            return fail("Could not publish agent activity: \(error.localizedDescription)")
        }
    }

    private static func receiveHook() {
        let input = FileHandle.standardInput.readDataToEndOfFile()
        guard let hook = try? JSONDecoder().decode(CodexHook.self, from: input) else { return }
        let state: AgentActivityState
        switch hook.hook_event_name {
        case "UserPromptSubmit": state = .running
        case "PermissionRequest", "ApprovalRequest": state = .waiting
        case "Stop": state = .ended
        case "Interrupt": state = .interrupted
        default: return
        }
        let task = AgentActivityEvent.TaskID(source: "Codex", session: hook.session_id, turn: hook.turn_id)
        // Hook payloads include conversation text. Only the identifiers and status reach the inbox.
        let owner = state.isActive ? AgentActivityProcess.codexAncestor() : nil
        try? AgentActivityInbox.publish(.init(task: task, state: state, owner: owner))
    }

    static func shellCommand(executable: URL) -> String {
        "'" + executable.standardizedFileURL.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func codexHookConfiguration(executable: URL) throws -> String {
        let command = "\(shellCommand(executable: executable)) codex-hook"
        let hooks = Dictionary(uniqueKeysWithValues: ["UserPromptSubmit", "Stop", "Interrupt"].map {
            ($0, [["hooks": [["type": "command", "command": command, "timeout": 3]]]])
        })
        let data = try JSONSerialization.data(withJSONObject: ["hooks": hooks], options: [.prettyPrinted, .sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    private static func fail(_ message: String) -> Int32 {
        FileHandle.standardError.write(Data((message + "\n").utf8))
        return 1
    }
}
