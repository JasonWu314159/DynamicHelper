# DynamicHelper — GitHub 自動更新發布流程

macOS 正式版透過 Sparkle 2 使用 GitHub Releases 下載、驗證簽章及安裝更新。不需要另外維護伺服器。預設啟動時及每小時在背景檢查，發現新版才顯示 Sparkle 提示，使用者確認後才下載與安裝；可在基本設定停用自動檢查。Debug 版只查詢 GitHub 最新正式版，不會覆蓋 Xcode 建置產物。Windows 端不受影響。

## 第一次設定（只需一次）

1. 開啟 `DynamicHelper.xcodeproj`，等待 Xcode 解析 Sparkle 套件。也可以在專案根目錄執行：

   ```sh
   xcodebuild -resolvePackageDependencies -project DynamicHelper.xcodeproj -scheme DynamicHelper -clonedSourcePackagesDirPath "$PWD/.build/release-packages"
   ```

2. 在自己的 Mac 使用 Terminal 執行：

   ```sh
   ./scripts/configure-update-signing.sh
   ```

   這會呼叫 Sparkle 官方金鑰工具，建立或使用登入 Keychain 中既有的 Sparkle 更新簽章金鑰，並將公鑰填入 `DynamicHelper/Info.plist`。若已設定公鑰，腳本會先驗證 Keychain 金鑰相符，不會直接更換。若工具找不到，可透過 `SPARKLE_BIN_DIR` 指定 Sparkle 官方工具目錄。

   公鑰可提交 Git；**不要提交私鑰、不要上傳到 GitHub、不要隨意更換或遺失金鑰**，否則現有安裝版本可能無法驗證後續更新。請依 Sparkle 官方文件安全備份金鑰。

## 每次發布

例如從 4.0.0、Build 1 發布第一個包含更新功能的版本：

```sh
./scripts/prepare-github-release.sh 4.0.1
```

腳本建置 Release、檢查版本、在暫存副本清理 macOS 不允許的 FinderInfo 與 resource fork 屬性、驗證程式碼簽章、打包 ZIP、使用 Sparkle 簽署並產生 appcast。原始 App 不會被修改，其他簽章錯誤仍會阻止發布。產物位於：

- `dist/github/4.0.1/DynamicHelper-4.0.1.zip`
- `dist/github/4.0.1/appcast.xml`

在公開 GitHub repository 建立 tag 為 **4.0.1** 的 Release（不要加 v），先使用 Draft，上傳上述兩個檔案，再發布為正式版。請直接在 GitHub Release 的描述欄填寫更新說明（支援常用 Markdown 標題、清單及粗體）。支援新版更新提示的 DynamicHelper 會依照 Sparkle 選定的版本，從 GitHub API 讀取已安裝版本之後至目標版本（含）的所有正式 Release 描述，依版本由新至舊顯示；若部分歷史資訊因 API 限制無法取得，提示會標示不完整，仍可安裝目標版本；不需要另外上傳說明檔或修改 appcast。GitHub API 失敗或沒有描述不影響簽章檢查與安裝。不要手動修改簽署完成的 appcast，也不要將缺少 appcast 的 Release 設為最新正式版。

下一版例如：

```sh
./scripts/prepare-github-release.sh 4.0.2
```

只需要輸入版本號，腳本會讀取 Xcode 的 Debug 與 Release Build 中較大的值再加 1，自動決定下一個 Build。跨大版本也不會歸零。特殊情況可使用原本格式手動指定 Build（仍須高於目前 Build）。

若要預覽下一個 Build 而不編譯或修改任何檔案：

```sh
./scripts/prepare-github-release.sh --dry-run 5.0.0
```

版本號及 Build 必須持續遞增。Sparkle 以 Build（CFBundleVersion）判定更新，因此不能重複使用 Build 2；腳本會先確認版本與 Build 都高於 Xcode 目前設定；打包、簽章與驗證成功後才自動更新 Xcode 專案的 Debug 和 Release 版本及 Build，不需另外手動調整。請提交更新後的專案設定。若打包失敗，版本不會提前增加。此檢查以本機專案為準，仍須確認 GitHub 已發布版本未超過本機設定。

腳本不會自動推送、建立 Release 或上傳檔案。

## 程式碼簽章與測試

供其他 Mac 安裝的正式發行版建議使用 Developer ID Application 簽署並完成 Apple notarization，避免 Gatekeeper 拒絕。腳本的 codesign 檢查不等同 notarization，也不會自動執行公證。可先使用自己的正式發行流程建置、簽署、公證與 staple，再將完成的 App 傳入：

```sh
./scripts/prepare-github-release.sh 4.0.1 2 /path/to/DynamicHelper.app
```

不要以關閉 Gatekeeper 代替正常簽章及公證流程。

第一次使用更新功能，既有 4.0.0 必須手動安裝 4.0.1 到「應用程式」資料夾。接著發布 4.0.2，從 4.0.1 的設定或選單列按「檢查更新」，確認下載、驗證、安裝、重啟和版本號。Debug 版不會安裝更新。公鑰未設定時也只提供 GitHub 版本查詢，不會安裝未驗證的檔案。

官方文件：[Sparkle](https://sparkle-project.org/documentation/)、[Publishing an update](https://sparkle-project.org/documentation/publishing-an-update/)。
