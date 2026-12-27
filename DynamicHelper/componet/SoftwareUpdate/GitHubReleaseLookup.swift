// Read-only GitHub release lookup for development builds and unconfigured
// installers. It never downloads executable code or performs installation.
import Foundation

struct GitHubReleaseVersion: Comparable, CustomStringConvertible {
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
    static let latestURL = URL(string: "https://api.github.com/repos/JasonWu314159/DynamicHelper/releases/latest")!

    struct Release: Decodable {
        let tagName: String
        let draft: Bool
        let prerelease: Bool

        private enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case draft, prerelease
        }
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

    static func latest() async throws -> Release {
        var request = URLRequest(url: latestURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("DynamicHelper", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw LookupError.response(0) }
        switch http.statusCode {
        case 200: return try decode(data)
        case 404: throw LookupError.unavailable
        case 403, 429: throw LookupError.rateLimited
        default: throw LookupError.response(http.statusCode)
        }
    }
}
