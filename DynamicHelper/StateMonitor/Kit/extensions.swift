//
//  extensions.swift
//  DynamicHelper
//

import Foundation

private final class RegexCache {
    static let shared = RegexCache()
    private let cache = NSCache<NSString, NSRegularExpression>()
    
    func regex(pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression? {
        let key = "\(options.rawValue):\(pattern)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        guard let compiled = try? NSRegularExpression(pattern: pattern, options: options) else {
            return nil
        }
        cache.setObject(compiled, forKey: key)
        return compiled
    }
}

extension String: @retroactive LocalizedError {
    public var errorDescription: String? { return self }
    
    public func condenseWhitespace() -> String {
        let components = self.components(separatedBy: .whitespacesAndNewlines)
        return components.filter { !$0.isEmpty }.joined(separator: " ")
    }
    
    public func findAndCrop(pattern: String) -> (cropped: String, remain: String) {
        guard let regex = RegexCache.shared.regex(pattern: pattern) else {
            return ("", self)
        }
        let range = NSRange(self.startIndex..., in: self)
        
        if let match = regex.firstMatch(in: self, options: [], range: range),
           let swiftRange = Range(match.range, in: self) {
            let cropped = String(self[swiftRange]).trimmingCharacters(in: .whitespaces)
            let remaining = self.replacingOccurrences(of: cropped, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
            return (cropped, remaining)
        }
        
        return ("", self)
    }
    
    public func find(pattern: String) -> String {
        guard let regex = RegexCache.shared.regex(pattern: pattern) else {
            return ""
        }
        let stringRange = NSRange(self.startIndex..., in: self)
        
        if let searchRange = regex.firstMatch(in: self, options: [], range: stringRange),
           let swiftRange = Range(searchRange.range, in: self) {
            return String(self[swiftRange]).trimmingCharacters(in: .whitespaces)
        }
        
        return ""
    }
    
    public var trimmed: String {
        var buf = [UInt8]()
        var trimming = true
        for c in self.utf8 {
            if trimming && c < 33 { continue }
            trimming = false
            buf.append(c)
        }
        while let last = buf.last, last < 33 {
            buf.removeLast()
        }
        buf.append(0)
        return String(cString: buf)
    }
    
    public func matches(_ regex: String) -> Bool {
        return self.range(of: regex, options: .regularExpression, range: nil, locale: nil) != nil
    }
    
    public func removedRegexMatches(pattern: String, replaceWith: String = "") -> String {
        guard let regex = RegexCache.shared.regex(pattern: pattern, options: .caseInsensitive) else {
            return self
        }
        let range = NSRange(self.startIndex..., in: self)
        return regex.stringByReplacingMatches(in: self, options: [], range: range, withTemplate: replaceWith)
    }
    
    func removingWhitespaces() -> String {
        return components(separatedBy: .whitespaces).joined()
    }
}

public extension Double {
    func power(_ unit: String) -> Double {
        switch unit {
        case "mJ": return self / 1e3
        case "uJ": return self / 1e6
        case "nJ": return self / 1e9
        default: return 0
        }
    }
}

public extension OperatingSystemVersion {
    func getFullVersion(separator: String = ".") -> String {
        return "\(majorVersion)\(separator)\(minorVersion)\(separator)\(patchVersion)"
    }
}
