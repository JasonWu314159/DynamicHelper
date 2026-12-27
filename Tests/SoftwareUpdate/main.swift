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
