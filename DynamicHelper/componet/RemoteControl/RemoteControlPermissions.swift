//
// RemoteControlPermissions.swift
// DynamicHelper
//
// Centralizes public macOS input permission checks and explicit user requests.
// No permission requests are made by background discovery or boundary monitors.
//

import AppKit
import CoreGraphics

struct RemoteControlPermissions: Equatable {
    let canPost: Bool
    let canListen: Bool

    static var usesNewPrivacyModel: Bool {
        if #available(macOS 27.3, *) { return true }
        return false
    }

    static var controlPermissionName: String {
        usesNewPrivacyModel
            ? "System & App Protection Override（系統與 App 保護覆寫）"
            : "輔助使用（Accessibility）"
    }

    static func current() -> Self {
        Self(canPost: CGPreflightPostEventAccess(),
             canListen: CGPreflightListenEventAccess())
    }

    // Active/consuming CGEvent taps require PostEvent. AXIsProcessTrusted()
    // no longer describes this privilege under macOS 27.3's privacy model.
    static func requestControl() {
        guard !CGPreflightPostEventAccess() else { return }
        _ = CGRequestPostEventAccess()
    }

    static func requestMonitoring() {
        guard !CGPreflightListenEventAccess() else { return }
        _ = CGRequestListenEventAccess()
    }

    @discardableResult
    static func openSystemSettings() -> Bool {
        // Deep links to the old Accessibility pane are not reliable on 27.3.
        guard let url = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: "com.apple.systempreferences"
        ) else { return false }
        return NSWorkspace.shared.open(url)
    }
}
