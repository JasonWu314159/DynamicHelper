# DynamicHelper — Mac 動態島

[官方網站](https://jasonwu314159.github.io/DynamicHelper/zh-hant/) · [English](README.en.md) · [繁體中文](README.zh-Hant.md)

DynamicHelper 把 iPhone 風格的動態島帶到 Mac。把游標移到螢幕頂端，就能控制音樂、查看剪貼簿歷史，或拖放檔案暫存。

**用 Mac 鍵盤和滑鼠控制 Windows 電腦。** 在同一個區域網路上搭配 Windows 用戶端使用「通用控制」，就能把游標移過螢幕邊緣切換電腦，並共享檔案與剪貼簿內容。

需要 macOS 15 或更新版本。[下載 Mac 版](https://github.com/JasonWu314159/DynamicHelper/releases/latest) · [設定 Mac 與 Windows 通用控制](#連線到-windows) · [從原始碼編譯](#在-mac-上編譯與執行)

## 功能

| 功能 | 用途 |
| --- | --- |
| 音樂與電源 | 查看目前播放的內容、控制播放、顯示音訊視覺化與充電狀態。 |
| CopyBook 剪貼簿 | 瀏覽、釘選與貼上文字、連結、圖片及檔案等歷史項目。 |
| 檔案拖曳區 | 把檔案拖進動態島暫存、用「快速查看」預覽，或透過 AirDrop 分享。 |
| 硬體儀表板 | 查看 CPU、GPU、記憶體、磁碟、網路、電池與感測器資訊。 |
| 時鐘與行程 | 設定倒數計時，並在授權後查看行事曆事件與提醒事項。 |
| 通知佇列 | 在動態島顯示指定 App 的通知。通知佇列和訊息預覽都須自行開啟。 |
| 智慧助理 | 使用 Apple 的本機模型摘要、翻譯、解釋文字與程式碼，或直接提問。 |
| 通用控制（Windows） | 用 Mac 的鍵盤與滑鼠操作 Windows。可排列螢幕、讓游標跨界，並共享檔案與剪貼簿內容。 |

## 在 Mac 上編譯與執行

App 的最低部署目標為 macOS 15.0，建議使用 Xcode 16.4 或更新版本。若要編入本機 AI 功能，請使用含 Foundation Models SDK 的 Xcode 26 或更新版本。使用本機 AI 時，需在支援的 Mac 上執行 macOS 26 或更新版本，並啟用 Apple Intelligence。

```bash
git clone https://github.com/JasonWu314159/DynamicHelper.git
cd DynamicHelper
open DynamicHelper.xcodeproj
```

1. 在 Xcode 選擇 **DynamicHelper** scheme 和 **My Mac**，等待 Swift 套件解析完成。
2. 若 Xcode 要求設定簽署，請在 DynamicHelper target 的 **Signing & Capabilities** 選擇自己的團隊。
3. 按 **⌘R** 執行，可從選單列圖示開啟設定。

部分功能使用 macOS 私有 API，系統更新後可能影響相容性。

### 選用權限

- **通用控制（Windows）**需要連線設定視窗所列的輸入權限。
- **時鐘與行程**會在你啟用對應檢視時要求行事曆或提醒事項權限。
- **音訊視覺化**可能要求系統音訊擷取權限。
- **通知佇列**讀取系統通知時可能需要完整磁碟取用。預設關閉訊息預覽。

## 本機 Agent 整合

在 DynamicHelper 的 **設定 → Agent 整合** 可分別開關任務狀態與 Agent 通知、發送測試通知，或複製使用說明給任何能在這台 Mac 執行命令的 Agent。

本機 Codex 也能選用 Hooks 自動回報任務。可從設定複製 Hooks，或用 App 內的執行檔產生設定。把以下路徑換成你的 App 實際位置。

```bash
dynamichelper="$HOME/Applications/DynamicHelper.app/Contents/MacOS/DynamicHelper"
"$dynamichelper" codex-hooks
```

把產生的三個 hooks 加到 `~/.codex/hooks.json`。若已有其他 hooks，請將三個項目合併到原有的 `hooks` 物件。在 Codex 桌面版的 **設定 → Hooks** 或 CLI 的 `/hooks` 審核並信任設定，再開啟本機任務。App 移動後，需要更新 hook 指令中的路徑。

瀏海會自動讀取 Agent 的 App 圖示（也可用 `--icon` 指定 App 路徑、圖片或 Bundle ID），並以狀態光圈顯示 **執行中**（藍色旋轉白色高光環）、**待核准／要求核准命令**（黃色呼吸光圈）、**已結束**（綠色）或 **已中斷**（橘紅）。結束和中斷會短暫顯示。Hooks 只傳回合識別碼及狀態。也可以從命令列回報任務與可選摘要。瀏海有空間顯示文字時，摘要會出現在狀態下方。

```bash
"$dynamichelper" task update Demo local demo-1 running "正在處理資料"
"$dynamichelper" task request Demo local demo-1 "要求執行指令：git push"
"$dynamichelper" task update Demo local demo-1 running "已核准，繼續執行"
"$dynamichelper" task update Demo local demo-1 ended
```

本機 agent 也可以主動送出完成摘要或提醒。這些通知使用動態島的通知佇列，可在 Agent 整合設定關閉「顯示本機 Agent 通知」。macOS 的通知設定可以另外控制。

```bash
"$dynamichelper" notification send Codex "任務完成" "版面檢查與測試已通過"
```

## 連線到 Windows

1. 將兩台電腦連到同一個受信任的區域網路，下載並安裝 [DynamicBridge Windows x64 用戶端](https://github.com/JasonWu314159/DynamicBridge/releases/latest)。
2. 從 Mac 動態島開啟通用控制，或按 **⌃⌥⌘U**，然後選擇 Windows 電腦。若要讓游標跨界，請啟用該功能並調整螢幕排列。
3. 控制 Windows 時，按 **⌥⌘Esc** 或 **⌃⌥⌘U** 即可返回 Mac。

共享檔案拖曳區與 CopyBook 文字同步需要兩端使用相互對應的新版。現行版本可能在 Windows 用戶端連線時立即同步檔案架上的項目和近期 CopyBook 文字。請僅在受信任的區域網路使用，並避免將連接埠對外開放。

## GitHub 軟體更新

發布與簽章設定請見 [RELEASING.md](RELEASING.md)。

## 授權

DynamicHelper 為個人用途開發，歡迎在非商業用途下使用、修改與分享。
