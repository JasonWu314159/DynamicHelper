// Pure Space classification and window-level regression tests; creates no real windows.
// xcrun swiftc -module-cache-path /tmp/dynamichelper-swift-module-cache DynamicHelper/global/WorkspaceWindowPolicy.swift Tests/WorkspaceWindowPolicy/main.swift -o /tmp/dh-workspace-test && /tmp/dh-workspace-test
import AppKit

func record(_ id: String, _ type: Int) -> [String: Any] {
    ["Display Identifier": id, "Current Space": ["type": type]]
}
func resolve(_ data: [[String: Any]], _ uuid: String?, primary: Bool = true,
             shared: Bool = false, single: Bool = false) -> WorkspaceSpaceKind {
    WorkspaceSpaceKind.resolve(displays: data, displayUUID: uuid,
                               isPrimaryDisplay: primary, sharedSpaces: shared, singleDisplay: single)
}

let two = [record("display-a", 0), record("display-b", 4)]
precondition(resolve(two, "DISPLAY-A") == .desktop)
precondition(resolve(two, "display-b", primary: false) == .fullScreen)
precondition(resolve(two, "unknown", primary: false) == .unknown)
precondition(resolve([record("Main", 4)], "display-a", single: true) == .fullScreen)
precondition(resolve([record("Main", 0)], "display-b", primary: false, shared: true) == .desktop)
precondition(resolve([record("Main", 4)], "display-b", primary: false) == .unknown)
precondition(resolve([record("display-a", 4)], "display-b", primary: false, shared: true) == .fullScreen)
precondition(resolve([record("display-a", 2)], "display-a") == .unknown)
precondition(resolve([], nil) == .unknown)
precondition(resolve([["Display Identifier": "display-a"]], "display-a") == .unknown)
let overlay = NSWindow.Level(rawValue: 200)
precondition(WorkspaceSpaceKind.desktop.level(fullScreenLevel: overlay) == .normal)
precondition(WorkspaceSpaceKind.fullScreen.level(fullScreenLevel: overlay) == overlay)
precondition(WorkspaceSpaceKind.unknown.level(fullScreenLevel: overlay) == .normal)
print("PASS: desktop/full-screen, separate/shared displays, Main fallback, unknown metadata, ordinary/overlay levels")
