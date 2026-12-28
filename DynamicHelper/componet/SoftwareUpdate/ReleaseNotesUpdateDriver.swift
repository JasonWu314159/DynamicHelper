// Only the ordinary "update found" prompt is customized. Sparkle remains the
// sole owner of version checks, signed feeds, downloads, verification and install.
#if canImport(Sparkle)
import AppKit
import Sparkle
import SwiftUI

@MainActor
final class ReleaseNotesUpdateDriver: SPUStandardUserDriver, NSWindowDelegate {
    private var prompt: NSWindow?
    private var pendingReply: ((SPUUserUpdateChoice) -> Void)?

    override func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                                  reply: @escaping (SPUUserUpdateChoice) -> Void) {
        // Preserve Sparkle's special handling and security messaging for all
        // unusual states, informational/critical/major updates and failed feeds.
        // A GitHub response is only presentation metadata, never installation input.
        guard appcastItem.signingValidationStatus == .succeeded,
              !appcastItem.isInformationOnlyUpdate, !appcastItem.isCriticalUpdate, !appcastItem.isMajorUpgrade,
              state.stage == .notDownloaded,
              GitHubReleaseVersion(appcastItem.displayVersionString) != nil else {
            super.showUpdateFound(with: appcastItem, state: state, reply: reply)
            return
        }

        // Dismiss the standard checking progress window, not the update session.
        // Sparkle will still supply its standard download and install windows.
        super.dismissUpdateInstallation()
        pendingReply = reply
        let view = ReleaseUpdatePrompt(
            version: appcastItem.displayVersionString,
            installedVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—",
            embeddedNotes: appcastItem.itemDescriptionFormat == "markdown" || appcastItem.itemDescriptionFormat == "plain-text"
                ? appcastItem.itemDescription : nil,
            onChoice: { [weak self] choice in self?.finish(choice) }
        )
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 490, height: 440),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "軟體更新"
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.contentMinSize = NSSize(width: 430, height: 340)
        window.delegate = self
        window.center()
        WorkspaceWindowPolicy.shared.register(window)
        prompt = window
        if state.userInitiated {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        } else {
            // Scheduled updates are visible without forcing another app to resign focus.
            window.orderFrontRegardless()
        }
    }

    override func showUpdateInFocus() {
        if let prompt {
            WorkspaceWindowPolicy.shared.refresh(prompt)
            NSApp.activate(ignoringOtherApps: true)
            prompt.makeKeyAndOrderFront(nil)
        } else {
            super.showUpdateInFocus()
        }
    }

    override func dismissUpdateInstallation() {
        pendingReply = nil
        closePrompt()
        super.dismissUpdateInstallation()
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === prompt else { return }
        let reply = pendingReply
        pendingReply = nil
        prompt = nil
        reply?(.dismiss)
    }

    private func finish(_ choice: SPUUserUpdateChoice) {
        guard let reply = pendingReply else { return }
        pendingReply = nil
        closePrompt()
        reply(choice)
    }

    private func closePrompt() {
        guard let window = prompt else { return }
        prompt = nil
        window.delegate = nil
        // Removing the hosting view cancels the view-scoped notes request.
        window.contentView = nil
        window.close()
    }
}

private struct ReleaseUpdatePrompt: View {
    let version: String
    let installedVersion: String
    let embeddedNotes: String?
    let onChoice: (SPUUserUpdateChoice) -> Void

    @State private var history: GitHubReleaseLookup.History?
    @State private var loading = true

    private var releasePage: URL {
        history?.target?.releasePage ?? GitHubReleaseLookup.releasesURL.appendingPathComponent("tag").appendingPathComponent(version)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().interpolation(.high)
                    .frame(width: 56, height: 56)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text("DynamicHelper 有新版本").font(.title2.weight(.semibold))
                    Text("\(installedVersion) → \(version)")
                        .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("此版本與中間版本的更新內容").font(.headline)
                    Spacer()
                    Link("在 GitHub 查看", destination: releasePage)
                        .font(.callout)
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if loading {
                            HStack(spacing: 8) {
                                ProgressView().scaleEffect(0.7)
                                Text("正在取得更新說明…").foregroundStyle(.secondary)
                            }
                        } else {
                            GitHubReleaseHistoryView(
                                history: history ?? .init(releases: [], targetVersion: version, isComplete: false),
                                embeddedNotes: embeddedNotes
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(13)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary) }
            }

            HStack(spacing: 10) {
                Button("略過此版本") { onChoice(.skip) }
                Spacer()
                Button("稍後提醒") { onChoice(.dismiss) }
                    .keyboardShortcut(.cancelAction)
                Button("安裝更新") { onChoice(.install) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(minWidth: 430, minHeight: 340)
        .task {
            do {
                let fetched = try await GitHubReleaseLookup.history(from: installedVersion, through: version)
                guard !Task.isCancelled else { return }
                history = fetched
            } catch {
                guard !Task.isCancelled else { return }
                history = nil
            }
            loading = false
        }
    }
}

// Both the regular update prompt and the read-only Debug settings use one
// history view. Missing pages are explicitly identified instead of silently
// suggesting that the list is complete.
struct GitHubReleaseHistoryView: View {
    let history: GitHubReleaseLookup.History
    var embeddedNotes: String? = nil

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 16) {
            if !history.isComplete {
                Text("部分更新說明目前無法取得，你仍然可以正常更新。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if history.target == nil {
                VStack(alignment: .leading, spacing: 8) {
                    Text(history.targetVersion).font(.headline)
                    if let embeddedNotes, !embeddedNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        GitHubReleaseNotesView(notes: embeddedNotes)
                    } else {
                        Text("暫時無法取得此版本的更新說明。").foregroundStyle(.secondary)
                    }
                }
                if !history.releases.isEmpty { Divider() }
            }
            ForEach(Array(history.releases.enumerated()), id: \.element.tagName) { index, release in
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(release.tagName).font(.headline)
                        Spacer()
                        Link("GitHub", destination: release.releasePage).font(.caption)
                    }
                    if let notes = release.notes ?? (index == 0 && history.target != nil ? embeddedNotes : nil),
                       !notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        GitHubReleaseNotesView(notes: notes)
                    } else {
                        Text("此版本沒有填寫更新說明。").foregroundStyle(.secondary)
                            .font(.callout)
                    }
                }
                if index < history.releases.count - 1 { Divider() }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// Render GitHub Markdown locally as text; never embed a web page, execute HTML,
// auto-load images or enable non-HTTPS links from release metadata.
struct GitHubReleaseNotesView: View {
    let notes: String

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 4) {
            ForEach(Array(notes.components(separatedBy: .newlines).enumerated()), id: \.offset) { _, line in
                if line.hasPrefix("### ") {
                    Text(inline(String(line.dropFirst(4)))).font(.headline).padding(.top, 6)
                } else if line.hasPrefix("## ") || line.hasPrefix("# ") {
                    let offset = line.hasPrefix("## ") ? 3 : 2
                    Text(inline(String(line.dropFirst(offset)))).font(.title3.weight(.semibold)).padding(.top, 7)
                } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text("•")
                        Text(inline(String(line.dropFirst(2))))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if line.trimmingCharacters(in: .whitespaces).isEmpty {
                    Color.clear.frame(height: 4)
                } else {
                    Text(inline(line)).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .font(.body)
        .textSelection(.enabled)
        .environment(\.openURL, OpenURLAction { url in
            url.scheme == "https" ? .systemAction : .discarded
        })
    }

    private func inline(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}
#endif
