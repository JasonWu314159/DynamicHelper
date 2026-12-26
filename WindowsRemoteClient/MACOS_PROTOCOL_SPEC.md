# macOS DynamicHelper ↔ WindowsRemoteClient 協作對接規格

> 此文件由 `WindowsRemoteClient/` 側整理，供 macOS 端開發（`DynamicHelper/componet/RemoteControl/`）參考與實作。
> Windows 端已完整實作以下所有協定並保持**完全向下相容**舊版 macOS TCP JSON 協定。

---

## 1. 目前已完成的 Windows 端位置（勿修改此資料夾即可直接相容）
- 資料夾：`WindowsRemoteClient/`
- 協定實作：`WindowsRemoteClient/src/Protocol.h`、`WindowsRemoteClient/src/NetworkClient.h`、`WindowsRemoteClient/src/InputInjector.h`、`WindowsRemoteClient/src/Keymap.h`

---

## 2. 建議 macOS 端同步升級項目（僅限 `DynamicHelper/componet/RemoteControl/`）

### A. 握手解析 `udpPort` + 啟用 `TCP_NODELAY`（`NetWork.swift`）
1. Windows 連線後會送出：
   ```
   computerInfo:{"name":"<PC_NAME>","os":"Windows","udpPort":59621}\n
   ```
   請於 `SocketServer.ClientInfo` 新增 `var udpPort: UInt16 = 0`，於 `handleClient` 解析 `dict["udpPort"]`。
2. `accept()` 取得 `clientFD` 後，除原本的 `SO_NOSIGPIPE` 外，請加上 `TCP_NODELAY = 1`，消除 Nagle 演算法造成的 40–200ms 按鍵／點擊延遲。
3. 將 TCP `write()` 改為在專用串列 `DispatchQueue(qos: .userInteractive)` 非同步送出（`sendResponseAsync`），避免網路抖動阻塞 macOS HID `eventTapCallback` 導致系統停用 EventTap。

### B. 18-byte 二進位 UDP 極速通道（Port `59621`，滑鼠移動與雙向平滑捲動）
當 `clientInfo.udpPort > 0` 時，將高頻的 `.mouseMoved` / `*MouseDragged` 與 `.scrollWheel` 改以非阻塞 UDP `sendto()` 直接送往 `(clientInfo.ip, clientInfo.udpPort)`（若 `udpPort == 0` 則沿用舊版 TCP JSON 維持向下相容）。

**封包格式（固定 18 bytes，Big-Endian / Network Byte Order）：**

| Offset | Size | Type | 欄位 | 說明 |
|---:|---:|---|---|---|
| `0` | 4 | `UInt32` | `magic` | 固定 `0x44484D56`（ASCII `"DHMV"`） |
| `4` | 4 | `UInt32` | `seq` | 單調遞增序號（Windows 端用來丟棄亂序／過期封包） |
| `8` | 1 | `UInt8` | `kind` | `1` = MouseMove、`2` = Scroll |
| `9` | 1 | `UInt8` | `flags` | `kind == 2` 時：`bit0 (0x01)` = `scrollWheelEventIsContinuous != 0`（觸控板像素平滑捲動） |
| `10` | 2 | `Int16` | `dx` | 相對 X 移動量（`mouseEventDeltaX` clamped to `Int16`） |
| `12` | 2 | `Int16` | `dy` | 相對 Y 移動量（`mouseEventDeltaY` clamped to `Int16`） |
| `14` | 2 | `Int16` | `scrollX10` | `round(scrollDeltaX * 10)`（水平捲動；continuous 時取 `scrollWheelEventPointDeltaAxis2`，否則取 `scrollWheelEventDeltaAxis2`） |
| `16` | 2 | `Int16` | `scrollY10` | `round(scrollDeltaY * 10)`（垂直捲動；continuous 時取 `scrollWheelEventPointDeltaAxis1`，否則取 `scrollWheelEventDeltaAxis1`） |

> 滑鼠點擊（`Down`/`Up`）、鍵盤（`KeyDown`/`KeyUp`/`FlagsChanged`）與剪貼簿仍維持走 `TCP_NODELAY`（Port `59620`），確保絕對不漏鍵、不漏點。

### C. 0ms 雙機瞬切（保活 TCP + `release:` 指令，`RemoteInputInterceptor.swift`）
- 切回 Mac（`⌥⌘Esc` 或 `⌃⌥⌘U`）時：
  1. **不要呼叫 `ConnectSocket?.stop()`**，保留底層 TCP 連線。
  2. 送出一行 `release:\n` 給 Windows（Windows 端會立刻釋放所有按住中的按鍵、修飾鍵與滑鼠鍵並歸零分數累積，避免卡鍵）。
- 之後在 Mac 上再次按下 `⌃⌥⌘U` 時：
  1. 先直接呼叫 `RemoteInputInterceptor.shared.startContorl()`；若既有連線仍存活則 **0ms 立即接管 Windows**。
  2. 僅在 `startContorl()` 回傳 `false`（尚未連線或已斷線）時，才啟動 1 秒 UDP 重新探索與選擇視窗。

### D. 修正游標鎖定跳動與補齊日常輸入細節（`RemoteInputInterceptor.swift`）
1. **游標鎖定修復**：
   - `startContorl()` 呼叫 `CGAssociateMouseAndMouseCursorPosition(0)` 後，一併隱藏 Mac 游標（`CGDisplayHideCursor(CGMainDisplayID())`）；`stopControl()` 務必配對 `CGDisplayShowCursor(CGMainDisplayID())` 與 `CGAssociateMouseAndMouseCursorPosition(1)`。
   - 移除 `HandleInputEvent` 中每次滑鼠移動都呼叫的 `postMouseMove(to: lastMousePosition)`（它內部會把 `CGAssociateMouseAndMouseCursorPosition(1)` 重新打開，且混用 AppKit 左下角座標與 Quartz 左上角座標導致游標亂跳）。
2. **輸入法查詢降頻**：
   - 僅在 `startContorl()` 時切換一次 `SwitchToABC()`，不要在每一個按鍵事件都呼叫 `TISCopyCurrentKeyboardInputSource()`。
3. **修飾鍵精準狀態（`.flagsChanged`）**：
   - 在 JSON 中新增 `"modifierPressed": Bool`（依 `nsEvent.keyCode` 檢查對應 flag：`56/60 -> .shift`、`59/62 -> .control`、`58/61 -> .option`、`55/54 -> .command`、`57 -> .capsLock`），讓 Windows 端在複合熱鍵（`Ctrl+Shift+Esc`、`Alt+Tab`、`Win+Shift+S`）下 100% 不會卡修飾鍵。
4. **滑鼠側鍵（`.otherMouseDown` / `.otherMouseUp`）**：
   - 在 JSON 中新增 `"buttonNumber": event.getIntegerValueField(.mouseEventButtonNumber)`（`2` = 中鍵、`3` = 上一頁 `XBUTTON1`、`4` = 下一頁 `XBUTTON2`）。
5. **TCP JSON 捲動備援欄位（`.scrollWheel`）**：
   - 若走 TCP JSON 備援，一併帶上 `scrollDeltaX`、`scrollDeltaY`、`scrollContinuous`。
