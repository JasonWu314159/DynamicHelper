// SmartAssistantTools.swift
// On-demand system snapshots and a closed, user-selected command list.
// No shell execution, external services, or dependency on the hardware dashboard.

import SwiftUI
import AppKit
import Darwin
import IOKit.ps

private struct SmartSystemSnapshot: Sendable {
    let capturedAt: Date
    let cpuLoad: Double?
    let logicalCores: Int
    let memoryPressure: String
    let thermal: String
    let diskFree: Int64?
    let diskTotal: Int64?
    let battery: Int?
    let pluggedIn: Bool?

    static func collect() -> Self {
        var loads = [Double](repeating: 0, count: 3)
        let count = getloadavg(&loads, 3)
        var pressure: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let pressureOK = sysctlbyname("kern.memorystatus_vm_pressure_level", &pressure, &size, nil, 0) == 0
        let pressureLabel: String
        switch pressureOK ? pressure : -1 {
        case 1: pressureLabel = "正常"
        case 2: pressureLabel = "警告"
        case 4: pressureLabel = "嚴重"
        default: pressureLabel = "未知"
        }
        let thermalLabel: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: thermalLabel = "正常"
        case .fair: thermalLabel = "稍高"
        case .serious: thermalLabel = "過熱"
        case .critical: thermalLabel = "嚴重"
        @unknown default: thermalLabel = "未知"
        }
        let volume = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
        var battery: Int? = nil
        var plugged: Bool? = nil
        if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] {
            for source in sources {
                guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                      let capacity = description[kIOPSCurrentCapacityKey] as? Int,
                      let maxCapacity = description[kIOPSMaxCapacityKey] as? Int, maxCapacity > 0 else { continue }
                battery = Int((Double(capacity) / Double(maxCapacity) * 100).rounded())
                if let state = description[kIOPSPowerSourceStateKey] as? String { plugged = state == kIOPSACPowerValue }
                break
            }
        }
        return Self(capturedAt: Date(), cpuLoad: count > 0 ? loads[0] : nil, logicalCores: ProcessInfo.processInfo.activeProcessorCount,
                    memoryPressure: pressureLabel, thermal: thermalLabel, diskFree: volume?.volumeAvailableCapacityForImportantUsage,
                    diskTotal: volume?.volumeTotalCapacity.map(Int64.init), battery: battery, pluggedIn: plugged)
    }

    var loadText: String { cpuLoad.map { String(format: "%.2f / %d 核", $0, logicalCores) } ?? "未知" }
    var diskText: String { diskFree.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "未知" }
    var batteryText: String { battery.map { "\($0)%" + (pluggedIn.map { $0 ? " · 外接電源" : " · 電池" } ?? "") } ?? "無資料" }
    var observations: [String] {
        var notes: [String] = []
        if let cpuLoad, cpuLoad > Double(logicalCores) { notes.append("近期工作負載較高，可在活動監視器確認 CPU 排序。") }
        if memoryPressure == "警告" || memoryPressure == "嚴重" { notes.append("記憶體壓力偏高，可檢查是否有大量交換空間使用。") }
        if thermal == "過熱" || thermal == "嚴重" { notes.append("系統熱壓力偏高，暫停不必要的高負載工作。") }
        if let diskFree, let diskTotal, diskTotal > 0, Double(diskFree) / Double(diskTotal) < 0.1 { notes.append("可用磁碟容量低於 10%，建議檢視大型檔案。") }
        if let battery, battery < 20, pluggedIn == false { notes.append("電池電量偏低，可接上電源。") }
        if notes.isEmpty { notes.append("此快照未發現上述警示；單次量測無法排除間歇性異常。") }
        return notes
    }

    var context: String {
        """
        macOS 系統快照（\(capturedAt.formatted())）
        1 分鐘平均系統負載：\(loadText)（不是 CPU 百分比）
        記憶體壓力：\(memoryPressure)
        熱壓力：\(thermal)
        啟動磁碟可用空間：\(diskText)
        電池：\(batteryText)
        規則提示：\(observations.joined(separator: "\n"))
        未擷取個別程序名稱、GPU 使用率或溫度值；不能依此斷定特定程序為原因。
        """
    }
}

@MainActor
private struct SmartAssistantDiagnosticsView: View {
    @State private var snapshot: SmartSystemSnapshot?
    @State private var loading = false
    @State private var sampleTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("系統診斷", systemImage: "waveform.path.ecg").font(.title2.bold())
                Spacer()
                Button { refresh() } label: { Label("重新量測", systemImage: "arrow.clockwise") }.disabled(loading)
            }
            if let s = snapshot {
                Text("最後量測：\(s.capturedAt.formatted(date: .omitted, time: .standard))").font(.caption).foregroundStyle(.secondary)
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 9) {
                    metric("1 分鐘系統負載", s.loadText)
                    metric("記憶體壓力", s.memoryPressure)
                    metric("熱壓力", s.thermal)
                    metric("磁碟可用容量", s.diskText)
                    metric("電池", s.batteryText)
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                Text("初步觀察").font(.headline)
                ScrollView { VStack(alignment: .leading, spacing: 8) {
                    ForEach(s.observations, id: \.self) { note in Label(note, systemImage: "info.circle").font(.callout) }
                }.frame(maxWidth: .infinity, alignment: .leading) }
                Text("系統負載不等於 CPU 使用率；本頁不會持續監測。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("開啟活動監視器") { SmartAssistantCommands.openApp("com.apple.ActivityMonitor") }
                    Spacer()
                    Button { SmartAssistantWindow.present(.init(text: s.context, kind: .system, isTruncated: false), startImmediately: true) } label: {
                        Label("AI 解讀快照", systemImage: "sparkles")
                    }.buttonStyle(.borderedProminent)
                }
            } else {
                VStack(spacing: 8) { ProgressView(); Text("讀取本機系統狀態…").font(.caption) }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(20)
        .onAppear { refresh() }
        .onDisappear { sampleTask?.cancel(); sampleTask = nil; loading = false }
    }
    private func metric(_ name: String, _ value: String) -> some View {
        GridRow { Text(name).foregroundStyle(.secondary); Text(value).fontWeight(.medium).monospacedDigit() }
    }
    private func refresh() {
        sampleTask?.cancel(); loading = true
        sampleTask = Task {
            let sample = await Task.detached(priority: .utility) { SmartSystemSnapshot.collect() }.value
            guard !Task.isCancelled else { return }
            snapshot = sample; loading = false
        }
    }
}

@MainActor
private enum SmartAssistantCommands {
    struct Item: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let icon: String
        let aliases: [String]
        let action: @MainActor () -> Void
    }
    static func openApp(_ bundle: String) {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        }
    }
    static func openFolder(_ directory: FileManager.SearchPathDirectory) {
        if let url = FileManager.default.urls(for: directory, in: .userDomainMask).first { NSWorkspace.shared.open(url) }
    }
    static var items: [Item] { [
        .init(id: "activity", title: "活動監視器", subtitle: "查看 CPU、記憶體與程序", icon: "waveform.path.ecg", aliases: ["cpu", "ram", "gpu", "效能", "程序", "activity monitor"], action: { openApp("com.apple.ActivityMonitor") }),
        .init(id: "settings", title: "系統設定", subtitle: "開啟 macOS 系統設定", icon: "gearshape", aliases: ["settings", "設定", "偏好"], action: { openApp("com.apple.systempreferences") }),
        .init(id: "downloads", title: "下載項目", subtitle: "在 Finder 開啟下載資料夾", icon: "arrow.down.circle", aliases: ["下載", "downloads"], action: { openFolder(.downloadsDirectory) }),
        .init(id: "documents", title: "文件", subtitle: "在 Finder 開啟文件資料夾", icon: "folder", aliases: ["文件", "documents"], action: { openFolder(.documentDirectory) }),
        .init(id: "desktop", title: "桌面", subtitle: "在 Finder 開啟桌面", icon: "desktopcomputer", aliases: ["桌面", "desktop"], action: { openFolder(.desktopDirectory) })
    ] }
}

@MainActor
private struct SmartAssistantCommandsView: View {
    @State private var query = ""
    @State private var recentPDFs: [URL]? = nil
    @State private var searchError: String? = nil
    @State private var isSearching = false
    @State private var searchTask: Task<Void, Never>?
    @AppStorage(SmartAssistantPreferences.inputLimit) private var limit = 1600
    private var showPDFSearch: Bool {
        let q = query.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return q.isEmpty || q.contains("pdf") || q.contains("下載") || q.contains("download")
    }
    private var previousWeek: Bool { query.contains("上週") || query.contains("上周") || query.lowercased().contains("last week") }
    private func findPDFs() {
        let lastWeek = previousWeek
        searchTask?.cancel(); isSearching = true; recentPDFs = nil; searchError = nil
        searchTask = Task {
            let result = await Task.detached(priority: .utility) { () -> Result<[URL], Error> in
                do {
                    guard let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return .success([]) }
                    let calendar = Calendar.current, now = Date()
                    let interval = lastWeek ? calendar.date(byAdding: .day, value: -7, to: now).flatMap { calendar.dateInterval(of: .weekOfYear, for: $0) } : nil
                    let start = interval?.start ?? calendar.date(byAdding: .day, value: -7, to: now) ?? now
                    let end = interval?.end ?? now
                    let keys: Set<URLResourceKey> = [.addedToDirectoryDateKey, .creationDateKey, .isRegularFileKey]
                    let urls = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles])
                    let matches = urls.compactMap { url -> (URL, Date)? in
                        guard url.pathExtension.lowercased() == "pdf", let values = try? url.resourceValues(forKeys: keys),
                              values.isRegularFile == true, let date = values.addedToDirectoryDate ?? values.creationDate,
                              date >= start, date <= end else { return nil }
                        return (url, date)
                    }.sorted { $0.1 > $1.1 }.prefix(20).map { $0.0 }
                    return .success(matches)
                } catch { return .failure(error) }
            }.value
            guard !Task.isCancelled else { return }
            isSearching = false
            switch result { case .success(let files): recentPDFs = files; case .failure(let error): searchError = error.localizedDescription }
        }
    }
    private var matches: [SmartAssistantCommands.Item] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return SmartAssistantCommands.items }
        return SmartAssistantCommands.items.filter { item in
            ([item.title, item.subtitle] + item.aliases).contains { value in
                let v = value.lowercased(); return v.contains(q) || q.contains(v)
            }
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("快速指令", systemImage: "command").font(.title2.bold())
            TextField("搜尋功能或輸入問題…", text: $query).textFieldStyle(.roundedBorder)
            ScrollView {
                VStack(spacing: 6) {
                    MacWarmupCommand(query: query)
                    ForEach(matches) { item in
                        Button { item.action() } label: {
                            HStack(spacing: 11) {
                                Image(systemName: item.icon).font(.title3).frame(width: 26)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.title).fontWeight(.medium)
                                    Text(item.subtitle).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer(); Image(systemName: "arrow.up.right").foregroundStyle(.secondary)
                            }.padding(9).frame(maxWidth: .infinity, alignment: .leading)
                                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain)
                    }
                    if showPDFSearch {
                        Button { findPDFs() } label: {
                            HStack { Label(previousWeek ? "搜尋上週下載的 PDF" : "搜尋近 7 天下載的 PDF", systemImage: "doc.text.magnifyingglass"); Spacer(); if isSearching { ProgressView().controlSize(.small) } else { Image(systemName: "magnifyingglass") } }
                                .padding(10).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain).disabled(isSearching)
                        if let error = searchError { Text("無法搜尋：\(error)").font(.caption).foregroundStyle(.secondary) }
                        if let files = recentPDFs {
                            Text("依加入資料夾日期（缺少時依建立日期），僅搜尋下載資料夾第一層。")
                                .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                            if files.isEmpty { Text("沒有符合條件的 PDF").font(.caption).foregroundStyle(.secondary) }
                            ForEach(files, id: \.self) { url in
                                Button { NSWorkspace.shared.activateFileViewerSelecting([url]) } label: {
                                    HStack { Image(systemName: "doc.richtext"); Text(url.lastPathComponent).lineLimit(1); Spacer(); Image(systemName: "arrow.up.right") }.padding(6)
                                }.buttonStyle(.plain).help("在 Finder 顯示檔案")
                            }
                        }
                    }
                    if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button {
                            let text = String(query.prefix(limit))
                            SmartAssistantWindow.present(.init(text: text, kind: .question, isTruncated: text.count < query.count), startImmediately: true)
                        } label: {
                            HStack { Label("詢問本機 AI", systemImage: "sparkles"); Spacer(); Image(systemName: "arrow.up.right") }
                                .padding(10).foregroundStyle(.purple)
                                .background(Color.purple.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                        }.buttonStyle(.plain)
                    }
                }
            }
            Text("快速指令由你手動執行；AI 問答不具有系統操作權限。")
                .font(.caption).foregroundStyle(.secondary)
        }.padding(20)
        .onChange(of: query) { _, _ in searchTask?.cancel(); isSearching = false; recentPDFs = nil; searchError = nil }
        .onDisappear { searchTask?.cancel() }
    }
}

/// One window for diagnostics and commands; switching tools does not affect the island or clipboard.
@MainActor
final class SmartAssistantToolWindow: NSWindowController, NSWindowDelegate {
    private static var current: SmartAssistantToolWindow?
    private init(mode: SmartAssistantMode) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 490, height: 440), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Smart Assistant — \(mode.title)"
        window.minSize = NSSize(width: 380, height: 340)
        window.isReleasedWhenClosed = false
        if mode == .diagnostics { window.contentView = NSHostingView(rootView: SmartAssistantDiagnosticsView()) }
        else { window.contentView = NSHostingView(rootView: SmartAssistantCommandsView()) }
        super.init(window: window); window.delegate = self; window.center()
        WorkspaceWindowPolicy.shared.register(window)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    static func present(_ mode: SmartAssistantMode) {
        current?.close()
        let controller = SmartAssistantToolWindow(mode: mode); current = controller
        controller.showWindow(nil); NSApp.activate(); controller.window?.makeKeyAndOrderFront(nil)
    }
    static func dismiss() { current?.close() }
    func windowWillClose(_ notification: Notification) { if Self.current === self { Self.current = nil } }
}
