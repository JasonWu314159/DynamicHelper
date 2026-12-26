// SmartAssistantSuggestion.swift
// Self-contained clipboard classification and action definitions. No UI, network or clipboard dependencies.

import Foundation

struct SmartAssistantSuggestion: Equatable {
    enum Kind: Equatable {
        case text, code, error, link, math, system, question

        var title: String {
            switch self {
            case .text: return "文字"
            case .code: return "程式碼"
            case .error: return "錯誤訊息"
            case .link: return "網址"
            case .math: return "數學算式"
            case .system: return "系統快照"
            case .question: return "提問"
            }
        }

        var icon: String {
            switch self {
            case .text: return "text.alignleft"
            case .code: return "chevron.left.forwardslash.chevron.right"
            case .error: return "exclamationmark.triangle"
            case .link: return "link"
            case .math: return "function"
            case .system: return "waveform.path.ecg"
            case .question: return "bubble.left"
            }
        }
    }

    enum Action: String, CaseIterable, Identifiable {
        case summarize, translate, explain, debug, improve, solve, analyzeLink, diagnose, answer
        var id: String { rawValue }
        var title: String {
            switch self {
            case .summarize: return "摘要"
            case .translate: return "翻譯"
            case .explain: return "解釋"
            case .debug: return "分析錯誤"
            case .improve: return "改善程式碼"
            case .solve: return "解題"
            case .analyzeLink: return "分析網址"
            case .diagnose: return "AI 診斷"
            case .answer: return "回答問題"
            }
        }
        var instruction: String {
            switch self {
            case .summarize: return "簡潔摘要重點，不添加原文沒有的資訊。"
            case .translate: return "若主要內容為中文，翻譯成英文；否則翻譯成自然的繁體中文。僅輸出譯文。"
            case .explain: return "解釋內容與關鍵概念，保留必要的技術名詞。"
            case .debug: return "說明最可能的錯誤原因、檢查方式及修正建議。不要假裝已經執行程式。"
            case .improve: return "提出精簡、具體的程式改善建議，必要時提供短程式碼，不要假裝已執行或測試。"
            case .solve: return "逐步解題，檢查計算並標明不確定的地方。"
            case .analyzeLink: return "只分析網址字串本身，例如網域、路徑與可推知的用途。你沒有讀取網頁，不可宣稱知道頁面內容或網址安全性。"
            case .diagnose: return "根據這份單次系統快照分析可能的資源瓶頸，說明量測限制、未知項目及可行的檢查建議。不要虛構程序或原因，不執行操作。"
            case .answer: return "回答使用者的問題。沒有網路、檔案或系統工具可用，不要宣稱執行了任何操作。"
            }
        }
    }

    // A bounded snapshot prevents large clipboard entries from overwhelming a small on-device model.
    static let textLimit = 1600
    let text: String
    let kind: Kind
    let isTruncated: Bool
    var actions: [Action] {
        switch kind {
        case .text: return [.summarize, .translate, .explain]
        case .code: return [.explain, .improve, .debug]
        case .error: return [.debug, .explain]
        case .link: return [.analyzeLink]
        case .math: return [.solve, .explain]
        case .system: return [.diagnose]
        case .question: return [.answer]
        }
    }
    var primaryAction: Action { actions[0] }

    static func classify(_ raw: String, limit: Int = textLimit) -> Self? {
        let limit = min(max(limit, 1), 2400)
        // Only inspect a bounded prefix; classification must be inexpensive on main-view refresh.
        let prefix = String(raw.prefix(limit + 1))
        let text = String(prefix.prefix(limit)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        let truncated = prefix.count > limit
        let kind: Kind
        if !text.contains(where: { $0.isWhitespace }),
           let url = URL(string: text), let scheme = url.scheme?.lowercased(),
           ["http", "https"].contains(scheme), url.host != nil {
            kind = .link
        } else if lower.contains("traceback (most recent call last)") ||
                    lower.range(of: #"(?im)(^\s*(?:error|fatal error|exception)\s*:|\b[a-z]+(?:error|exception)\s*:|\b(?:segmentation fault|command not found)\b|:\d+:\d+:\s*error:)"#, options: .regularExpression) != nil {
            kind = .error
        } else if text.hasPrefix("```") ||
                    lower.range(of: #"(?m)^\s*(?:import\s+\w+|from\s+\w+\s+import|(?:def|func|class|struct|enum|function)\s+\w+|(?:let|const|var)\s+\w+\s*[:=]|#include\s*[<"]|SELECT\s+.+\s+FROM\s+)"#, options: [.regularExpression, .caseInsensitive]) != nil ||
                    (text.contains("{") && text.contains("}") && (text.contains(";") || text.contains("=>"))) {
            kind = .code
        } else if text.range(of: #"^\s*[\d\sxyzabctπ√∫∑∞θωe.+\-*/^=(),²³×÷]+\s*$"#, options: .regularExpression) != nil,
                    text.rangeOfCharacter(from: CharacterSet(charactersIn: "+-*/^=√∫∑×÷")) != nil,
                    text.rangeOfCharacter(from: .decimalDigits) != nil || text.contains("=") {
            kind = .math
        } else {
            kind = .text
        }
        return Self(text: text, kind: kind, isTruncated: truncated)
    }
}
