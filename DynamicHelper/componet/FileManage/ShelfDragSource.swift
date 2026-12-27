// Uses the native file-URL pasteboard and keeps the source alive until AppKit
// finishes the cross-process drag (including cancellation).
import AppKit
import SwiftUI
import Combine

final class ShelfDragSession: ObservableObject {
    static let shared = ShelfDragSession()
    @Published private(set) var isDragging = false
    private var retainedSource: AnyObject?
    private var startedAt: TimeInterval = 0

    func begin(source: AnyObject) -> Bool {
        guard !isDragging, !IslandTypeManager.shared.isTypeChanging else { return false }
        retainedSource = source
        startedAt = ProcessInfo.processInfo.systemUptime
        isDragging = true
        print("[DH-SHELF-DRAG] native file URL session started")
        return true
    }

    func end(operation: NSDragOperation) {
        let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
        print("[DH-SHELF-DRAG] session ended after \(String(format: "%.2f", elapsed))s operation=\(operation.rawValue)")
        retainedSource = nil
        isDragging = false
    }
}

struct ShelfDragSource: NSViewRepresentable {
    let file: FileStorage.FileEntry
    let onClick: (NSEvent.ModifierFlags) -> Void
    let onStart: () -> Void
    let onFinish: (FileStorage.FileEntry, Bool, NSDragOperation) -> Void
    let onRemove: () -> Void

    func makeNSView(context: Context) -> SourceView { SourceView() }

    func updateNSView(_ view: SourceView, context: Context) {
        view.file = file
        view.onClick = onClick
        view.onStart = onStart
        view.onFinish = onFinish
        view.onRemove = onRemove
    }

    final class SourceView: NSView, NSDraggingSource {
        var file: FileStorage.FileEntry?
        var onClick: ((NSEvent.ModifierFlags) -> Void)?
        var onStart: (() -> Void)?
        var onFinish: ((FileStorage.FileEntry, Bool, NSDragOperation) -> Void)?
        var onRemove: (() -> Void)?
        private var mouseDownPoint: NSPoint?
        private var draggedFile: FileStorage.FileEntry?
        private var removeAfterDrop = false
        private var finishHandler: ((FileStorage.FileEntry, Bool, NSDragOperation) -> Void)?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            if event.modifierFlags.contains(.control) {
                rightMouseDown(with: event)
                return
            }
            mouseDownPoint = event.locationInWindow
        }

        override func mouseUp(with event: NSEvent) {
            guard mouseDownPoint != nil else { return }
            mouseDownPoint = nil
            if bounds.contains(convert(event.locationInWindow, from: nil)) {
                onClick?(event.modifierFlags)
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = mouseDownPoint, let file,
                  hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y) >= 4,
                  ShelfDragSession.shared.begin(source: self) else { return }
            mouseDownPoint = nil
            draggedFile = file
            removeAfterDrop = event.modifierFlags.contains(.command)
            finishHandler = onFinish
            onStart?()

            // NSURL writes the existing file URL directly. No promised copy,
            // raw ZIP payload, synchronous metadata read or provider callback.
            let item = NSDraggingItem(pasteboardWriter: file.RealUrl as NSURL)
            let point = convert(event.locationInWindow, from: nil)
            let size = NSSize(width: 50, height: 50)
            item.setDraggingFrame(NSRect(x: point.x - size.width / 2,
                                        y: point.y - size.height / 2,
                                        width: size.width, height: size.height),
                                  contents: file.icon)
            let session = beginDraggingSession(with: [item], event: event, source: self)
            session.animatesToStartingPositionsOnCancelOrFail = true
            session.draggingFormation = .none
        }

        func draggingSession(_ session: NSDraggingSession,
                             sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            // Copy-only, even with Command: removing a shelf entry must never
            // move or delete the original file on disk.
            .copy
        }

        func ignoreModifierKeys(for session: NSDraggingSession) -> Bool { true }

        func draggingSession(_ session: NSDraggingSession, movedTo screenPoint: NSPoint) {
            // AppKit already supplies the point. Keep shelf/AirDrop hover
            // feedback without querying the WindowServer during handoff.
            let screen = ScreenMonitor.getNowScreen()
            let width = IslandTypeManager.shared.getNowWindowSize().width
            let point = CGPoint(x: screenPoint.x - screen.frame.midX + width / 2,
                                y: screen.frame.maxY - screenPoint.y - IslandTypeManager.windowTopInset)
            ViewSpace.AirDrop.checkHovering(point)
            ViewSpace.FileDrop.checkHovering(point)
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint,
                             operation: NSDragOperation) {
            let file = draggedFile
            let remove = removeAfterDrop
            let finish = finishHandler
            draggedFile = nil
            finishHandler = nil
            // Let the native drag callback return before mutating the shelf or
            // resizing its source window.
            DispatchQueue.main.async {
                if let file { finish?(file, remove, operation) }
                ShelfDragSession.shared.end(operation: operation)
            }
        }

        override func rightMouseDown(with event: NSEvent) {
            mouseDownPoint = nil
            let menu = NSMenu()
            for (title, action) in [
                ("打開", #selector(openFile)),
                ("顯示於Finder", #selector(revealFile))
            ] {
                let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
                item.target = self
                menu.addItem(item)
            }
            menu.addItem(.separator())
            let remove = NSMenuItem(title: "移除", action: #selector(removeFile), keyEquivalent: "")
            remove.target = self
            menu.addItem(remove)
            NSMenu.popUpContextMenu(menu, with: event, for: self)
        }

        @objc private func openFile() {
            if let file { NSWorkspace.shared.open(file.RealUrl) }
        }
        @objc private func revealFile() {
            if let file { NSWorkspace.shared.activateFileViewerSelecting([file.RealUrl]) }
        }
        @objc private func removeFile() { onRemove?() }
    }
}
