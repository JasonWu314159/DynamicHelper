// Run with RemoteClipboardEchoPolicy.swift. No real clipboard or sockets touched.
import Foundation

let a = RemoteClipboardEchoPolicy.fingerprint("first\nsecond")
let windowsA = RemoteClipboardEchoPolicy.fingerprint("first\r\nsecond")
let b = RemoteClipboardEchoPolicy.fingerprint("another copy")
precondition(a == windowsA)
precondition(a != RemoteClipboardEchoPolicy.fingerprint("first\nsecond\n"))
precondition(a != RemoteClipboardEchoPolicy.fingerprint("first\n second"))

var state = RemoteClipboardEchoPolicy()
precondition(state.shouldSend(a))
precondition(!state.shouldSend(windowsA))
precondition(!RemoteClipboardEchoPolicy.needsPasteboardWrite(incoming: windowsA, current: a))
precondition(RemoteClipboardEchoPolicy.needsPasteboardWrite(incoming: b, current: a))
state.noteSynchronized(b)
precondition(!state.shouldSend(b))
precondition(state.shouldSend(a)) // Intentional A -> B -> A still works.
state.reset()
precondition(state.shouldSend(a)) // A file/non-text copy or reconnect resets dedup.

// Simulate the two sync tools delivering the same string repeatedly.
var board = a
var writes = 0
var broadcasts = 0
state.noteSynchronized(a)
for _ in 0..<1000 {
    let incoming = windowsA
    state.noteSynchronized(incoming)
    if RemoteClipboardEchoPolicy.needsPasteboardWrite(incoming: incoming, current: board) {
        board = incoming
        writes += 1
    }
    if state.shouldSend(board) { broadcasts += 1 }
}
precondition(writes == 0 && broadcasts == 0)
precondition(RemoteClipboardEchoPolicy.needsPasteboardWrite(incoming: a, current: nil))
print("PASS: identical content, line ending normalization, new copies, non-text reset and 1000 repeated DeskIn-style echoes.")
