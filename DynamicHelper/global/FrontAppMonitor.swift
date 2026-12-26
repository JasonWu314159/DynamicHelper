//
//  StateMonitor.swift
//  DynamicHelper
//
//  Created by 吳佳昇 on 2025/6/2.
//

import AppKit

final class FrontAppMonitor: ObservableObject {
    static let shared = FrontAppMonitor()
    
    @Published private(set) var isFrontAppGame: Bool = false
    
    private let cacheLock = NSLock()
    private var gameStatusByBundlePath: [String: Bool] = [:]
    private var workspaceObserver: NSObjectProtocol?
    
    private init() {
        self.isFrontAppGame = checkGameStatus(for: NSWorkspace.shared.frontmostApplication)
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self else { return }
            let app = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)
                ?? NSWorkspace.shared.frontmostApplication
            let isGame = self.checkGameStatus(for: app)
            if self.isFrontAppGame != isGame {
                self.isFrontAppGame = isGame
            }
        }
    }
    
    deinit {
        if let observer = workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }
    
    func checkGameStatus(for app: NSRunningApplication?) -> Bool {
        guard let app else { return false }
        let cacheKey = app.bundleURL?.path ?? app.executableURL?.path ?? app.bundleIdentifier
        if let key = cacheKey {
            cacheLock.lock()
            if let cached = gameStatusByBundlePath[key] {
                cacheLock.unlock()
                return cached
            }
            cacheLock.unlock()
        }
        
        let result = computeIsLikelyGameApp(app)
        if let key = cacheKey {
            cacheLock.lock()
            if gameStatusByBundlePath.count > 128 {
                gameStatusByBundlePath.removeAll(keepingCapacity: true)
            }
            gameStatusByBundlePath[key] = result
            cacheLock.unlock()
        }
        return result
    }
}

func getAppBundleURL(for app: NSRunningApplication) -> URL? {
    guard let exeURL = app.executableURL else {
        return nil
    }

    // 回推至 .app 路徑：.../Contents/MacOS/life_game -> /Applications/life_game.app
    let appURL = exeURL
        .deletingLastPathComponent() // MacOS
        .deletingLastPathComponent() // Contents
        .deletingLastPathComponent() // .app

    if FileManager.default.fileExists(atPath: appURL.path) {
        return appURL
    } else {
        return nil
    }
}

func getAppCategory(_ app: NSRunningApplication) -> String? {
    let bundleURL: URL
    if let url = app.bundleURL {
        if url.pathComponents.count > 1 && url.pathComponents[1] == "private" {
            bundleURL = url.deletingLastPathComponent()
        } else {
            bundleURL = url
        }
    } else {
        guard let url = getAppBundleURL(for: app) else {
            return nil
        }
        bundleURL = url
    }

    let candidatePaths = [
        bundleURL.appendingPathComponent("Contents/Info.plist"),
        bundleURL.appendingPathComponent("Info.plist"),
        bundleURL.appendingPathComponent("iTunesMetadata.plist")
    ]

    for path in candidatePaths {
        if let info = NSDictionary(contentsOf: path) {
            if let category = info["LSApplicationCategoryType"] as? String {
                return category
            }
            if let categories = info["categories"] as? [String] {
                if let gameCategory = categories.first(where: { $0.contains("games") }) {
                    return gameCategory
                } else {
                    return categories.first
                }
            }
        }
    }
    return nil
}

private func computeIsLikelyGameApp(_ app: NSRunningApplication) -> Bool {
    if let category = getAppCategory(app) {
        return category.lowercased().contains("games")
    }

    let knownGames: Set<String> = []
    if let bundleID = app.bundleIdentifier, knownGames.contains(bundleID) {
        return true
    }

    if let name = app.localizedName?.lowercased() {
        let keywords: [String] = []
        for keyword in keywords {
            if name.contains(keyword) {
                return true
            }
        }
    }

    return false
}

func isLikelyGameApp() -> Bool {
    return FrontAppMonitor.shared.checkGameStatus(for: NSWorkspace.shared.frontmostApplication)
}
