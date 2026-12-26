# 給 Codex 的 macOS 端對接與 VPN 區網穿透報告

> **撰寫方**：`WindowsRemoteClient/` 側（已實作 Windows 系統列 UI、實體網卡 `bind()` + `IP_UNICAST_IF` 強制走實體網卡與 VPN 直連）  
> **實際使用情境**：使用者 **Windows 端幾乎常駐開啟清大校網 VPN**（如 FortiClient / SSL VPN / OpenVPN 等），**Mac 端偶爾開 VPN、多數時候未開**，兩台電腦位於同一個路由器下。  
> **目標修改範圍**：僅限 `DynamicHelper/componet/RemoteControl/`（請勿修改 `WindowsRemoteClient/`）  
> **相容性結論**：現行基礎協定（`computerInfo` + `udpPort`、`TCP_NODELAY`、18-byte `DHMV` Binary UDP、`release:` 保活、`modifierPressed`、`buttonNumber`、`scrollDeltaX/Y`）**已 100% 對接完成**；針對上述情境，macOS 端建議補強以下 **4 項**（其中 **P1** 對日常「Windows 常駐清大 VPN、Mac 未開」最直接有感，**P0** 確保 Mac 偶爾也開 VPN 時不斷線／不掉滑鼠）。

---

## 一、Windows 端已完成的新能力（供對齊上下文）

Windows 端（`WindowsRemoteClient/`）目前具備：
1. **實體區網網卡自動綁定（`src/LanHelper.h`）**：透過 `GetAdaptersAddresses` 過濾 Wintun / WireGuard / TAP / TUN / OpenVPN / Clash / Tailscale / NordLynx 等虛擬網卡，連往同網段 Mac IP 時自動 `bind()` 實體 Wi-Fi／乙太網卡 IP，避免出站 TCP 被 Windows VPN 吃掉。
2. **無需廣播的固定 IP / 記憶 IP 直連（`src/NetworkClient.h`）**：
   - 使用者可在 Windows 系統列 UI 填入 `macHost`（Mac 的區網 IP 或 `.local` 主機名稱）。
   - 只要成功連線過一次，Windows 也會把上次 Mac 區網 IP 存入 `C:\ProgramData\DynamicHelperRemote\last_mac.txt`。
   - 未連線時，Windows 會每 **1.5 秒**主動從實體網卡對 `macHost`（或記憶 IP）嘗試直連 TCP `59620`。
3. **二進位 UDP 輸入防偽（`src/NetworkClient.h:udpInputLoop`）**：Windows 端 UDP `59621` **只接收來源 IP 等於目前 TCP 連線的 `connectedIP_` 的封包**（防區網干擾）。

---

## 二、macOS 端需要修改的 4 個項目（依優先級排序）

### P0（必須）1. `NetWork.swift`：`UDPBroadcaster.sendBroadcast` 在開 VPN 時會被 `utun*` 吞掉

**現況問題**（`DynamicHelper/componet/RemoteControl/NetWork.swift` 約 L42-L67）：
- 目前 `sendBroadcast` 建立一個**未綁定介面**的 UDP socket，且只送一次 `255.255.255.255`。
- 當 Mac 連上 VPN（`utun*` 接管預設路由）時，macOS 會把未指定介面的 `255.255.255.255` 導往 VPN 介面或直接失敗，導致 Windows 永遠收不到廣播。

**建議修改**：
1. 寫一個共用輔助函式列舉 macOS 上所有作用中的**實體 IPv4 區網介面**（透過 `getifaddrs`）：
   - 必須具備 `IFF_UP` 與 `IFF_RUNNING`（排除 `IFF_LOOPBACK`、`IFF_POINTOPOINT`）。
   - 介面名稱排除：`lo0`、`awdl*`、`llw*`、`utun*`、`ipsec*`、`ppp*`、`tap*`、`tun*`、`pdp_ip*`、`ap*`（保留 `en*` 與有效區網橋接）。
   - 排除 APIPA（`169.254.0.0/16`）與 loopback（`127.0.0.0/8`）。
   - 同時取得每個介面的 `ifIndex = if_nametoindex(name)`、`ipv4`、`netmask`，並計算**子網定向廣播位址** `directedBroadcast = (ip & mask) | ~mask`（例如 `192.168.1.255`）。
2. 在 `sendBroadcast` 中，對**每一個實體區網介面**設定：
   ```swift
   var ifIndex = UInt32(iface.index)
   setsockopt(sock, IPPROTO_IP, IP_BOUND_IF, &ifIndex, socklen_t(MemoryLayout<UInt32>.size))
   ```
   然後依序送出到 `directedBroadcast`（如 `192.168.1.255:53863`）與 `255.255.255.255:53863`。
3. 這樣即使 Mac 開著全通道 VPN（只要 VPN 開啟 Allow LAN），廣播封包仍會強制從 `en0`/`en1` 實體網卡送往家用路由器，Windows 端立刻就能收到！

---

### P0（必須）2. `NetWork.swift`：`SocketServer.sendFastInput`（UDP `59621`）在開 VPN 時會走錯網卡或來源 IP 不符

**現況問題**（`DynamicHelper/componet/RemoteControl/NetWork.swift` 約 L152、L472-L497）：
- `SocketServer` 共用一顆未綁定介面的 `udpFD = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)`。
- 當 Mac 開啟 VPN 時，即使 Windows 透過實體區網連上了 Mac 的 TCP `59620`（例如連到 `en0` 的 `192.168.1.25`），後續 `sendto(udpFD, ..., 192.168.1.50:59621)` 有兩種風險：
  1. 封包被 VPN 路由表導進 `utun*` 被黑洞掉（`sendto` 甚至可能回傳成功，不會觸發 TCP fallback，導致**滑鼠完全不動但鍵盤有效**！）。
  2. 就算送出，若來源 IP 變成 `utun*` 的虛擬 IP 而非 `192.168.1.25`，Windows 端 `udpInputLoop` 為了安全會把非 `connectedIP_` 的 UDP 封包直接丟棄！

**建議修改**：
1. 在 `SocketServer.run` `accept()` 取得 `clientFD` 後，呼叫 `getsockname(clientFD, ...)` 取得這條 TCP 連線在 Mac 本機端的 IPv4 位址，並比對 `getifaddrs` 查出對應的**本機介面索引 `localInterfaceIndex: UInt32`**（存進 `ClientInfo`）。
2. 傳送 `sendFastInput` 時，使用已綁定該介面 `IP_BOUND_IF = client.localInterfaceIndex`（或同介面快取 UDP socket）的 socket 送出 `DHMV` 封包：
   - 若 `localInterfaceIndex > 0`，確保 UDP 封包一定從與 TCP **同一張實體網卡**（同一本機區網 IP）送出，100% 繞過 VPN 且來源 IP 與 TCP 完全一致。
   - 若有多網卡／切網卡，按 `localInterfaceIndex` 快取對應 UDP socket（或每次 `setsockopt(IP_BOUND_IF)`）即可，成本極低。

---

### P1（強烈建議）3. `RemoteInputInterceptor.swift` + `NetWork.swift`：啟動即被動監聽 TCP `59620` + 消除 50ms `poll()` 喚醒

**現況問題**：
1. **被動直連被擋住**（`RemoteInputInterceptor.swift` 約 L530-L534）：
   - 目前只有當 `boundary.configuration.enabled && boundary.configuration.target != nil` 時，App 啟動才會呼叫 `startFoundOtherComputer()` 建立並啟動 `SocketServer`。
   - 如果使用者還沒開啟「滑鼠跨界」或還沒打開選擇視窗，Mac 端 TCP `59620` 根本沒有在 listen，導致 Windows 端的 **1.5 秒自動直連（`macHost` / `last_mac.txt`）** 在 Mac 開 App 後不會自動連上（Windows 系統列圖示會一直顯示藍燈等待）。
2. **24/7 常駐耗電優化**（`NetWork.swift` 約 L221-L224）：
   - 目前 `SocketServer.run()` 使用 `poll(&listenerPoll, 1, 50)` 每 50ms 輪詢喚醒一次（每秒 20 次 CPU wakeups）。DynamicHelper 預期是 24/7 常駐 App，如果改成背景常駐監聽，應該避免 50ms 空轉喚醒。

**建議修改**：
1. 在 `RemoteInputInterceptor` 拆出 `ensureServerListening()`（只啟動 `SocketServer` 監聽 TCP `59620`，**不發送 UDP 廣播**），並於 `AppDelegate.SetShortCutKey()` 啟動時就呼叫 `ensureServerListening()`。
   - 這樣只要 Mac 的 DynamicHelper 開著，Windows 端靠 `macHost` 或 `last_mac.txt` 就能在背景無感自動連線，按下 `⌃⌥⌘U` 即可 **0ms 立即接管**。
2. 將 `SocketServer.run()` 的 50ms `poll` 改成 **self-pipe wakeup（`pipe()` + `poll([serverFD, wakeReadFD], 2, -1)`）** 或 **`DispatchSource.makeReadSource(fileDescriptor: serverFD)`**：
   - 閒置時 **0 wakeups/sec、0.0% CPU**；呼叫 `stop()` 時寫入 1 byte 到 `wakeWriteFD` 就能毫秒級喚醒並乾淨關閉 `serverFD`。

---

### P2（便利性）4. `RemoteControl.swift` + `NetWork.swift`：在視窗側邊欄顯示 Mac 實體區網 IP（一鍵複製）

**現況問題**：
- `NetWork.swift` 底部（約 L530）已經有一個未使用的 `private func getLocalIPv4Address() -> String?`（且它目前沒過濾 `llw*`、`ipsec*`、`ppp*`、`169.254.x.x`，也沒有優先挑實體 `en0`/`en1`）。
- `RemoteControlChooseView.deviceSidebar`（`RemoteControl.swift` 約 L262）目前只顯示靜態的 `Label("區域網路連線", systemImage: "network")`。

**建議修改**：
- 共用 P0 的實體區網介面列舉函式，在 `deviceSidebar` 底部顯示 Mac 目前的實體區網 IP（例如 `本機區網：192.168.1.25`，點擊可直接複製到剪貼簿，若偵測不到則顯示 `未偵測到實體區網`）。
- 這樣當使用者在雙邊開 VPN 時，可以直接從 Mac 視窗點一下複製 IP，貼進 Windows 系統列 UI 的「Mac 區網 IP」欄位。

---

## 三、無需更動的部分（已確認與 Windows 端完全相容）

以下部分已檢查過 Codex 的實作，**與 `WindowsRemoteClient` 完全一致，無需再改**：
- `computerInfo:` JSON 握手與 `udpPort` 解析（`NetWork.swift:329-340`）
- 18-byte `DHMV` Big-Endian Binary UDP 封包編碼（`NetWork.swift:71-112`）
- `TCP_NODELAY`、`SO_KEEPALIVE`、`SO_NOSIGPIPE`、非同步 `sendQueue` 寫入（`NetWork.swift:250-264, 372-411`）
- `release:\n` 斷開控制不斷 TCP 的熱切換機制（`RemoteInputInterceptor.swift:320-325`）
- `modifierPressed` 左右修飾鍵狀態與 `buttonNumber` 側鍵欄位（`RemoteInputInterceptor.swift:179-203, 240-291`）
- 剪貼簿單行清理與雙向同步（`RemoteInputInterceptor.swift:165-174`、`NetWork.swift:349-358`）

---

## 五、雙向真實邊緣穿越協定（Mac 邊緣 ↔ Windows 邊緣）

> Windows 端已完整實作真實多螢幕邊緣偵測與游標邊緣傳送（`WindowsRemoteClient/src/Protocol.h`、`InputInjector.h`、`NetworkClient.h`），完全向下相容舊版 `estimatedReturn`，並於握手宣告 `"edgeReturn":true`。

### 1. 協定規格（全部走 TCP `59620` 換行分隔）

1. **Windows 握手宣告支援（Windows → Mac）**
   ```text
   computerInfo:{"name":"<PC_NAME>","os":"Windows","udpPort":59621,"edgeReturn":true}\n
   ```
   - 請在 `SocketServer.ClientInfo` 新增 `var supportsEdgeReturn: Bool = false`，於 `handleClient` 解析 `dict["edgeReturn"] as? Bool ?? false`。

2. **Mac 跨界進入 Windows 邊緣（Mac → Windows）**
   ```text
   enter:{"edge":"left","pos":0.35,"returnEdge":"left","minPos":0.0,"maxPos":1.0}\n
   ```
   - `edge`：游標要**出現在 Windows 的哪一條邊**（必為 Mac `placement.edge` 的對邊：Mac `right` → Windows `"left"`、Mac `left` → Windows `"right"`、Mac `top` → Windows `"bottom"`、Mac `bottom` → Windows `"top"`）。
   - `pos`：`0.0...1.0` 正規化位置（`left`/`right` 為由上到下 `0.0=頂, 1.0=底`；`top`/`bottom` 為由左到右 `0.0=左, 1.0=右`）。
   - `returnEdge`：Windows 返回 Mac 要監聽的邊（預設等於 `edge`）。
   - `minPos` / `maxPos`：Windows 該邊允許返回的有效重疊區間 `[0.0, 1.0]`（對應 `RemotePlacement.clampedOffset`）。
   - **Windows 端行為**：收到後立即查詢對應最外側實體螢幕（支援 Windows 多螢幕不規則排列、不掉入死區），將游標 `SetCursorPos` 定位至該邊內縮 `6px` 處的精準 `pos` 位置，並啟動 `350ms` 防反彈冷卻與實體邊緣返回監聽。

3. **同步邊界設定（Mac → Windows，供熱鍵進入或修改排列後使用）**
   ```text
   boundary:{"enabled":true,"returnEdge":"left","minPos":0.0,"maxPos":1.0}\n
   ```
   - 當使用者套用排列（`RemoteBoundaryController.apply`）或以熱鍵 `⌃⌥⌘U` 開始控制時送出一次；即使不是從邊緣跨入，在 Windows 滑到指定邊緣也能無縫滑回 Mac。停用跨界時送 `boundary:{"enabled":false}\n`。

4. **Windows 真實邊緣返回通知（Windows → Mac）**
   ```text
   edgeReturn:{"edge":"left","pos":0.7820}\n
   ```
   - **Windows 端觸發條件**（全部須同時成立，避免拖視窗貼邊誤觸）：
     - 沒有按住任何滑鼠按鍵與修飾鍵（純 `MouseMoved`）
     - 已過進入冷卻期（`>= 350ms`）
     - 實際 `GetCursorPos` 已抵住該螢幕最外側暴露邊緣（`<= 2px` 且 `MonitorFromPoint(outside, MONITOR_DEFAULTTONULL) == nullptr`，確保 Windows 雙螢幕互跨不誤觸）
     - 正規化位置落在 `[minPos, maxPos]` 內，且持續向外推壓累積達 `>= 22`（250ms 內無續推自動歸零）
   - 觸發時 Windows 會自動釋放所有按鍵與修飾鍵、設 `600ms` 冷卻，並立即送出這行 `edgeReturn:`，夾帶 Windows 實際離開時的精準 `pos`。

---

### 2. 與 `RemotePlacement.offset` 的座標換算公式（完全對稱）

沿用 `RemoteBoundaryLayout.swift` 中 `offset` 的定義（垂直邊正值＝向下、水平邊正值＝向右，`clampedOffset` ∈ `[-0.8, 0.8]`）：

```swift
// Mac 排列邊 → Windows 對應邊
extension RemoteEdge {
    var oppositeWireName: String {
        switch self {
        case .left:   "right"
        case .right:  "left"
        case .top:    "bottom"
        case .bottom: "top"
        }
    }
}

let offset = placement.clampedOffset
let winMinPos = max(0.0, -offset)
let winMaxPos = min(1.0, 1.0 - offset)

// Mac → Windows：傳進 enter: 的 pos
let winPos = max(0.0, min(1.0, macFraction - offset))

// Windows → Mac：收到 edgeReturn: 的 winPos，還原成 Mac 邊緣的 fraction
let macFraction = max(0.0, min(1.0, winPos + offset))
```

---

### 3. 請 Codex 在 macOS 端對應修改的 3 個檔案

1. **`NetWork.swift`**：
   - `ClientInfo` 新增 `var supportsEdgeReturn: Bool = false`，於 `handleClient` 握手處解析 `dict["edgeReturn"] as? Bool ?? false`。
   - `SocketServer` 新增 `var onEdgeReturn: ((ClientInfo, String, Double) -> Void)?`（於 main queue 回呼）。
   - **重要（0ms 零延遲）**：在 `handleClient` 收到資料後、**進入原本 `clipboard:` 的 20ms `poll` 等待之前**，優先檢查並拆出以 `\n` 結尾的 `edgeReturn:{...}\n` 指令行，解析 `edge` 與 `pos` 後立刻觸發 `onEdgeReturn`（避免多等 20ms 或與剪貼簿封包黏在一起）。
2. **`RemoteInputInterceptor.swift` + `RemoteBoundaryLayout.swift`**：
   - 在 `createSocketIfNeeded()` 接上 `socket.onEdgeReturn`：當 `isControling && clientInfo.connectionID == info.connectionID` 時，呼叫 `RemoteBoundaryController.shared.handleRemoteEdgeReturn(edge:pos:)`，把 Mac 游標精準定位到 `hostScreen` 對應邊上的 `macFraction`（內縮 `24pt`），再呼叫 `stopControl()`（切記先設好返回座標，不要再被舊的 `entryPoint` 覆蓋！）。
   - 在 `RemoteBoundaryController.handleLocalMotion(...)` 成功觸發 `interceptor.startContorl()` 後，立刻送出 `enter:{...}` 給 Windows（含計算好的 `winPos`、`winMinPos`、`winMaxPos`）。
   - 在 `RemoteBoundaryController.apply(...)` 及熱鍵 `startContorl()` 成功時，若已連線就送出 `boundary:{...}`。
   - 在 `RemoteBoundaryController.shouldReturn(...)` 中：**若當前 `clientInfo.supportsEdgeReturn == true`，直接回傳 `false`**（交由 Windows 實體邊緣觸發 `edgeReturn:`，不再使用不準確的本機位移估算）；僅對舊版不支援 `edgeReturn` 的用戶端保留原本的 `RemoteBoundaryTravel` 估算備援。
3. **`RemoteControl.swift`**（選用 UI 提示微調）：
   - 原本的 `Toggle("估算 Windows 返回邊界", ...)` 在 `selectedClient?.supportsEdgeReturn == true` 時，可顯示成「**允許從 Windows 邊緣返回 Mac（實體邊緣偵測）**」，讓使用者清楚知道已經是精準真實邊緣，而非估算模式。

---

## 六、建議驗證清單

完成以上 VPN（P0～P2）與雙向邊緣穿越實作後，請確認：
1. **雙方都沒開 VPN**：自動廣播秒連，滑鼠走 UDP `59621`（UI 顯示 `UDP + TCP`），鍵盤／點擊走 TCP `59620`。
2. **僅 Mac 開 VPN（開啟 VPN 的 Allow LAN）**：Mac 廣播能穿透至 Windows，連線後滑鼠走 `IP_BOUND_IF` 實體區網 UDP，不會卡住或掉回 TCP。
3. **僅 Windows 開 VPN（清大校網 VPN）**：Windows `IP_UNICAST_IF` + 實體網卡綁定生效，能收到廣播或直連 Mac 的 TCP `59620`。
4. **兩台都開 VPN（雙方皆開啟 Allow LAN）**：從 Mac 側邊欄複製實體區網 IP 貼到 Windows 系統列 UI → Windows 每 1.5 秒直連 Mac 常駐監聽的 TCP `59620` → 滑鼠／鍵盤／剪貼簿皆流暢。
5. **雙向邊緣精準穿越**：
   - 從 Mac 右緣上方 20% 跨入 → Windows 游標精準出現在 Windows 左緣上方 20%（不會瞬移到上次位置）。
   - 在 Windows 內移到左下角 85% 處再往左推 → 游標立刻滑回 Mac 右緣下方 85% 處，不跳回原本的 20%。
   - 在 Windows 拖曳視窗貼左邊（Windows Snap）→ 因按住滑鼠左鍵，不會誤觸返回 Mac。
   - 若 Windows 接雙螢幕：在兩個 Windows 螢幕之間移動不會誤返 Mac，只有推向最外側暴露邊緣才會返回。
6. **閒置效能**：Mac 端開著 DynamicHelper 但未進行遠端控制時，`SocketServer` 監聽應無每秒 20 次的 `poll` 喚醒。
