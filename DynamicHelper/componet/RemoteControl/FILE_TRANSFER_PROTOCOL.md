# DynamicHelper File Transfer V1 — Gemini / WindowsRemoteClient 交接

Mac 側已實作 `RemoteFileTransfer.swift`、`NetWork.swift` 的分流握手與 RemoteControl UI。請只修改 WindowsRemoteClient；別改 Mac 端，除非另行協議。現有控制、UDP、邊界、純文字剪貼簿協定不變。需要 Windows 端完成後才能聯測。

## 1. 能力、控制連線及授權

Windows 原握手增加整數欄位：

```text
computerInfo:{"name":"PC","os":"Windows","udpPort":59621,"edgeReturn":true,"fileTransfer":1}\n
```

Mac 在啟動一個實際遠端控制 session 時，若設定啟用檔案傳輸，會在**原控制 TCP 59620**送：

```text
fileSession:{"version":1,"token":"<UUID>"}\n
```

Windows 保存 token（每次 session 會換），收到 release/斷線後清除，已被 Mac 接受的傳輸可繼續。絕不可把 token 寫入設定文件或 log。沒有此能力時維持舊版文字剪貼簿。token 對應實際控制 peer IP 和 session，僅允許控制中開啟檔案連線。這是相容既有可信 LAN 的權杖機制，不是 TLS，也不是完整身分驗證；不可對 Internet 開放此服務。

## 2. 資料通道

**另外開一條 Windows → Mac TCP 59620**（與原 TCP 同一埠，但不同 socket，使用相同的實體 LAN NIC / local IP）。第一行是 `fileChannel:{JSON}\n`，不要送 computerInfo。Mac 認出前綴並交給檔案 worker，不列為新裝置。每個連線只處理一個 batch；每批最多 64 個一般檔案、總共 2 GiB；不支援目錄、symlink/reparse point、重複檔名；使用 UTF-8 JSON 無路徑的 basename，禁止 /、反斜線、:、control characters、.、..。接收端另外驗證 Windows 保留檔名、非法字元，避免覆寫。UUID 為標準 UUID string。第一行 <= 64 KiB。收到 fileReady 前不得送 binary。

每檔資料為 manifest 順序的精確 size bytes，無 header、無 base64、無額外換行；0 bytes 合法。使用 64 KiB streaming read/write，處理 partial send/recv，禁止全檔讀進 RAM。server 錯誤發生在 ready 前回 fileError 或 EOF，ready 後若提前 EOF/缺 fileDone 代表失敗。不要把 bytes 混入控制 socket。20 秒無傳輸 I/O timeout；單一 batch 同時進行，重試需在控制仍有效時（download offer 僅一次）。

## 3. Mac Finder 複製檔案 → Windows

Mac 在進入控制 session 時讀取 NSPasteboard file URLs（不傳絕對路徑），檢查檔案後，在控制 socket 發出：

```text
fileOffer:{"id":"<offerUUID>","files":[{"name":"foo.pdf","size":12345},{"name":"bar.png","size":54321}]}\n
```

Windows 立即背景開新 socket（不要等 Ctrl+V），送：

```text
fileChannel:{"token":"<sessionToken>","id":"<offerUUID>","mode":"download"}\n
```

Mac 回 `fileReady:{"id":"<offerUUID>"}\n` → 依序傳每檔 exact bytes → `fileDone:{"id":"<offerUUID>"}\n`，然後關閉。Windows 先寫隔離暫存資料夾，完整確認後原子完成、用 CF_HDROP（多路徑）寫入使用者目前桌面的剪貼簿；勿當成文字路徑、勿自動貼上、勿自動開啟。剪貼簿寫入採現有 ClipboardSync 的 session/desktop 安全政策，只允許 Default desktop，避免 echo 回 Mac。如果使用者在傳輸期間有新的複製操作，不覆蓋較新剪貼簿，仍保留下載檔。Windows 首版可顯示下載狀態。

## 4. Windows Explorer 複製檔案 → Mac

在既有 ClipboardSync 的 user-initiated change 監聽中，優先查 CF_HDROP（DragQueryFileW；需要可讀一般檔案，拒絕 reparse point 等）；若是檔案剪貼簿，勿同時送文字。不要在服務啟動時自動同步歷史檔案。只在有效 fileSession 且遠端控制中啟動；自帶 echo suppression。

新連線第一行：

```text
fileChannel:{"token":"<sessionToken>","id":"<newUUID>","mode":"upload","action":"clipboard","files":[{"name":"foo.pdf","size":12345}]}\n
```

Mac 回 `fileReady:{}\n` 後依序送 exact bytes，Mac 回 `fileDone:{}\n` 後結束。Mac 寫入 ~/Library/Application Support/DynamicHelper/CopyBook/ReceivedFiles/<UUID>/，partial batch 不公開；成功後保留 file URL clipboard（若使用者複製新內容則不覆蓋）。控制 session 可在成功接受後結束，背景 worker 仍可完成。若使用者複製完立即返回 Mac，請在 Windows 端盡早開啟 data socket，避免尚未接收請求就 release。不要把 received file clipboard 當本地新複製再傳回。

## 5. Windows → Mac 真實檔案拖曳

本版是「Windows 拖過邊界 → Mac 游標返回 → Mac 浮動接收面板顯示下載進度及可原生拖放的檔案，完成後並加入現有 CopiedItems 檔案架」，尚不是同一個按住鼠標的跨 OS 原生 OLE → AppKit drop session。Mac 端不會偽造本機按鍵或點擊。Windows→Mac 的檔案資料在滑鼠跨界之前要先獲得、確認是檔案以及 size，不能把任何按住左鍵的操作都當成檔案。

要支援 Windows Explorer 的 OLE drag，請由 Windows 端設計可取得可信檔案清單的使用者桌面 helper / drop target / 明確檔案拖曳來源；服務不能憑 GetCursorPos 推出檔案路徑，也不要將目前選取的檔案或歷史剪貼簿當作實際 dragged files。可先實作專用檔案拖曳接收區，再逐步探索 Explorer 原生 drag。不要修改原本純滑鼠 push-edge 判定來任意拖視窗跨界。

只有在確認當前 drag 是有效檔案且對應暴露邊界、在 overlap 內、達外推閾值時，Windows 先保存來源路徑及必要的可讀 handle／清單（release 可能取消原 OLE drag），開 data socket：

```text
fileChannel:{"token":"<sessionToken>","id":"<newUUID>","mode":"upload","action":"drag","edge":"left","pos":0.35,"files":[{"name":"foo.pdf","size":12345}]}\n
```

edge、pos 完全沿用 edgeReturn 規格。Mac 會驗證當前 active peer、跨界開關、真實邊界方向及 overlap；接受後立即返回 Mac 並顯示非啟用式浮動接收面板。正常的 release/boundary:false 會送到 Windows，這時要取消本機檔案 drag、釋放所有狀態，但不能終止已接受的 data socket。等 fileReady 再送 bytes，等待 fileDone。**這個 drag transaction 不要再額外送 edgeReturn**，否則先行結束 session 會令 fileChannel 被拒絕。其他一般返回方式不變。

## 6. 驗收

- 舊版 handshake 無 fileTransfer：滑鼠、鍵盤、文字 clipboard、VPN、邊界完全如舊。
- Mac 複製兩個檔案→進 Windows→收到 CF_HDROP→手動 Ctrl+V。
- Windows Ctrl+C 檔案→立即開始傳輸→返 Mac→Finder Cmd+V；多檔、中文、0-byte、1 GiB、斷線重試。
- 含路徑、超限、同名、無 token、舊 token、不同來源 IP、非 active session 必須拒絕。
- 傳檔時快速移動和點擊，不應堵塞 59620 控制 socket queue；不要共用 socket mutex 進行 bulk I/O。
- drag acceptance 後 release 不取消已接受的資料連線；拖一般視窗不誤觸；不支援 OLE 捕捉時先回報，不要宣稱原生拖放已完成。
- 測試雙向內容 SHA-256 相同（協定本身未加入 hash，測試端自行計算）。


Mac 儲存整合：拖曳批次存放於 `~/Library/Application Support/DynamicHelper/CopiedItems/<UUID>/` 並直接註冊既有檔案架；沿用該架啟動與結束時清理的行為。剪貼簿批次存放於 CopyBook/ReceivedFiles，與圖片／RTF 的 media pruner 分開。此更新不影響任何 wire format。
