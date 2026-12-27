// SmartAssistantWindow.swift
// Independent result window and cancellable, in-memory generation session.
// Closing the window releases the selected input, result and active request.

import SwiftUI
import AppKit

@MainActor
private final class SmartAssistantRun: ObservableObject {
    let suggestion: SmartAssistantSuggestion
    @Published private(set) var activeAction: SmartAssistantSuggestion.Action
    @Published private(set) var result: String? = nil
    @Published private(set) var error: String? = nil
    @Published private(set) var isRunning = false
    private var task: Task<Void, Never>?
    private var requestID = UUID()

    init(suggestion: SmartAssistantSuggestion) {
        self.suggestion = suggestion
        activeAction = suggestion.primaryAction
    }

    func start(_ action: SmartAssistantSuggestion.Action) {
        cancel()
        activeAction = action
        result = nil
        error = nil
        switch SmartAssistantLocalModel.availability {
        case .unavailable(let reason):
            error = reason
            return
        case .available: break
        }
        let id = UUID()
        requestID = id
        isRunning = true
        let input = suggestion
        task = Task { [weak self] in
            do {
                let text = try await SmartAssistantLocalModel.generate(input, action: action)
                guard !Task.isCancelled, let self, self.requestID == id else { return }
                self.result = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if self.result?.isEmpty == true { self.error = "模型沒有回傳內容，請重試。"; self.result = nil }
                self.isRunning = false
                self.task = nil
            } catch {
                guard !Task.isCancelled, let self, self.requestID == id else { return }
                self.error = "無法完成本機分析：\(error.localizedDescription)"
                self.isRunning = false
                self.task = nil
            }
        }
    }

    func cancel() {
        requestID = UUID()
        task?.cancel()
        task = nil
        isRunning = false
    }
}

@MainActor
final class SmartAssistantWindow: NSWindowController, NSWindowDelegate {
    private static var current: SmartAssistantWindow?
    private let run: SmartAssistantRun

    private init(suggestion: SmartAssistantSuggestion) {
        let run = SmartAssistantRun(suggestion: suggestion)
        self.run = run
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 530, height: 460),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.title = "Smart Assistant"
        window.minSize = NSSize(width: 400, height: 340)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: SmartAssistantResultView(run: run))
        super.init(window: window)
        window.delegate = self
        window.center()
        WorkspaceWindowPolicy.shared.register(window)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    static func present(_ suggestion: SmartAssistantSuggestion, startImmediately: Bool = SmartAssistantPreferences.analyzeOnOpen) {
        current?.close()
        let controller = SmartAssistantWindow(suggestion: suggestion)
        current = controller
        controller.showWindow(nil)
        NSApp.activate()
        controller.window?.makeKeyAndOrderFront(nil)
        if startImmediately { controller.run.start(suggestion.primaryAction) }
    }

    static func dismiss() { current?.close() }

    func windowWillClose(_ notification: Notification) {
        run.cancel()
        if Self.current === self { Self.current = nil }
    }
}

private struct SmartAssistantResultView: View {
    @ObservedObject var run: SmartAssistantRun
    @State private var copied = false
    @AppStorage(SmartAssistantPreferences.preview) private var showPreview = true

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack(spacing: 10) {
                Image(systemName: "sparkles")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(.purple)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Smart Assistant").font(.headline)
                    Text("Apple Intelligence · 僅在本機處理").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if run.isRunning {
                    Button("取消") { run.cancel() }
                }
            }
            HStack {
                Label(run.suggestion.kind.title, systemImage: run.suggestion.kind.icon).font(.caption.weight(.semibold))
                Spacer()
                if run.suggestion.isTruncated { Text("僅分析前 \(run.suggestion.text.count) 字元").font(.caption).foregroundStyle(.secondary) }
            }
            if showPreview {
            ScrollView {
                Text(run.suggestion.text)
                    .font(.system(.caption, design: run.suggestion.kind == .code || run.suggestion.kind == .error ? .monospaced : .default))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(9)
            }
            .frame(height: 67)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
            }
            HStack(spacing: 7) {
                ForEach(run.suggestion.actions) { action in
                    Button {
                        copied = false
                        run.start(action)
                    } label: {
                        Text(action.title).font(.system(size: 12, weight: .medium))
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(run.activeAction == action ? Color.purple.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    }
                    .buttonStyle(.plain)
                    .disabled(run.isRunning)
                }
                Spacer()
            }
            Divider()
            if run.isRunning {
                VStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("正在本機分析…").font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = run.error {
                VStack(alignment: .leading, spacing: 8) {
                    Label("目前無法分析", systemImage: "info.circle").font(.headline)
                    Text(error).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    Button("重試") { run.start(run.activeAction) }
                }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if let result = run.result {
                ScrollView {
                    Text(result)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text("選擇一個功能開始分析").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            HStack {
                Text("AI 回覆可能有誤，請自行驗證。").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button {
                    guard let result = run.result else { return }
                    let board = NSPasteboard.general
                    board.clearContents()
                    copied = board.setString(result, forType: .string)
                } label: {
                    Label(copied ? "已複製" : "複製結果", systemImage: copied ? "checkmark" : "doc.on.doc")
                }.disabled(run.result == nil)
            }
        }
        .padding(20)
        .frame(minWidth: 360, minHeight: 300)
    }
}
