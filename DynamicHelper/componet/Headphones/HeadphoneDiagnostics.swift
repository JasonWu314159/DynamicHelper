// Temporary, local Xcode-console diagnostics. No persistent logs or telemetry.
import Foundation

enum HeadphoneDiagnostics {
    static func log(_ message: @autoclosure () -> String) {
        #if DEBUG
        print("[DH-HEADPHONE] \(message())")
        #endif
    }

    // A CoreAudio model string can contain a Bluetooth address. Keep useful
    // model information while excluding hardware addresses from copied logs.
    static func safe(_ value: String) -> String {
        value.replacingOccurrences(of: "(?i)[0-9a-f]{2}(?:[:-][0-9a-f]{2}){5}",
                                   with: "[address]", options: .regularExpression)
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
    }
}
