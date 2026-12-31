import SwiftUI
import AppKit

struct AgentActivitySettings: View {
    @AppStorage(InteractionPreferences.agentCompact) private var showStatus = true
    @AppStorage(IslandNotificationPreferences.agentEnabledKey) private var showNotifications = true
    @State private var showCodexSetup = false
    @State private var feedback: String?

    private var executable: URL? { Bundle.main.executableURL }

    var body: some View {
        Form {
            Section("顯示") {
                Toggle("顯示 Agent 任務狀態", isOn: $showStatus)
                VStack(alignment: .leading, spacing: 4) {
                    Text("狀態光圈顏色")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Text("藍色旋轉高光：執行中 · 黃色呼吸光圈：要求核准命令（待核准） · 綠色：已完成 · 橘紅：已中斷")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Toggle("顯示本機 Agent 通知", isOn: $showNotifications)
                    .onChange(of: showNotifications) { _, _ in
                        IslandNotificationMonitor.shared.appFilterChanged.send(())
                    }
                Button("發送測試通知", action: sendTestNotification)
                    .disabled(!showNotifications)
            }

            Section("連接本機 Agent") {
                Text("只要能在這台 Mac 執行命令，任何 Agent 都能回報任務或發送通知。雲端 Agent 需要已連線的本機執行工具。")
                    .foregroundStyle(.secondary)
                Text("把使用說明貼給你的 Agent，再請它發送一則測試通知。指令會使用這一份 DynamicHelper 的 App 路徑。")
                Button("複製給 Agent 的使用說明", action: copyAgentGuide)
                    .disabled(executable == nil)
            }

            Section("自動回報") {
                DisclosureGroup("Codex Hooks（選用）", isExpanded: $showCodexSetup) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("1. 複製設定並存入 ~/.codex/hooks.json。如果已有 hooks，把項目合併到原有的 hooks 物件，並更新先前的 DynamicHelper 項目。")
                        Text("2. 在 Codex 桌面版的「設定 → Hooks」或 CLI 的 /hooks 審核並信任這三個 hooks。")
                        Text("3. 開啟本機任務。移動 DynamicHelper 後，重新產生設定並更新其中的執行路徑。")
                        Button("複製 Codex Hooks 設定", action: copyHookConfiguration)
                            .disabled(executable == nil)
                    }
                    .padding(.vertical, 4)
                }
            }
            if let feedback {
                Text(feedback)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Agent 整合")
    }

    private func copyAgentGuide() {
        guard let executable else { return }
        let command = AgentActivityCLI.shellCommand(executable: executable)
        copy("""
            我在這台 Mac 使用 DynamicHelper。你可以用以下本機指令回報任務或發送通知。
            請把 MyAgent 換成你的名稱，並給每個任務一組獨立的工作階段和回合識別碼。同一任務後續更新時沿用這組識別碼。

            請先確認你使用的工具是否支援本機生命週期 hooks 或類似的事件回呼。若支援且你有權修改設定，請依該工具的官方方式自行設定，保留我原有的 hooks，並確認 DynamicHelper 能收到事件。
            將工作開始、要求核准命令／等待人工確認、回合結束和中斷分別對應到下方的 running、waiting（或 task request）、ended、interrupted 指令，沿用同一任務的識別碼。只設定工具有明確提供的事件。如果工具需要我審核或信任新的 hook，請告訴我在哪裡確認。
            如果你的環境沒有這類機制，或目前無法設定，就在工作開始、要求核准命令、結束或中斷時直接執行對應指令。有具體成果時，可以另外發送附摘要的完成通知。
            若 DynamicHelper 無法自動辨識你的 App 圖示，可在指令最後加上 --icon '/Applications/MyAgent.app' 或 Bundle ID。
            若你知道本機 Agent 程序的 PID，可在 running、waiting 或 task request 指令後加上 --pid AGENT_PID。請使用實際執行任務的 Agent 程序，避免使用只負責發送指令的短命 shell。DynamicHelper 會在該程序退出後收起狀態。若無法提供 PID，狀態會在最後一次更新後 30 分鐘收起。長任務請在到期前用相同識別碼重新回報目前狀態。

            啟動任務或更新說明（藍色旋轉高光環）：
            \(command) task update MyAgent my-session my-turn running '正在檢查版面'

            要求核准命令或等待人工確認（黃色呼吸光圈；task request 等同 task update ... waiting，核准後請再呼叫一次 running 切回藍色執行中）：
            \(command) task request MyAgent my-session my-turn '要求執行指令：git push'

            任務結束或中斷（綠色／橘紅色圈）：
            \(command) task update MyAgent my-session my-turn ended '版面檢查完成'
            \(command) task update MyAgent my-session my-turn interrupted '任務已中斷'

            送一則附摘要的瀏海通知：
            \(command) notification send MyAgent '任務完成' '版面檢查已通過'
            """, confirmation: "已複製 Agent 使用說明。")
    }

    private func copyHookConfiguration() {
        guard let executable else { return }
        do {
            let configuration = try AgentActivityCLI.codexHookConfiguration(executable: executable)
            copy(configuration, confirmation: "已複製 Codex Hooks 設定。")
        } catch {
            feedback = "無法產生 Codex Hooks 設定。"
        }
    }

    private func sendTestNotification() {
        do {
            try AgentActivityInbox.publish(AgentNotificationRequest(source: "DynamicHelper", title: "Agent 通知測試",
                                                                    message: "這是一則本機 Agent 通知。"))
            feedback = "測試通知已送出。"
        } catch {
            feedback = "無法送出測試通知。"
        }
    }

    private func copy(_ text: String, confirmation: String) {
        let board = NSPasteboard.general
        board.clearContents()
        feedback = board.setString(text, forType: .string) ? confirmation : "無法寫入剪貼簿。"
    }
}
