// SmartAssistantPreferences.swift
// Independent settings namespace; no changes to the application's global settings loader.

import SwiftUI

enum SmartAssistantMode: String, CaseIterable, Identifiable {
    case automatic, clipboard, diagnostics, commands
    var id: String { rawValue }
    var title: String {
        switch self {
        case .automatic: return "自動"
        case .clipboard: return "剪貼簿"
        case .diagnostics: return "系統診斷"
        case .commands: return "快速指令"
        }
    }
    var icon: String {
        switch self {
        case .automatic: return "sparkles"
        case .clipboard: return "clipboard"
        case .diagnostics: return "waveform.path.ecg"
        case .commands: return "command"
        }
    }
}

enum SmartAssistantPreferences {
    static let enabled = "SmartAssistant.enabled"
    static let mode = "SmartAssistant.mode"
    static let clipboard = "SmartAssistant.clipboard"
    static let diagnostics = "SmartAssistant.diagnostics"
    static let commands = "SmartAssistant.commands"
    static let autoAnalyze = "SmartAssistant.autoAnalyze"
    static let preview = "SmartAssistant.preview"
    static let language = "SmartAssistant.language"
    static let detail = "SmartAssistant.detail"
    static let inputLimit = "SmartAssistant.inputLimit"

    static var answerLanguage: String {
        UserDefaults.standard.string(forKey: language) == "en" ? "英文" : "繁體中文"
    }
    static var answerDetail: String {
        switch UserDefaults.standard.string(forKey: detail) {
        case "brief": return "盡量精簡，約 3 個重點。"
        case "detailed": return "提供必要的背景和步驟，有條理地詳細回答。"
        default: return "適度詳細，優先回答重點。"
        }
    }
    static var characterLimit: Int {
        let stored = UserDefaults.standard.integer(forKey: inputLimit)
        return [600, 1600, 2400].contains(stored) ? stored : 1600
    }
    static var analyzeOnOpen: Bool {
        UserDefaults.standard.object(forKey: autoAnalyze) == nil || UserDefaults.standard.bool(forKey: autoAnalyze)
    }
}

struct SmartAssistantSettings: View {
    @AppStorage(SmartAssistantPreferences.enabled) private var enabled = true
    @AppStorage(SmartAssistantPreferences.mode) private var mode = SmartAssistantMode.automatic.rawValue
    @AppStorage(SmartAssistantPreferences.clipboard) private var clipboard = true
    @AppStorage(SmartAssistantPreferences.diagnostics) private var diagnostics = true
    @AppStorage(SmartAssistantPreferences.commands) private var commands = true
    @AppStorage(SmartAssistantPreferences.autoAnalyze) private var autoAnalyze = true
    @AppStorage(SmartAssistantPreferences.preview) private var preview = true
    @AppStorage(SmartAssistantPreferences.language) private var language = "zh-Hant"
    @AppStorage(SmartAssistantPreferences.detail) private var detail = "balanced"
    @AppStorage(SmartAssistantPreferences.inputLimit) private var limit = 1600

    private var availableModes: [SmartAssistantMode] {
        [.automatic] + (clipboard ? [.clipboard] : []) + (diagnostics ? [.diagnostics] : []) + (commands ? [.commands] : [])
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Image(systemName: "sparkles").font(.title2).foregroundStyle(.purple)
                    VStack(alignment: .leading) {
                        Text("Smart Assistant").font(.headline)
                        switch SmartAssistantLocalModel.availability {
                        case .available: Text("Apple 本機模型就緒").font(.caption).foregroundStyle(.green)
                        case .unavailable(let message): Text(message).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Toggle("啟用", isOn: $enabled).toggleStyle(.switch)
                }
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("卡片與功能").font(.headline)
                    Toggle("剪貼簿助手", isOn: $clipboard)
                    Toggle("系統診斷", isOn: $diagnostics)
                    Toggle("快速指令", isOn: $commands)
                    Picker("卡片模式", selection: $mode) {
                        ForEach(availableModes) { mode in Text(mode.title).tag(mode.rawValue) }
                    }
                    Text("自動模式優先顯示文字建議，沒有可分析內容時顯示快速指令或系統診斷。")
                        .font(.caption).foregroundStyle(.secondary)
                }.disabled(!enabled)
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("AI 回覆").font(.headline)
                    Toggle("開啟剪貼簿分析視窗時立即開始", isOn: $autoAnalyze)
                    Toggle("顯示原始內容預覽", isOn: $preview)
                    Picker("回覆語言（翻譯除外）", selection: $language) {
                        Text("繁體中文").tag("zh-Hant"); Text("English").tag("en")
                    }
                    Picker("回答詳細度", selection: $detail) {
                        Text("簡短").tag("brief"); Text("適中").tag("balanced"); Text("詳細").tag("detailed")
                    }
                    Picker("輸入長度上限", selection: $limit) {
                        ForEach([600, 1600, 2400], id: \.self) { Text("\($0) 字元").tag($0) }
                    }
                    Text("只有你主動選擇分析時才使用模型；不會上傳資料或執行任意指令。")
                        .font(.caption).foregroundStyle(.secondary)
                }.disabled(!enabled)
                Divider()
                Button("恢復預設設定") {
                    enabled = true; mode = SmartAssistantMode.automatic.rawValue
                    clipboard = true; diagnostics = true; commands = true
                    autoAnalyze = true; preview = true; language = "zh-Hant"; detail = "balanced"; limit = 1600
                }
            }.padding(5)
        }
        .navigationTitle("Smart Assistant")
        .onChange(of: enabled) { _, active in
            if !active { SmartAssistantWindow.dismiss(); SmartAssistantToolWindow.dismiss() }
        }
        .onChange(of: availableModes) { _, modes in
            if !modes.contains(where: { $0.rawValue == mode }) { mode = SmartAssistantMode.automatic.rawValue }
        }
    }
}
