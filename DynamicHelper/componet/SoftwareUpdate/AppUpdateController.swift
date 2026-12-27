// Owns the single Sparkle updater shared by Settings and the menu bar. Only
// signed Sparkle updates may be installed; GitHub API fallback is read-only.
import Foundation
import AppKit
import Combine
#if canImport(Sparkle)
import Sparkle
#endif

@MainActor
final class AppUpdateController: ObservableObject {
    static let shared = AppUpdateController()

    @Published private(set) var canCheckForUpdates = true
    @Published private(set) var automaticallyChecks = false
    @Published private(set) var installationAvailable = false
    @Published private(set) var status: String = ""

    private var started = false
    private var checkingRelease = false
    #if canImport(Sparkle)
    private var updaterController: SPUStandardUpdaterController?
    private var subscriptions = Set<AnyCancellable>()
    #endif

    private init() {}

    var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    var currentBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "—"
    }

    func start() {
        guard !started else { return }
        started = true
        #if DEBUG
        status = "Debug 版僅檢查 GitHub 版本，避免更新覆蓋 Xcode 建置。請使用安裝於應用程式資料夾的 Release 版進行安裝。"
        #elseif canImport(Sparkle)
        guard let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String,
              Data(base64Encoded: key)?.count == 32 else {
            status = "尚未設定更新簽章，僅能檢查 GitHub 版本；不會安裝未簽章更新。"
            return
        }
        guard let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String,
              let url = URL(string: feed), url.scheme == "https",
              url.host == "github.com",
              url.path == "/JasonWu314159/DynamicHelper/releases/latest/download/appcast.xml" else {
            status = "更新資訊網址不正確，已停用安裝。"
            return
        }
        let controller = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: nil, userDriverDelegate: nil)
        updaterController = controller
        controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.canCheckForUpdates = $0 }
            .store(in: &subscriptions)
        controller.updater.publisher(for: \.automaticallyChecksForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.automaticallyChecks = $0 }
            .store(in: &subscriptions)
        controller.startUpdater()
        // Check on launch when enabled, then let Sparkle manage the hourly
        // schedule. The standard user driver presents updates for confirmation.
        if controller.updater.automaticallyChecksForUpdates {
            controller.updater.checkForUpdatesInBackground()
        }
        installationAvailable = true
        status = ""
        #else
        status = "Sparkle 套件尚未載入，僅能檢查 GitHub 版本。"
        #endif
    }

    func checkForUpdates() {
        start()
        #if canImport(Sparkle)
        if let updater = updaterController?.updater {
            if updater.canCheckForUpdates { updater.checkForUpdates() }
            return
        }
        #endif
        guard !checkingRelease else { return }
        checkingRelease = true
        canCheckForUpdates = false
        status = "正在檢查 GitHub Releases…"
        Task { [weak self] in
            guard let self else { return }
            defer {
                self.checkingRelease = false
                self.canCheckForUpdates = true
            }
            do {
                let release = try await GitHubReleaseLookup.latest()
                guard let installed = GitHubReleaseVersion(self.currentVersion),
                      let available = GitHubReleaseVersion(release.tagName) else {
                    self.status = "最新正式版：\(release.tagName)。請前往 GitHub 確認版本。"
                    return
                }
                self.status = installed < available
                    ? "GitHub 有新版 \(release.tagName)。目前此建置僅能檢查版本，請前往發布頁面下載。"
                    : "目前版本 \(self.currentVersion) 已是最新正式版或更新。"
            } catch {
                self.status = "無法檢查更新：\(error.localizedDescription)"
            }
        }
    }

    func setAutomaticChecks(_ enabled: Bool) {
        #if canImport(Sparkle)
        guard installationAvailable, let updater = updaterController?.updater else { return }
        updater.automaticallyChecksForUpdates = enabled
        automaticallyChecks = updater.automaticallyChecksForUpdates
        #endif
    }

    func openReleases() {
        NSWorkspace.shared.open(GitHubReleaseLookup.releasesURL)
    }
}
