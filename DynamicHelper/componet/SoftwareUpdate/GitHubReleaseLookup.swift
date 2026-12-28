// Read-only GitHub release metadata for the update prompt and development builds.
// It never downloads executable code or performs installation.
import Foundation

struct GitHubReleaseVersion: Comparable, Hashable, CustomStringConvertible {
    private let parts: [Int]

    init?(_ value: String) {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let version = (text.hasPrefix("v") || text.hasPrefix("V")) ? String(text.dropFirst()) : text
        let components = version.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...4).contains(components.count),
              components.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        var numbers = components.compactMap { Int($0) }
        guard numbers.count == components.count else { return nil }
        while numbers.count > 1 && numbers.last == 0 { numbers.removeLast() }
        parts = numbers
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        for index in 0..<max(lhs.parts.count, rhs.parts.count) {
            let l = lhs.parts.indices.contains(index) ? lhs.parts[index] : 0
            let r = rhs.parts.indices.contains(index) ? rhs.parts[index] : 0
            if l != r { return l < r }
        }
        return false
    }

    var description: String { parts.map(String.init).joined(separator: ".") }
}

enum GitHubReleaseLookup {
    static let releasesURL = URL(string: "https://github.com/JasonWu314159/DynamicHelper/releases")!
    private static let apiReleasesURL = URL(string: "https://api.github.com/repos/JasonWu314159/DynamicHelper/releases")!
    static let latestURL = apiReleasesURL.appendingPathComponent("latest")

    struct Release: Decodable {
        let tagName: String
        let draft: Bool
        let prerelease: Bool
        let body: String?

        var releasePage: URL { GitHubReleaseLookup.releasesURL.appendingPathComponent("tag").appendingPathComponent(tagName) }
        var notes: String? {
            guard let body, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let limit = 40_000
            return body.count > limit ? String(body.prefix(limit)) + "\n\n（完整內容請前往 GitHub）" : body
        }

        private enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case draft, prerelease, body
        }
    }

    struct History {
        let releases: [Release]
        let targetVersion: String
        // False when a page or the target release could not be retrieved, or the
        // request reached its safety limit. Partial notes remain useful.
        let isComplete: Bool

        var target: Release? {
            guard let version = GitHubReleaseVersion(targetVersion) else { return nil }
            return releases.first { GitHubReleaseVersion($0.tagName) == version }
        }
    }

    struct Page {
        let releases: [Release]
        let hasNext: Bool
    }

    enum LookupError: LocalizedError {
        case unavailable, rateLimited, invalidRelease, response(Int)
        var errorDescription: String? {
            switch self {
            case .unavailable: return "找不到公開的正式 GitHub Release。"
            case .rateLimited: return "GitHub API 暫時限制讀取，請稍後再試。"
            case .invalidRelease: return "GitHub Release 的版本格式不正確，請前往發布頁面確認。"
            case .response(let code): return "GitHub 回傳 HTTP \(code)，請稍後再試。"
            }
        }
    }

    static func decode(_ data: Data) throws -> Release {
        let release = try JSONDecoder().decode(Release.self, from: data)
        guard !release.draft, !release.prerelease, GitHubReleaseVersion(release.tagName) != nil else {
            throw LookupError.invalidRelease
        }
        return release
    }

    // Never use the latest endpoint for the notes of a specific signed update.
    // In particular, a new release may be published while an alert is open.
    static func versionURL(_ tag: String) -> URL? {
        guard GitHubReleaseVersion(tag) != nil else { return nil }
        return apiReleasesURL.appendingPathComponent("tags").appendingPathComponent(tag)
    }

    static func decode(_ data: Data, matching version: String) throws -> Release {
        let release = try decode(data)
        guard let expected = GitHubReleaseVersion(version), GitHubReleaseVersion(release.tagName) == expected else {
            throw LookupError.invalidRelease
        }
        return release
    }

    static func forVersion(_ version: String) async throws -> Release {
        guard let url = versionURL(version) else { throw LookupError.invalidRelease }
        do {
            return try await fetch(url, matching: version)
        } catch LookupError.unavailable {
            // The current publishing script uses a bare version; accept a v-prefixed
            // tag too, but only after the exact tag was not found.
            let alternate = version.lowercased().hasPrefix("v") ? String(version.dropFirst()) : "v" + version
            guard let fallback = versionURL(alternate) else { throw LookupError.invalidRelease }
            return try await fetch(fallback, matching: version)
        }
    }

    static func pageURL(_ page: Int) -> URL {
        var components = URLComponents(url: apiReleasesURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [URLQueryItem(name: "per_page", value: "100"), URLQueryItem(name: "page", value: String(page))]
        return components.url!
    }

    // GitHub orders release pages by publication/creation metadata, not SemVer.
    // Scan every page (up to a safety limit), then filter and sort numerically.
    static func releasesBetween(_ releases: [Release], installed: String, target: String) -> [Release] {
        guard let upper = GitHubReleaseVersion(target) else { return [] }
        let lower = GitHubReleaseVersion(installed)
        var byVersion: [GitHubReleaseVersion: Release] = [:]
        for release in releases {
            guard !release.draft, !release.prerelease, let number = GitHubReleaseVersion(release.tagName),
                  number == upper || (lower.map { number > $0 && number < upper } ?? false) else { continue }
            if let existing = byVersion[number] {
                // Prefer the exact target tag, or an unprefixed tag for older
                // releases. Never repeat notes for equivalent numeric versions.
                let preferred = release.tagName == (number == upper ? target : number.description)
                    || (existing.tagName.lowercased().hasPrefix("v") && !release.tagName.lowercased().hasPrefix("v"))
                if !preferred || (number == upper && existing.tagName == target) { continue }
            }
            byVersion[number] = release
        }
        return byVersion.sorted { $0.key > $1.key }.map(\.value)
    }

    static func history(from installed: String, through target: String, knownTarget: Release? = nil) async throws -> History {
        try await loadHistory(from: installed, through: target, knownTarget: knownTarget,
                              loadPage: { try await fetchPage($0) }, loadTarget: { try await forVersion($0) })
    }

    // Injectable requests allow pagination, partial results, and fallback to be
    // tested without touching GitHub or the actual updater.
    static func loadHistory(from installed: String, through target: String, knownTarget: Release? = nil,
                            maxPages: Int = 10,
                            loadPage: (Int) async throws -> Page,
                            loadTarget: (String) async throws -> Release) async throws -> History {
        guard let upper = GitHubReleaseVersion(target) else { throw LookupError.invalidRelease }
        var all: [Release] = []
        if let knownTarget, GitHubReleaseVersion(knownTarget.tagName) == upper { all.append(knownTarget) }
        var complete = true
        if let lower = GitHubReleaseVersion(installed), lower < upper {
            for index in 1...max(1, maxPages) {
                try Task.checkCancellation()
                do {
                    let page = try await loadPage(index)
                    // Keep only relevant versions instead of retaining every published body.
                    all = releasesBetween(all + page.releases, installed: installed, target: target)
                    if !page.hasNext { break }
                    if index == max(1, maxPages) { complete = false }
                } catch {
                    try Task.checkCancellation()
                    complete = false
                    break
                }
            }
        } else if GitHubReleaseVersion(installed) == nil {
            complete = false
        }
        var selected = releasesBetween(all, installed: installed, target: target)
        if !selected.contains(where: { GitHubReleaseVersion($0.tagName) == upper }) {
            do {
                let release = try await loadTarget(target)
                selected = releasesBetween(selected + [release], installed: installed, target: target)
            } catch {
                try Task.checkCancellation()
            }
        }
        try Task.checkCancellation()
        if !selected.contains(where: { GitHubReleaseVersion($0.tagName) == upper }) { complete = false }
        return History(releases: selected, targetVersion: target, isComplete: complete)
    }

    private static func fetchPage(_ page: Int) async throws -> Page {
        let (data, response) = try await responseData(pageURL(page))
        let releases = try JSONDecoder().decode([Release].self, from: data)
        // Follow the next-page signal, using our own fixed repository URL rather
        // than trusting arbitrary destinations supplied by a response header.
        let hasNext = response.value(forHTTPHeaderField: "Link")?
            .split(separator: ",").contains { $0.contains("rel=\"next\"") } ?? false
        return Page(releases: releases, hasNext: hasNext)
    }

    static func latest() async throws -> Release { try await fetch(latestURL) }

    private static func fetch(_ url: URL, matching version: String? = nil) async throws -> Release {
        let (data, _) = try await responseData(url)
        return try version.map { try decode(data, matching: $0) } ?? decode(data)
    }

    private static func responseData(_ url: URL) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 10)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("DynamicHelper", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LookupError.response(0) }
        switch http.statusCode {
        case 200: return (data, http)
        case 404: throw LookupError.unavailable
        case 403, 429: throw LookupError.rateLimited
        default: throw LookupError.response(http.statusCode)
        }
    }
}
