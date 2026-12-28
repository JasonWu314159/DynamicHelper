// Run: xcrun swiftc DynamicHelper/componet/SoftwareUpdate/GitHubReleaseLookup.swift Tests/SoftwareUpdate/main.swift -o /tmp/dh-update-tests && /tmp/dh-update-tests
import Foundation

func version(_ value: String) -> GitHubReleaseVersion { GitHubReleaseVersion(value)! }
precondition(version("4.0.10") > version("4.0.2"))
precondition(version("v4.1.0") > version("4.0.99"))
precondition(version("4.0.0") == version("v4"))
precondition(version("4.0") < version("4.0.1"))
precondition(version("10.0.0") > version("9.99.99"))
for invalid in ["", "v", "4..1", "4.0.0-beta", "4.0.0+build", "-4.0.0", "4.0.1.2.3", "99999999999999999999999.1"] {
    precondition(GitHubReleaseVersion(invalid) == nil)
}
let stable = Data(#"{"tag_name":"v4.1.0","draft":false,"prerelease":false}"#.utf8)
let decoded = try GitHubReleaseLookup.decode(stable)
precondition(decoded.tagName == "v4.1.0")
for json in [
    #"{"tag_name":"v4.1.0","draft":true,"prerelease":false}"#,
    #"{"tag_name":"v4.1.0","draft":false,"prerelease":true}"#,
    #"{"tag_name":"v4.1.0-beta","draft":false,"prerelease":false}"#
] {
    precondition((try? GitHubReleaseLookup.decode(Data(json.utf8))) == nil)
}
print("PASS: numeric release ordering, invalid version rejection, stable GitHub Release filtering.")
let notesData = Data(###"{"tag_name":"5.2.1","draft":false,"prerelease":false,"body":"## 新功能\n- 行程智慧提醒"}"###.utf8)
let notesRelease = try GitHubReleaseLookup.decode(notesData, matching: "5.2.1")
precondition(notesRelease.notes == "## 新功能\n- 行程智慧提醒")
precondition(notesRelease.releasePage.absoluteString.hasSuffix("/releases/tag/5.2.1"))
precondition(GitHubReleaseLookup.versionURL("5.2.1")?.absoluteString.hasSuffix("/releases/tags/5.2.1") == true)
precondition(GitHubReleaseLookup.versionURL("../latest") == nil)
precondition((try? GitHubReleaseLookup.decode(notesData, matching: "5.2.2")) == nil)
precondition(decoded.notes == nil)
let prefixed = try GitHubReleaseLookup.decode(notesData, matching: "v5.2.1")
precondition(prefixed.tagName == "5.2.1")
print("PASS: version-specific release notes, missing notes and version mismatch.")

// Jumping versions: include only stable releases above the installed version
// and no later than the exact update Sparkle selected, regardless of API order.
func release(_ tag: String, draft: Bool = false, prerelease: Bool = false) -> GitHubReleaseLookup.Release {
    .init(tagName: tag, draft: draft, prerelease: prerelease, body: "Changes for \(tag)")
}
let unordered = [
    release("5.2.0"), release("5.2.2"), release("5.2.10"), release("5.3.0"),
    release("5.4.0"), release("5.3.1-beta", prerelease: true), release("5.2.5", draft: true),
    release("v5.2.10"), release("5.1.0"), release("5.3.2", prerelease: true), release("unknown")
]
let between = GitHubReleaseLookup.releasesBetween(unordered, installed: "5.2.0", target: "5.3.0")
precondition(between.map(\.tagName) == ["5.3.0", "5.2.10", "5.2.2"])
let single = GitHubReleaseLookup.releasesBetween(unordered, installed: "5.2.10", target: "5.3.0")
precondition(single.map(\.tagName) == ["5.3.0"])
let equivalent = GitHubReleaseLookup.releasesBetween([release("5.3.0"), release("v5.3.0")], installed: "5.2.0", target: "v5.3.0")
precondition(equivalent.map(\.tagName) == ["v5.3.0"])

var requestedPages: [Int] = []
let completeHistory = try await GitHubReleaseLookup.loadHistory(from: "5.2.0", through: "5.3.0",
    loadPage: { page in
        requestedPages.append(page)
        return page == 1 ? .init(releases: [release("5.4.0"), release("5.2.2")], hasNext: true)
            : .init(releases: [release("5.3.0"), release("5.2.10")], hasNext: false)
    },
    loadTarget: { _ in preconditionFailure("Target was already in page 2") })
precondition(requestedPages == [1, 2])
precondition(completeHistory.isComplete)
precondition(completeHistory.releases.map(\.tagName) == ["5.3.0", "5.2.10", "5.2.2"])

let partialHistory = try await GitHubReleaseLookup.loadHistory(from: "5.2.0", through: "5.3.0",
    loadPage: { page in
        if page == 2 { throw GitHubReleaseLookup.LookupError.rateLimited }
        return .init(releases: [release("5.2.2")], hasNext: true)
    }, loadTarget: { release($0) })
precondition(!partialHistory.isComplete)
precondition(partialHistory.releases.map(\.tagName) == ["5.3.0", "5.2.2"])

let truncatedHistory = try await GitHubReleaseLookup.loadHistory(from: "5.2.0", through: "5.3.0",
    knownTarget: release("5.3.0"), maxPages: 1,
    loadPage: { _ in .init(releases: [release("5.2.2")], hasNext: true) },
    loadTarget: { _ in preconditionFailure("Known target should be preserved") })
precondition(!truncatedHistory.isComplete)
precondition(truncatedHistory.releases.map(\.tagName) == ["5.3.0", "5.2.2"])

let unavailableHistory = try await GitHubReleaseLookup.loadHistory(from: "5.2.0", through: "5.3.0",
    loadPage: { _ in throw GitHubReleaseLookup.LookupError.unavailable },
    loadTarget: { _ in throw GitHubReleaseLookup.LookupError.unavailable })
precondition(!unavailableHistory.isComplete && unavailableHistory.releases.isEmpty)
precondition(GitHubReleaseLookup.pageURL(2).absoluteString.hasSuffix("/releases?per_page=100&page=2"))
print("PASS: cumulative history ordering, exact boundaries, stable filtering, pagination, deduplication and partial fallback.")
