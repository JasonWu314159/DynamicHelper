// SmartAssistantCard.swift
// The only existing clipboard integration point. Remove this view and the settings link
// to detach the entire SmartAssistant folder from the rest of DynamicHelper.

import SwiftUI
import AppKit

struct SmartAssistantCard: View {
    @ObservedObject private var clipboard = ClipboardManager.shared
    @AppStorage(SmartAssistantPreferences.enabled) private var enabled = true
    @AppStorage(SmartAssistantPreferences.mode) private var mode = SmartAssistantMode.automatic.rawValue
    @AppStorage(SmartAssistantPreferences.clipboard) private var clipboardEnabled = true
    @AppStorage(SmartAssistantPreferences.diagnostics) private var diagnosticsEnabled = true
    @AppStorage(SmartAssistantPreferences.commands) private var commandsEnabled = true
    @AppStorage(SmartAssistantPreferences.inputLimit) private var limit = 1600
    @State private var hovering = false
    private let accent = Color(red: 0.72, green: 0.62, blue: 1.0)

    private var suggestion: SmartAssistantSuggestion? {
        guard clipboardEnabled, let entry = clipboard.latestEntry else { return nil }
        switch entry.content {
        case .text(let text), .richText(let text, _): return SmartAssistantSuggestion.classify(text, limit: limit)
        case .link(let url, _): return SmartAssistantSuggestion.classify(url, limit: limit)
        case .color(let hex, _, _, _, _, let raw): return SmartAssistantSuggestion.classify(raw ?? hex, limit: limit)
        case .image, .files: return nil
        }
    }
    private var modes: [SmartAssistantMode] {
        (commandsEnabled ? [.commands] : []) + (diagnosticsEnabled ? [.diagnostics] : []) + (clipboardEnabled ? [.clipboard] : [])
    }
    private func resolvedMode(_ item: SmartAssistantSuggestion?) -> SmartAssistantMode? {
        if let selected = SmartAssistantMode(rawValue: mode), selected != .automatic, modes.contains(selected) { return selected }
        if item != nil && clipboardEnabled { return .clipboard }
        if commandsEnabled { return .commands }
        if diagnosticsEnabled { return .diagnostics }
        return modes.first
    }
    var body: some View {
        if enabled, let active = resolvedMode(suggestion) {
            card(active: active, item: suggestion)
        } else {
            Spacer(minLength: 0).frame(maxHeight: .infinity)
        }
    }
    private func open(_ target: SmartAssistantMode, item: SmartAssistantSuggestion?) {
        switch target {
        case .clipboard:
            if let item { SmartAssistantWindow.present(item) }
        case .diagnostics, .commands:
            SmartAssistantToolWindow.present(target)
        case .automatic: break
        }
    }

    private func recommendationTitle(_ active: SmartAssistantMode, item: SmartAssistantSuggestion?) -> String {
        if active == .clipboard { return item?.primaryAction.title ?? "複製文字開始" }
        return active.title
    }

    private func recommendationSubtitle(_ active: SmartAssistantMode, item: SmartAssistantSuggestion?) -> String {
        switch active {
        case .clipboard: return item.map { "分析剪貼簿中的\($0.kind.title)" } ?? "等待剪貼簿文字"
        case .diagnostics: return "檢查系統資源"
        case .commands: return "開啟工具或提問"
        case .automatic: return "AI 助手"
        }
    }

    private func card(active: SmartAssistantMode, item: SmartAssistantSuggestion?) -> some View {
        HStack(spacing: 8) {
            // One prominent, borderless recommendation; the whole area is clickable.
            Button { open(active, item: item) } label: {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 13, weight: .medium))
                        Text("AI 推薦")
                            .font(.system(size: 12, weight: .medium))
                    }
                    .foregroundStyle(accent)

                    Text(recommendationTitle(active, item: item))
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)

                    Text(recommendationSubtitle(active, item: item))
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.64))
                        .lineLimit(1)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .background(Color.gray.opacity(hovering ? 0.25 : 0), in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(active == .clipboard && item == nil)
            .onHover { hovering = $0 }
            .help("開啟目前建議的操作")

            // Reuse the same shared visual control as the top menu.
            VStack(spacing: 2) {
                ForEach(modes) { shortcut in
                    let available = shortcut != .clipboard || item != nil
                    MenuItemButton(
                        systemName: shortcut.icon,
                        onTap: {
                            guard available else { return }
                            open(shortcut, item: item)
                        },
                        width: 30,
                        height: 24
                    )
                    .opacity(available ? 1 : 0.35)
                    .accessibilityLabel(shortcut == .clipboard ? "剪貼簿分析" : shortcut.title)
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction {
                        guard available else { return }
                        open(shortcut, item: item)
                    }
                    .help(available
                          ? (shortcut == .clipboard ? "剪貼簿分析" : shortcut.title)
                          : "複製文字後即可使用")
                }
            }
        }
        .frame(maxWidth: .infinity, minHeight: 76, idealHeight: 82, maxHeight: .infinity)
        .padding(.horizontal, 2)
        .contextMenu {
            Menu("推薦模式") {
                ForEach([SmartAssistantMode.automatic] + modes) { entry in
                    Button { mode = entry.rawValue } label: {
                        if mode == entry.rawValue { Label(entry.title, systemImage: "checkmark") }
                        else { Text(entry.title) }
                    }
                }
            }
        }
    }
}
