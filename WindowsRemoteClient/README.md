# DynamicHelper Remote Client (Windows)

[DynamicHelper 專案首頁](../README.zh-Hant.md)

供 macOS **DynamicHelper** 遠端操控 Windows 電腦的原生 C++20 Win32 用戶端，**支援控制 Windows 開機登入畫面（Winlogon）、鎖定畫面、UAC 提示視窗與一般使用者桌面**。

---

## 為什麼能控制 Windows 登入畫面與 UAC？

Windows 基於 **Session 0 Isolation** 與 **Desktop Isolation / UIPI** 安全機制，一般使用者程式無法對登入畫面（`winsta0\Winlogon`）或 UAC 視窗送出鍵盤滑鼠事件。

本程式採用原生雙層服務架構（與 TeamViewer / Parsec / RustDesk 相同原理）：

1. **Session 0 系統服務（`DynamicHelperRemoteService`）**
   - 以 `NT AUTHORITY\SYSTEM`、開機自動啟動（`SERVICE_AUTO_START`）方式執行，在使用者尚未登入前即開始運作。
   - 監聽 `SERVICE_CONTROL_SESSIONCHANGE` 與 `WTSGetActiveConsoleSessionId()`，自動複製 `SYSTEM` Primary Token 並設定 `TokenSessionId` 與 `TokenUIAccess`，透過 `CreateProcessAsUserW` 在目前實體主控台 Session 啟動背景 Agent。
   - 若發生切換使用者、登出或 Agent 意外結束，服務會自動遷移或重啟 Agent。

2. **Console Session Agent（`DynamicHelperRemote.exe --agent`）**
   - 在目前主控台 Session 中以 `SYSTEM` 權限執行，並將所有輸入注入獨立於一條**完全不建立視窗與 Hook 的背景工作執行緒**（`InputInjector`）。
   - 透過 `OpenInputDesktop` + `SetThreadDesktop` 即時偵測並自動切換桌面（`Winlogon` ↔ `Default` ↔ `Screen-saver`），搭配硬體掃描碼 `SendInput`（`KEYEVENTF_SCANCODE`），確保在登入畫面、鎖定畫面、UAC 提權視窗、中文注音/日文等各類輸入法與全螢幕遊戲中都能精準操控。
   - 支援在 `Winlogon` 畫面按下 `Ctrl + Option(Alt) + Forward Delete` 透過 `sas.dll` 的 `SendSAS(FALSE)` 喚起 `Ctrl+Alt+Del` 登入提示。
   - 斷線時自動釋放所有按住中的按鍵與滑鼠按鈕，避免卡鍵。

---

## 與 macOS DynamicHelper 的通訊協定

macOS 端的對應實作見 [NetWork.swift](../DynamicHelper/componet/RemoteControl/NetWork.swift)、[RemoteInputInterceptor.swift](../DynamicHelper/componet/RemoteControl/RemoteInputInterceptor.swift) 與 [keycodeTrans.swift](../DynamicHelper/componet/RemoteControl/keycodeTrans.swift)：

| 通道 | 連接埠 | 用途 |
|---|---|---|
| UDP 廣播探索 | `53863` | 接收 Mac 發出的 `"Remote Control is finding other computer"` 廣播並取得 Mac IPv4 |
| TCP 控制連線 | `59620` | `computerInfo:` 握手、鍵盤／滑鼠／滾輪事件、剪貼簿與檔案拖曳區同步指令 |
| TCP 檔案串流 | `59620` | 使用獨立 TCP 連線傳輸檔案內容 |
| UDP 滑鼠移動（選用） | `59621` | 雙方支援且能使用區網介面時，傳送 `DHMV` 滑鼠移動封包 |

---

## 編譯方式

### 方式一：在 Windows 上一鍵編譯（MSVC，推薦）
1. 安裝 **Visual Studio 2022** 或 **Visual Studio Build Tools**（勾選「使用 C++ 的桌面開發」）。
2. 開啟 **x64 Native Tools Command Prompt for VS 2022**。
3. 進入 `WindowsRemoteClient` 資料夾並執行：
   ```bat
   build_msvc.bat
   ```
   會在 `build\DynamicHelperRemote.exe` 產生**零外部依賴的單一可執行檔**（靜態連結 CRT）。

### 方式二：在 Windows 上用 CMake 編譯
```bat
cmake -B build -A x64
cmake --build build --config Release
```

### 方式三：在 macOS 上直接交叉編譯出 Windows `.exe`（MinGW-w64）
```bash
brew install mingw-w64
./build_mingw.sh
```

---

## 安裝為開機服務（含系統列 UI 與登入畫面控制）

1. 在 Windows 上對 **`install_service.bat`** 按右鍵 → **以系統管理員身分執行**。
2. 腳本會自動完成：
   - 複製 `DynamicHelperRemote.exe` 至 `%ProgramFiles%\DynamicHelperRemote\`
   - 安裝並啟動 `DynamicHelperRemoteService`（`LocalSystem`、開機自動啟動、失敗自動重啟）
   - 註冊登入自動啟動系統列圖示（`HKLM\...\Run` → `DynamicHelperRemote.exe --tray --minimized`），在桌面建立 **`DynamicHelper Remote`** 捷徑，並在安裝完成後立即開啟狀態與設定視窗
   - 授權一般使用者可直接啟動／停止該服務（點「完全退出」或雙擊桌面捷徑重開皆免跳 UAC）
   - 設定 Windows 群組原則登錄檔 `SoftwareSASGeneration = 1`（允許服務觸發 `Ctrl+Alt+Del`）
   - 新增 Windows 防火牆規則（允許入站 UDP `53863` / `59621` 與出站 TCP `59620`，適用 `profile=any`）
3. 在 Mac 的 DynamicHelper 點擊遠端遙控圖示（或按 `⌃⌥⌘U`），就會自動偵測到 Windows 電腦，就算 Windows 停在開機鎖定／登入畫面也能直接滑動解鎖並輸入 PIN / 密碼！
4. 如需移除服務，請以系統管理員身分執行 **`uninstall_service.bat`**（會一併清除桌面捷徑、開機自啟與防火牆規則）。

---

## 系統列 UI、畫面中上懸浮膠囊提示與檔案傳輸

共享檔案拖曳區及 CopyBook 同步需要兩端使用相互對應的新版。連線時，Windows 用戶端可能收到 Mac 檔案架上的項目與最多 20 筆近期 CopyBook 文字。請在受信任的區域網路使用，並避免將服務的連接埠開放到網際網路。

- **開啟方式**：雙擊桌面的 **`DynamicHelper Remote`** 捷徑（或直接雙擊 `DynamicHelperRemote.exe`），或點擊右下角 Windows 系統列（System Tray）的圖示（綠燈＝已連線 Mac，藍燈＝等待連線）。若先前已完全退出，雙擊桌面捷徑會自動重新啟動背景服務並開啟視窗。
- **畫面中上動態膠囊與檔案／剪貼簿抽屜**：
  - 螢幕中上方常駐迷你膠囊（顯示連線狀態與同步檔案數）；收到檔案、剪貼簿或開始被控制時會平滑展開為通知膠囊停留 **3～4 秒**後自動收起。
  - **點擊上方膠囊（或點擊系統列圖示）**會展開深色圓角抽屜，包含「**檔案拖曳區**」與「**剪貼簿**」兩個分頁：
    - **Mac 動態島 → Windows 拖出**：把檔案拖進 Mac 動態島檔案區後，自動同步至 Windows 檔案區（`C:\ProgramData\DynamicHelperRemote\ShelfFiles\<UUID>\`），直接在 Windows 抽屜**按住檔案就能透過原生 COM `DoDragDrop` 拖到桌面、檔案總管或支援檔案拖放的 App**（雙擊或右鍵亦可複製）。
    - **Windows → Mac 動態島**：把 Windows 檔案拖到上方膠囊、抽屜或設定視窗，會立即串流同步到 Mac 動態島的檔案拖曳區；可從任一端同步移除或清空項目。Mac 上請使用右鍵選單的「移除」。
    - **剪貼簿雙向同步**：同步近期文字紀錄和新複製的文字。Windows 剪貼簿分頁可點選項目複製使用。
- **雙向檔案剪貼簿（使用獨立 TCP 連線串流傳輸）**：
  - Mac Finder 按 `⌘C` 複製檔案切進 Windows 後自動下載並寫入 Windows `CF_HDROP` 剪貼簿（按 `Ctrl+V` 貼上）；Windows 檔案總管按 `Ctrl+C` 複製檔案也會同步至 Mac 剪貼簿與 CopyBook（支援檔案與資料夾，每批最多 1,024 個傳輸項目、總量上限 2 GiB）。
- **完全退出 vs 縮小至系統列**：
  - 按右上角 `✕` 或「縮小至系統列」只會隱藏視窗，背景 `SYSTEM` 服務與登入畫面控制不受影響。
  - 點視窗內的 **「完全退出程式（停止服務）」** 或對系統列圖示按右鍵選 **「完全退出程式（停止背景服務）」**，會連同背景服務與 Agent 一併停止並完全結束程式。
- **桌面捷徑**：安裝時自動建立於桌面；若誤刪也可在視窗內或系統列右鍵點 **「建立桌面捷徑」** 一鍵還原。
- **即時生效**：在視窗中修改 **Mac 區網 IP**、**優先綁定實體區網**、**交換 Command 與 Ctrl**、**滑鼠／滾輪靈敏度**、**剪貼簿同步** 等選項並點「儲存並立即套用」，會直接寫入 `C:\ProgramData\DynamicHelperRemote\config.json` 並通知背景 `SYSTEM` Agent 熱重載，無需重啟服務。

---

## 兩台電腦開 VPN（同路由器）連線說明

當兩台電腦連在同一個 Wi-Fi／有線路由器，但其中一台或兩台都開啟了 VPN 時，UDP `255.255.255.255` 廣播或 TCP 路由經常會被 VPN 虛擬網卡吃掉。本程式內建三層 VPN 繞過機制：

1. **自動綁定實體區網網卡（`preferPhysicalLan: true`，預設開啟）**
   - 透過 Windows `GetAdaptersAddresses` 自動過濾 Wintun / WireGuard / TAP / TUN / OpenVPN / Clash / Tailscale / NordLynx 等虛擬網卡，只從實體 Wi-Fi／乙太網路卡的區網 IP 進行 `bind()` 連線，強制封包走路由器內網而不是 VPN 通道。
2. **固定 Mac 區網 IP / `.local` 直連（`macHost`）**
   - 若 Mac 開啟 VPN 導致 UDP 探索廣播送不出來，直接在系統列 UI 的 **「Mac 區網 IP / 主機名稱」** 填入 Mac 的路由器區網 IP（例如 `192.168.1.25`，可在 Mac「系統設定 → 網路 → 詳細資訊」查看）或 `你的Mac名稱.local`，即可每 1.5 秒自動直連 TCP `59620`，完全不依賴 UDP 廣播。
3. **自動記住上次連線的 Mac 區網 IP**
   - 只要成功連線過一次，程式會將該 Mac 區網 IP 記在 `C:\ProgramData\DynamicHelperRemote\last_mac.txt`；之後即使其中一邊開了 VPN 擋掉廣播，Windows 仍會優先嘗試直連該實體區網 IP。

> **重要提醒**：無論是 Mac 或 Windows 上的 VPN 軟體（如 NordVPN、Surfshark、ExpressVPN、Mullvad、WireGuard、Clash 等），請確認已開啟 **「允許區域網路連線 / Allow LAN / Local Network Access」**，避免 VPN 內建 Kill Switch 封鎖同路由器的私有區網封包。

---

## 設定檔欄位（`C:\ProgramData\DynamicHelperRemote\config.json`）

也可透過系統列 UI 直接調整，或手動編輯 `config.json`：

- `macHost`：Mac 的區網 IP（如 `192.168.1.25`）或 `.local` 主機名稱；留空代表使用自動廣播探索＋上次記憶 IP
- `preferPhysicalLan`：設為 `true`（預設）會在連往同網段區網 IP 時強制綁定實體 Wi-Fi／乙太網卡，繞過 VPN 虛擬網卡
- `mouseSensitivity`：滑鼠靈敏度倍率（預設 `1.0`）
- `scrollSensitivity` / `invertScroll`：滾輪速度與反轉方向
- `swapCommandAndControl`：設為 `true` 可讓 Mac 的 `⌘` 對應 Windows 的 `Ctrl`（方便延續 `⌘C` / `⌘V` 習慣）
- `syncClipboardToWindows` / `syncClipboardToMac`：控制一般桌面上的 Windows 系統文字剪貼簿讀寫。現行版本仍可能接收並保存 Mac 的 CopyBook 歷史至 Windows 抽屜
- `enableCtrlAltDelSAS`：是否允許 `Ctrl + Alt + Forward Delete` 觸發 Windows SAS

---

## 疑難排解與日誌

- 日誌位置：`C:\ProgramData\DynamicHelperRemote\remote.log`（自動上限 2 MB 輪替，也可在系統列 UI 點「開啟連線日誌」）
- 檢查服務狀態：`DynamicHelperRemote.exe --status`
- 開啟系統列 UI：`DynamicHelperRemote.exe --tray`（或直接雙擊執行檔）
- 前景除錯模式（僅限目前桌面）：`DynamicHelperRemote.exe --console`
- 若 Mac 找不到 Windows：請確認兩台裝置在**同一個區域網路路由器下**、VPN 已開啟「允許區域網路（Allow LAN）」，並在 Windows 系統列 UI 填入 Mac 的區網 IP。
