//
//  RemoteControl.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/8/5.
//
import SwiftUI

struct RemoteControlHint:View{
    
    let size:CGFloat = 20.0
    
    var body: some View {
        HStack{
            Text("按⌃⌥⌘+U結束").foregroundStyle(.white)
            Spacer()
            Text("遠端遙控中").foregroundStyle(.white)
            ZStack {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.blue.opacity(0.8))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                
                Image(systemName: "desktopcomputer.and.macbook")
                    .font(.system(size: size*0.8))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size*1.2)
            
        }.padding(.horizontal,10)
    }
    
}


/// A native, two-pane connection manager with a draggable remote display layout.
struct RemoteControlChooseView: View {
    var appDelegate: AppDelegate!
    @ObservedObject private var boundary = RemoteBoundaryController.shared
    @State private var draft = RemoteBoundaryController.shared.configuration
    @State private var clients: [SocketServer.ClientInfo] = []
    @State private var lanInterfaces: [RemoteLANInterface] = []
    @State private var copiedLANAddress: String?
    @State private var screens = NSScreen.screens
    @State private var timer: Timer?
    @State private var discoveryWork: DispatchWorkItem?
    @State private var searching = false
    @State private var error: String?
    @State private var permissions = RemoteControlPermissions.current()
    @State private var showPermissions = false
    @State private var showFileTransfers = false
    @State private var blockedDevices = RemotePairingPolicy.blockedDevices()
    @State private var awaitingActivation = false

    private var selectedClient: SocketServer.ClientInfo? {
        clients.first { draft.target?.matches($0) == true }
    }

    private var hostName: String {
        if let id = draft.hostDisplayID {
            return screens.first { RemoteBoundaryController.displayID(for: $0) == id }?.localizedName ?? "顯示器未連接"
        }
        return screens.first?.localizedName ?? "Mac"
    }

    var body: some View {
        HStack(spacing: 0) {
            deviceSidebar
                .frame(width: 214)
            Divider()
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("螢幕排列").font(.title2.weight(.semibold))
                    Spacer()
                    if let selectedClient {
                        Label(selectedClient.fastInputAvailable ? "UDP + TCP" : "TCP",
                              systemImage: "circle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.green)
                    }
                }
                Text("拖曳目標電腦，設定滑鼠從 Mac 哪一段邊界穿越。")
                    .font(.subheadline).foregroundStyle(.secondary)

                displayPicker
                RemoteArrangementView(placement: $draft.placement,
                                      hostName: hostName,
                                      remoteName: draft.target?.name ?? "目標電腦",
                                      enabled: draft.target != nil)
                    .frame(minHeight: 250, maxHeight: .infinity)

                HStack(spacing: 12) {
                    Picker("方向", selection: $draft.placement.edge) {
                        ForEach(RemoteEdge.allCases) { edge in
                            Label(edge.title, systemImage: edge.icon).tag(edge)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Button {
                        draft.placement.offset = 0
                    } label: {
                        Label("置中", systemImage: "align.horizontal.center")
                    }
                    .help("將目標電腦對齊 Mac 邊界中央")
                }
                .disabled(draft.target == nil)

                VStack(alignment: .leading, spacing: 8) {
                    Toggle("啟用滑鼠跨界", isOn: $draft.enabled)
                        .toggleStyle(.switch)
                        .disabled(draft.target == nil)
                    Toggle(selectedClient?.supportsEdgeReturn == true
                           ? "允許從 Windows 邊緣返回 Mac"
                           : "估算 Windows 返回邊界", isOn: $draft.estimatedReturn)
                        .toggleStyle(.switch)
                        .disabled(!draft.enabled || draft.target == nil)
                    Text(draft.estimatedReturn
                         ? (selectedClient?.supportsEdgeReturn == true
                            ? "實體邊緣偵測：雙向跨界保留精準游標位置；也可按 ⌥⌘Esc 返回。"
                            : "向 Mac 邊緣推動即可切換。舊版 Windows 回程採相對位移估算；也可按 ⌥⌘Esc 返回。")
                         : "從 Mac 跨越邊界後，按 ⌥⌘Esc 或 ⌃⌥⌘U 返回。")
                    .font(.caption).foregroundStyle(.secondary)
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Divider()
                HStack {
                    Button {
                        permissions = RemoteControlPermissions.current()
                        showPermissions = true
                    } label: {
                        Label(permissions.canPost ? "輸入權限" : "需要輸入權限",
                              systemImage: permissions.canPost ? "checkmark.shield" : "exclamationmark.shield")
                            .foregroundStyle(permissions.canPost ? Color.secondary : Color.orange)
                    }
                    .buttonStyle(.borderless)
                    .help("⌃⌥⌘U 快速切換 · 檢查遠端控制所需的 macOS 權限")
                    Button { showFileTransfers = true } label: {
                        Label("檔案傳輸", systemImage: "arrow.left.arrow.right")
                    }.buttonStyle(.borderless)
                    Spacer()
                    Button("套用配置") { applyConfiguration(close: true) }
                        .disabled(draft.target == nil)
                    Button("立即控制") { connectNow() }
                        .buttonStyle(.borderedProminent)
                        .disabled(selectedClient == nil || awaitingActivation)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            boundary.beginConfiguration()
            draft = boundary.configuration
            permissions = RemoteControlPermissions.current()
            refreshClients()
            startDiscovery()
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in refreshClients() }
        }
        .onDisappear {
            timer?.invalidate()
            timer = nil
            discoveryWork?.cancel()
            discoveryWork = nil
            RemoteInputInterceptor.shared.stopFindingComputers()
            boundary.endConfiguration()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            screens = NSScreen.screens
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            permissions = RemoteControlPermissions.current()
        }
        .sheet(isPresented: $showFileTransfers) { RemoteFileTransferView() }
        .sheet(isPresented: $showPermissions, onDismiss: {
            permissions = RemoteControlPermissions.current()
        }) {
            RemoteControlPermissionView(permissions: $permissions)
        }
    }

    private var displayPicker: some View {
        Picker("Mac 顯示器", selection: $draft.hostDisplayID) {
            Text("主要顯示器").tag(nil as CGDirectDisplayID?)
            ForEach(screens, id: \.self) { screen in
                if let id = RemoteBoundaryController.displayID(for: screen) {
                    Text(screen.localizedName).tag(Optional(id))
                }
            }
            if let id = draft.hostDisplayID,
               !screens.contains(where: { RemoteBoundaryController.displayID(for: $0) == id }) {
                Text("已儲存的顯示器（未連接）").tag(Optional(id))
            }
        }
        .pickerStyle(.menu)
    }

    private var deviceSidebar: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("電腦").font(.headline)
                Spacer()
                Button(action: startDiscovery) {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.borderless)
                .help("重新搜尋電腦")
            }
            HStack(spacing: 6) {
                if searching { ProgressView().controlSize(.small) }
                Text(searching ? "搜尋區域網路…" : "\(clients.count) 台電腦在線")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ScrollView {
                VStack(spacing: 6) {
                    if clients.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "desktopcomputer")
                                .font(.system(size: 27, weight: .light))
                            Text(draft.target == nil ? "尚未找到電腦" : "等待目標電腦連線")
                                .font(.caption)
                            Text("請在另一台電腦開啟客戶端")
                                .font(.caption2)
                                .multilineTextAlignment(.center)
                        }
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    }
                    ForEach(clients, id: \.connectionID) { client in
                        Button {
                            draft.target = RemoteBoundaryTarget(client)
                            error = nil
                        } label: {
                            deviceRow(client)
                        }
                        .buttonStyle(.plain)
                    }
                    if selectedClient == nil, let target = draft.target {
                        HStack(spacing: 8) {
                            Image(systemName: "desktopcomputer").font(.title3)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(target.name).lineLimit(1)
                                Text("未連線").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(10)
                        .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
                    }
                }
            }
            Spacer(minLength: 0)
            Button(role: .destructive) {
                if let target = draft.target {
                    RemoteInputInterceptor.shared.unpair(target)
                    draft = boundary.configuration
                    error = nil
                    refreshClients()
                }
            } label: {
                Label("解除配對", systemImage: "link.badge.minus")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.borderless)
            .disabled(draft.target == nil)
            .help("斷開連線並封鎖此電腦的自動重連")
            if !blockedDevices.isEmpty {
                Menu {
                    ForEach(blockedDevices, id: \.self) { target in
                        Button(target.name) {
                            RemotePairingPolicy.setBlocked(false, target: target)
                            refreshClients()
                            startDiscovery()
                        }
                    }
                } label: {
                    Label("允許重新配對 (\(blockedDevices.count))", systemImage: "link")
                }
                .menuStyle(.borderlessButton)
                .help("選擇要重新允許連線的電腦")
            }
            Divider()
            localNetworkInfo
        }
        .padding(14)
        .background(Color(nsColor: .controlBackgroundColor))
    }

    private var localNetworkInfo: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label("本機區網", systemImage: "network")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            if lanInterfaces.isEmpty {
                Text("未偵測到實體區網")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(lanInterfaces, id: \.self) { iface in
                    Button {
                        let pasteboard = NSPasteboard.general
                        pasteboard.clearContents()
                        if pasteboard.setString(iface.ip, forType: .string) {
                            copiedLANAddress = iface.ip
                        }
                    } label: {
                        HStack(spacing: 7) {
                            Text(iface.ip)
                                .font(.system(.caption, design: .monospaced).weight(.medium))
                            Spacer(minLength: 0)
                            if lanInterfaces.count > 1 {
                                Text(iface.name)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Image(systemName: copiedLANAddress == iface.ip ? "checkmark" : "doc.on.doc")
                                .font(.caption)
                                .foregroundStyle(copiedLANAddress == iface.ip ? Color.green : Color.secondary)
                        }
                        .padding(.vertical, 5)
                        .padding(.horizontal, 7)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("複製 \(iface.ip)（\(iface.name)），貼到 Windows 客戶端的 Mac 區網 IP 欄位")
                    .accessibilityLabel("複製本機區網 IP \(iface.ip)")
                }
            }
        }
    }

    private func deviceRow(_ client: SocketServer.ClientInfo) -> some View {
        let selected = draft.target?.matches(client) == true
        return HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(selected ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.09))
                Image(systemName: client.os.lowercased().contains("mac") ? "macbook" : "desktopcomputer")
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
            }
            .frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 3) {
                Text(client.name).font(.subheadline.weight(.medium)).lineLimit(1)
                Text(client.os + " · " + client.ip)
                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: selected ? "checkmark.circle.fill" : "circle.fill")
                .font(.system(size: selected ? 15 : 7))
                .foregroundStyle(selected ? Color.accentColor : .green)
        }
        .padding(8)
        .background(selected ? Color.accentColor.opacity(0.08) : .clear,
                    in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(selected ? Color.accentColor.opacity(0.4) : Color.clear)
        }
        .contentShape(Rectangle())
    }

    private func refreshClients() {
        // Refresh only while the chooser is visible, using its existing timer.
        let interfaces = RemoteLANInterface.active()
        if lanInterfaces != interfaces {
            lanInterfaces = interfaces
            copiedLANAddress = nil
        }
        blockedDevices = RemotePairingPolicy.blockedDevices()
        clients = (RemoteInputInterceptor.shared.ConnectSocket?.getConnectedClients().values.map { $0 } ?? [])
            .filter { !RemotePairingPolicy.isBlocked(name: $0.name, os: $0.os) }
            .sorted { ($0.name, $0.ip) < ($1.name, $1.ip) }
        if draft.target == nil, clients.count == 1, let client = clients.first {
            draft.target = RemoteBoundaryTarget(client)
        }
    }

    private func startDiscovery() {
        discoveryWork?.cancel()
        searching = true
        error = nil
        RemoteInputInterceptor.shared.startFoundOtherComputer()
        refreshClients()
        let work = DispatchWorkItem { searching = false; refreshClients() }
        discoveryWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + RemoteInputInterceptor.DetectionTime, execute: work)
    }

    private func applyConfiguration(close: Bool) {
        if let client = selectedClient {
            RemoteInputInterceptor.shared.setClientInfo(client)
        }
        boundary.apply(draft)
        if close { appDelegate.closeRemoteControlChooseWindow() }
    }

    private func connectNow() {
        guard !awaitingActivation, let client = selectedClient else { return }
        applyConfiguration(close: false)
        RemoteInputInterceptor.shared.setClientInfo(client)
        permissions = RemoteControlPermissions.current()
        let interceptor = RemoteInputInterceptor.shared
        awaitingActivation = true
        let accepted = interceptor.startContorl(onActivated: { success in
            awaitingActivation = false
            if success { appDelegate.closeRemoteControlChooseWindow() }
            else { error = interceptor.lastStartError ?? "遠端控制已取消。" }
        })
        if interceptor.isControling {
            awaitingActivation = false
            appDelegate.closeRemoteControlChooseWindow()
        } else if !accepted {
            awaitingActivation = false
            error = interceptor.lastStartError ?? "無法接管電腦。"
            if !permissions.canPost { showPermissions = true }
        }
    }
}

private struct RemoteControlPermissionView: View {
    @Binding var permissions: RemoteControlPermissions
    @Environment(\.dismiss) private var dismiss
    @State private var settingsError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("遠端控制權限", systemImage: "hand.raised")
                .font(.title2.weight(.semibold))
            Text("控制 Windows 時，DynamicHelper 需要攔截鍵盤及滑鼠事件，避免同一份輸入也作用在 Mac 上。")
                .foregroundStyle(.secondary)

            permissionRow(
                title: "全域輸入控制",
                detail: RemoteControlPermissions.controlPermissionName,
                granted: permissions.canPost
            ) {
                RemoteControlPermissions.requestControl()
                refresh()
            }
            Divider()
            permissionRow(
                title: "輸入監控",
                detail: "ListenEvent · 用於單純監聽輸入；不等同於全域控制。",
                granted: permissions.canListen
            ) {
                RemoteControlPermissions.requestMonitoring()
                refresh()
            }

            if !permissions.canPost {
                VStack(alignment: .leading, spacing: 6) {
                    Text("系統設定 → 隱私權與安全性 → \(RemoteControlPermissions.controlPermissionName)")
                        .font(.subheadline.weight(.medium))
                    if RemoteControlPermissions.usesNewPrivacyModel {
                        Text("macOS 27.3 起，一般 App 的全域輸入控制屬於新的權限分類。只允許控制特定 App 可能無法建立全域 Event Tap。完整授權會讓 App 擁有廣泛的系統控制及資料存取能力，請先確認你信任目前的版本；也可以不授權，繼續使用其他功能。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("在輔助使用清單中允許目前執行的 DynamicHelper 版本。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text("若系統沒有顯示授權提示，請在系統設定手動加入 App。授權後如仍無法建立事件攔截，請重新啟動 DynamicHelper。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }

            if settingsError {
                Text("無法開啟系統設定，請從 Apple 選單手動開啟。")
                    .font(.caption).foregroundStyle(.orange)
            }

            HStack {
                Button("開啟系統設定") {
                    settingsError = !RemoteControlPermissions.openSystemSettings()
                }
                Button("重新檢查", action: refresh)
                Spacer()
                Button("完成") { dismiss() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 500)
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refresh()
        }
    }

    private func permissionRow(title: String, detail: String, granted: Bool,
                               request: @escaping () -> Void) -> some View {
        HStack(spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "exclamationmark.circle")
                .font(.title2)
                .foregroundStyle(granted ? Color.green : Color.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if granted {
                Text("已授權").font(.caption).foregroundStyle(.green)
            } else {
                Button("申請權限", action: request)
            }
        }
    }

    private func refresh() {
        permissions = RemoteControlPermissions.current()
    }
}

private struct RemoteArrangementView: View {
    @Binding var placement: RemotePlacement
    let hostName: String
    let remoteName: String
    let enabled: Bool
    @State private var dragging = false

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let host = CGSize(width: min(126, size.width / 3.4), height: min(76, size.height / 3.45))
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let remote = remoteCenter(host: host, center: center)
            ZStack {
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color(nsColor: .textBackgroundColor).opacity(0.5))
                Canvas { context, size in
                    let spacing: CGFloat = 16
                    for x in stride(from: CGFloat(12), to: size.width, by: spacing) {
                        for y in stride(from: CGFloat(12), to: size.height, by: spacing) {
                            context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 1.3, height: 1.3)),
                                         with: .color(.secondary.opacity(0.22)))
                        }
                    }
                }
                if enabled {
                    Path { path in
                        path.move(to: center)
                        path.addLine(to: remote)
                    }
                    .stroke(Color.accentColor.opacity(0.4), style: StrokeStyle(lineWidth: 1.5, dash: [4, 4]))
                }

                screenTile(title: hostName, icon: "macbook", remote: false)
                    .frame(width: host.width, height: host.height)
                    .position(center)
                if enabled {
                    edgeIndicator(host: host, center: center)
                }
                screenTile(title: remoteName, icon: "desktopcomputer", remote: true)
                    .frame(width: host.width, height: host.height)
                    .opacity(enabled ? 1 : 0.35)
                    .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .named("arrangement"))
                        .onChanged { value in
                            guard enabled else { return }
                            dragging = true
                            placement = RemotePlacement.fromDrag(
                                delta: CGSize(width: value.location.x - center.x, height: value.location.y - center.y),
                                host: host)
                        }
                        .onEnded { _ in dragging = false })
                    .position(remote)
                    .accessibilityLabel("目標電腦位置")
                    .accessibilityValue(placement.edge.title)
                    .help("拖曳至 Mac 的左、右、上或下方")
            }
            .coordinateSpace(name: "arrangement")
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay {
                RoundedRectangle(cornerRadius: 14).strokeBorder(Color.secondary.opacity(0.16))
            }
            .animation(.easeOut(duration: dragging ? 0 : 0.15), value: placement)
        }
    }

    private func remoteCenter(host: CGSize, center: CGPoint) -> CGPoint {
        let gap: CGFloat = 9
        let offset = placement.clampedOffset
        switch placement.edge {
        case .left: return CGPoint(x: center.x - host.width - gap, y: center.y + offset * host.height)
        case .right: return CGPoint(x: center.x + host.width + gap, y: center.y + offset * host.height)
        case .top: return CGPoint(x: center.x + offset * host.width, y: center.y - host.height - gap)
        case .bottom: return CGPoint(x: center.x + offset * host.width, y: center.y + host.height + gap)
        }
    }

    private func screenTile(title: String, icon: String, remote: Bool) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 24, weight: .medium))
            Text(title).font(.caption.weight(.semibold)).lineLimit(1)
            Text(remote ? "遠端" : "本機").font(.caption2).foregroundStyle(.secondary)
        }
        .foregroundStyle(remote ? Color.accentColor : Color.primary)
        .padding(5)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 9)
                .fill(remote ? Color.accentColor.opacity(0.13) : Color(nsColor: .controlBackgroundColor))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(remote ? Color.accentColor.opacity(0.75) : Color.secondary.opacity(0.36), lineWidth: 1.5)
        }
        .contentShape(Rectangle())
    }

    private func edgeIndicator(host: CGSize, center: CGPoint) -> some View {
        let overlap = placement.overlap
        let length = (overlap.upperBound - overlap.lowerBound) * (placement.edge.isVerticalEdge ? host.height : host.width)
        let midpoint = (overlap.lowerBound + overlap.upperBound) / 2 - 0.5
        let position: CGPoint
        switch placement.edge {
        case .left: position = CGPoint(x: center.x - host.width / 2, y: center.y + midpoint * host.height)
        case .right: position = CGPoint(x: center.x + host.width / 2, y: center.y + midpoint * host.height)
        case .top: position = CGPoint(x: center.x + midpoint * host.width, y: center.y - host.height / 2)
        case .bottom: position = CGPoint(x: center.x + midpoint * host.width, y: center.y + host.height / 2)
        }
        return Capsule()
            .fill(Color.accentColor)
            .frame(width: placement.edge.isVerticalEdge ? 4 : length,
                   height: placement.edge.isVerticalEdge ? length : 4)
            .position(position)
            .accessibilityLabel("可穿越邊界")
    }
}

extension AppDelegate {
    func showRemoteControlChooseWindow() {
        if RemoteControlChooseWindow == nil {
            let size = CGSize(width: 800, height: 620)
            let origin = CGPoint.zero
            
            let window = NSWindow(
                contentRect: NSRect(origin: origin, size: size),
                styleMask: [.titled, .closable, .resizable],
                backing: .buffered,
                defer: false)
            
            window.title = "遠端控制"
            window.minSize = CGSize(width: 740, height: 600)
            window.level = .floating
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: RemoteControlChooseView(appDelegate: self))
            remoteControlChooseWindowDelegate = RemoteControlChooseWindowDelegate(appDelegate: self)
            window.delegate = remoteControlChooseWindowDelegate
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary,.stationary]
            
            window.center()
            RemoteControlChooseWindow = window
        }
        
        RemoteControlChooseWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        isProgrammaticallyClosingRemoteControlWindow = false
    }
    
    func closeRemoteControlChooseWindow(){
        isProgrammaticallyClosingRemoteControlWindow = true
        RemoteControlChooseWindow?.close()
    }
    
}

final class RemoteControlChooseWindowDelegate: NSObject, NSWindowDelegate {
    weak var appDelegate: AppDelegate?

    init(appDelegate: AppDelegate) {
        self.appDelegate = appDelegate
    }

    func windowWillClose(_ notification: Notification) {
        appDelegate?.RemoteControlChooseWindow = nil
        // Keep discovered TCP connections available for hotkey and edge handoff.
        RemoteBoundaryController.shared.endConfiguration()
    }
}
