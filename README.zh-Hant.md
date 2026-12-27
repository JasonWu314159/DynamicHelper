# DynamicHelper

[English](README.en.md) · [繁體中文](README.zh-Hant.md)

![DynamicHelper App 圖示](icon_512x512.png)

DynamicHelper 把 iPhone 的動態島帶到 macOS。把游標移到螢幕頂端，就能使用音樂控制、剪貼簿歷史、檔案拖曳區與系統工具。視窗會依螢幕調整位置與大小，並支援 macOS 桌面空間（Spaces）。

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
| Windows 遠端控制 | 用 Mac 的鍵盤與滑鼠操作 Windows。可排列螢幕、讓游標跨界，並共享檔案與剪貼簿內容。 |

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

- **Windows 遠端控制**需要連線設定視窗所列的輸入權限。
- **時鐘與行程**會在你啟用對應檢視時要求行事曆或提醒事項權限。
- **音訊視覺化**可能要求系統音訊擷取權限。
- **通知佇列**讀取系統通知時可能需要完整磁碟取用。預設關閉訊息預覽。

## 連線到 Windows

1. 將兩台電腦連到同一個受信任的區域網路，依照 [Windows 用戶端指南](WindowsRemoteClient/README.md) 編譯並安裝 x64 用戶端。
2. 從 Mac 動態島開啟遠端控制，或按 **⌃⌥⌘U**，然後選擇 Windows 電腦。若要讓游標跨界，請啟用該功能並調整螢幕排列。
3. 控制 Windows 時，按 **⌥⌘Esc** 或 **⌃⌥⌘U** 即可返回 Mac。

共享檔案拖曳區與 CopyBook 文字同步需要兩端使用相互對應的新版。現行版本可能在 Windows 用戶端連線時立即同步檔案架上的項目和近期 CopyBook 文字。請僅在受信任的區域網路使用，並避免將連接埠對外開放。

## GitHub 軟體更新

發布與簽章設定請見 [RELEASING.md](RELEASING.md)。

## 授權

DynamicHelper 為個人用途開發，歡迎在非商業用途下使用、修改與分享。
