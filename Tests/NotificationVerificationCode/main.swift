// Run with xcrun swiftc -module-cache-path /tmp/dynamichelper-otp-modules DynamicHelper/componet/IslandNotifications/NotificationVerificationCode.swift Tests/NotificationVerificationCode/main.swift -o /tmp/dynamichelper-otp-tests
import AppKit

typealias Candidate = NotificationVerificationCode.Candidate

let chinese = Candidate(title: "登入通知", body: "你的登入驗證碼004812，五分鐘內有效。")
precondition(chinese?.code == "004812")
precondition(chinese?.redactedText.contains("004812") == false)

let english = Candidate(title: nil, body: "Your sign-in code is A82X9.")
precondition(english?.code == "A82X9")
precondition(english?.redactedText.contains("A82X9") == false)
let cardTransaction = Candidate(title: "DynamicHelper Test",
    body: "【測試銀行通知】防詐勿給他人！卡號末碼1123網路交易新臺幣TWD$15,096元，點網頁識別碼KAXE輸入驗證碼5335，5分鐘內有效")
precondition(cardTransaction?.code == "5335")
precondition(cardTransaction?.redactedText.contains("1123") == false)
precondition(cardTransaction?.redactedText.contains("5335") == false)
precondition(Candidate(title: nil, body: "Card ending in 1123. Your verification code is 0535.")?.code == "0535")
precondition(Candidate(title: nil, body: "卡號末碼1123，請輸入驗證碼") == nil)
precondition(Candidate(title: nil, body: "驗證碼5335或1412，5分鐘內有效") == nil)
precondition(Candidate(title: nil, body: "驗證碼5335，驗證碼1412") == nil)
precondition(Candidate(title: nil, body: "Login verification code 123456 or 987654") == nil)
precondition(Candidate(title: nil, body: "Login verification code 9991234567890") == nil)
precondition(Candidate(title: "Order placed", body: "Your order number is 512345.") == nil)
precondition(Candidate(title: "Package ready", body: "Your pickup verification code is 512345.") == nil)
precondition(Candidate(title: "取貨通知", body: "您的驗證碼為 512345。") == nil)

MainActor.assumeIsolated {
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let version = board.changeCount
    precondition(NotificationVerificationCode.copy("004812", to: board, unchangedSince: version))
    precondition(board.string(forType: .string) == "004812")
    precondition(board.types?.contains(NotificationVerificationCode.pasteboardMarker) == true)
    precondition(!NotificationVerificationCode.copy("1234", to: board, unchangedSince: version))
    precondition(board.string(forType: .string) == "004812")
}
print("PASS: candidate validation, order and pickup exclusion, marked clipboard writes, and clipboard version guard")
