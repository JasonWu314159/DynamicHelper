#pragma once

#include <cstdint>
#include <optional>

namespace dh {

struct WinKeyMapping {
    uint16_t scanCode = 0;   // PS/2 Set 1 hardware scan code (works across all IMEs & Winlogon)
    bool extended = false;   // Requires KEYEVENTF_EXTENDEDKEY
    uint16_t vkFallback = 0; // Fallback Virtual-Key code when scanCode == 0 (e.g. F13-F19)
};

namespace keymap {

/// Maps macOS virtual keyCode -> USB HID Keyboard/Keypad Usage (Page 0x07).
/// Matches DynamicHelper/componet/RemoteControl/keycodeTrans.swift verbatim.
inline uint16_t hidUsageFromMacKeyCode(uint16_t macKeyCode) {
    switch (macKeyCode) {
        // Letters A-Z
        case 0:   return 0x04; // A
        case 11:  return 0x05; // B
        case 8:   return 0x06; // C
        case 2:   return 0x07; // D
        case 14:  return 0x08; // E
        case 3:   return 0x09; // F
        case 5:   return 0x0A; // G
        case 4:   return 0x0B; // H
        case 34:  return 0x0C; // I
        case 38:  return 0x0D; // J
        case 40:  return 0x0E; // K
        case 37:  return 0x0F; // L
        case 46:  return 0x10; // M
        case 45:  return 0x11; // N
        case 31:  return 0x12; // O
        case 35:  return 0x13; // P
        case 12:  return 0x14; // Q
        case 15:  return 0x15; // R
        case 1:   return 0x16; // S
        case 17:  return 0x17; // T
        case 32:  return 0x18; // U
        case 9:   return 0x19; // V
        case 13:  return 0x1A; // W
        case 7:   return 0x1B; // X
        case 16:  return 0x1C; // Y
        case 6:   return 0x1D; // Z

        // Number row & symbols
        case 18:  return 0x1E; // 1
        case 19:  return 0x1F; // 2
        case 20:  return 0x20; // 3
        case 21:  return 0x21; // 4
        case 23:  return 0x22; // 5
        case 22:  return 0x23; // 6
        case 26:  return 0x24; // 7
        case 28:  return 0x25; // 8
        case 25:  return 0x26; // 9
        case 29:  return 0x27; // 0
        case 36:  return 0x28; // Return / Enter
        case 53:  return 0x29; // Escape
        case 51:  return 0x2A; // Backspace
        case 48:  return 0x2B; // Tab
        case 49:  return 0x2C; // Space
        case 27:  return 0x2D; // -
        case 24:  return 0x2E; // =
        case 33:  return 0x2F; // [
        case 30:  return 0x30; // ]
        case 42:  return 0x31; // backslash
        case 41:  return 0x33; // ;
        case 39:  return 0x34; // '
        case 50:  return 0x35; // `
        case 43:  return 0x36; // ,
        case 47:  return 0x37; // .
        case 44:  return 0x38; // /

        // Control & Function keys
        case 57:  return 0x39; // Caps Lock
        case 122: return 0x3A; // F1
        case 120: return 0x3B; // F2
        case 99:  return 0x3C; // F3
        case 118: return 0x3D; // F4
        case 96:  return 0x3E; // F5
        case 97:  return 0x3F; // F6
        case 98:  return 0x40; // F7
        case 100: return 0x41; // F8
        case 101: return 0x42; // F9
        case 109: return 0x43; // F10
        case 103: return 0x44; // F11
        case 111: return 0x45; // F12

        // Navigation
        case 114: return 0x49; // Insert / Help
        case 115: return 0x4A; // Home
        case 116: return 0x4B; // Page Up
        case 117: return 0x4C; // Forward Delete
        case 119: return 0x4D; // End
        case 121: return 0x4E; // Page Down
        case 124: return 0x4F; // Right Arrow
        case 123: return 0x50; // Left Arrow
        case 125: return 0x51; // Down Arrow
        case 126: return 0x52; // Up Arrow

        // Numpad
        case 71:  return 0x53; // Num Lock
        case 75:  return 0x54; // Numpad /
        case 67:  return 0x55; // Numpad *
        case 78:  return 0x56; // Numpad -
        case 69:  return 0x57; // Numpad +
        case 76:  return 0x58; // Numpad Enter
        case 83:  return 0x59; // Numpad 1
        case 84:  return 0x5A; // Numpad 2
        case 85:  return 0x5B; // Numpad 3
        case 86:  return 0x5C; // Numpad 4
        case 87:  return 0x5D; // Numpad 5
        case 88:  return 0x5E; // Numpad 6
        case 89:  return 0x5F; // Numpad 7
        case 91:  return 0x60; // Numpad 8
        case 92:  return 0x61; // Numpad 9
        case 82:  return 0x62; // Numpad 0
        case 65:  return 0x63; // Numpad .
        case 81:  return 0x67; // Numpad =

        // F13-F19
        case 105: return 0x68; // F13
        case 107: return 0x69; // F14
        case 113: return 0x6A; // F15
        case 106: return 0x6B; // F16
        case 64:  return 0x6C; // F17
        case 79:  return 0x6D; // F18
        case 80:  return 0x6E; // F19

        // Modifiers
        case 59:  return 0xE0; // Left Control
        case 56:  return 0xE1; // Left Shift
        case 58:  return 0xE2; // Left Option (Alt)
        case 55:  return 0xE3; // Left Command (GUI / Win)
        case 62:  return 0xE4; // Right Control
        case 60:  return 0xE5; // Right Shift
        case 61:  return 0xE6; // Right Option (Alt)
        case 54:  return 0xE7; // Right Command (GUI / Win)

        default:  return 0x00;
    }
}

/// Optional Command <-> Control swap for Mac-style Ctrl+C/V muscle memory on Windows.
inline uint16_t applyModifierSwap(uint16_t hidUsage, bool swapCommandAndControl) {
    if (!swapCommandAndControl) return hidUsage;
    switch (hidUsage) {
        case 0xE3: return 0xE0; // Left Cmd  -> Left Ctrl
        case 0xE7: return 0xE4; // Right Cmd -> Right Ctrl
        case 0xE0: return 0xE3; // Left Ctrl -> Left Win
        case 0xE4: return 0xE7; // Right Ctrl -> Right Win
        default:   return hidUsage;
    }
}

/// Maps USB HID Usage Page 0x07 -> Windows PS/2 Set 1 hardware scan code + extended flag.
inline std::optional<WinKeyMapping> winKeyFromHidUsage(uint16_t hidUsage, bool swapCommandAndControl = false) {
    const uint16_t u = applyModifierSwap(hidUsage, swapCommandAndControl);
    switch (u) {
        // Letters A-Z
        case 0x04: return WinKeyMapping{0x1E, false, 0x41}; // A
        case 0x05: return WinKeyMapping{0x30, false, 0x42}; // B
        case 0x06: return WinKeyMapping{0x2E, false, 0x43}; // C
        case 0x07: return WinKeyMapping{0x20, false, 0x44}; // D
        case 0x08: return WinKeyMapping{0x12, false, 0x45}; // E
        case 0x09: return WinKeyMapping{0x21, false, 0x46}; // F
        case 0x0A: return WinKeyMapping{0x22, false, 0x47}; // G
        case 0x0B: return WinKeyMapping{0x23, false, 0x48}; // H
        case 0x0C: return WinKeyMapping{0x17, false, 0x49}; // I
        case 0x0D: return WinKeyMapping{0x24, false, 0x4A}; // J
        case 0x0E: return WinKeyMapping{0x25, false, 0x4B}; // K
        case 0x0F: return WinKeyMapping{0x26, false, 0x4C}; // L
        case 0x10: return WinKeyMapping{0x32, false, 0x4D}; // M
        case 0x11: return WinKeyMapping{0x31, false, 0x4E}; // N
        case 0x12: return WinKeyMapping{0x18, false, 0x4F}; // O
        case 0x13: return WinKeyMapping{0x19, false, 0x50}; // P
        case 0x14: return WinKeyMapping{0x10, false, 0x51}; // Q
        case 0x15: return WinKeyMapping{0x13, false, 0x52}; // R
        case 0x16: return WinKeyMapping{0x1F, false, 0x53}; // S
        case 0x17: return WinKeyMapping{0x14, false, 0x54}; // T
        case 0x18: return WinKeyMapping{0x16, false, 0x55}; // U
        case 0x19: return WinKeyMapping{0x2F, false, 0x56}; // V
        case 0x1A: return WinKeyMapping{0x11, false, 0x57}; // W
        case 0x1B: return WinKeyMapping{0x2D, false, 0x58}; // X
        case 0x1C: return WinKeyMapping{0x15, false, 0x59}; // Y
        case 0x1D: return WinKeyMapping{0x2C, false, 0x5A}; // Z

        // Number row & symbols
        case 0x1E: return WinKeyMapping{0x02, false, 0x31}; // 1
        case 0x1F: return WinKeyMapping{0x03, false, 0x32}; // 2
        case 0x20: return WinKeyMapping{0x04, false, 0x33}; // 3
        case 0x21: return WinKeyMapping{0x05, false, 0x34}; // 4
        case 0x22: return WinKeyMapping{0x06, false, 0x35}; // 5
        case 0x23: return WinKeyMapping{0x07, false, 0x36}; // 6
        case 0x24: return WinKeyMapping{0x08, false, 0x37}; // 7
        case 0x25: return WinKeyMapping{0x09, false, 0x38}; // 8
        case 0x26: return WinKeyMapping{0x0A, false, 0x39}; // 9
        case 0x27: return WinKeyMapping{0x0B, false, 0x30}; // 0
        case 0x28: return WinKeyMapping{0x1C, false, 0x0D}; // Enter
        case 0x29: return WinKeyMapping{0x01, false, 0x1B}; // Escape
        case 0x2A: return WinKeyMapping{0x0E, false, 0x08}; // Backspace
        case 0x2B: return WinKeyMapping{0x0F, false, 0x09}; // Tab
        case 0x2C: return WinKeyMapping{0x39, false, 0x20}; // Space
        case 0x2D: return WinKeyMapping{0x0C, false, 0xBD}; // -
        case 0x2E: return WinKeyMapping{0x0D, false, 0xBB}; // =
        case 0x2F: return WinKeyMapping{0x1A, false, 0xDB}; // [
        case 0x30: return WinKeyMapping{0x1B, false, 0xDD}; // ]
        case 0x31: return WinKeyMapping{0x2B, false, 0xDC}; // backslash
        case 0x33: return WinKeyMapping{0x27, false, 0xBA}; // ;
        case 0x34: return WinKeyMapping{0x28, false, 0xDE}; // '
        case 0x35: return WinKeyMapping{0x29, false, 0xC0}; // `
        case 0x36: return WinKeyMapping{0x33, false, 0xBC}; // ,
        case 0x37: return WinKeyMapping{0x34, false, 0xBE}; // .
        case 0x38: return WinKeyMapping{0x35, false, 0xBF}; // /

        // Control & Function keys
        case 0x39: return WinKeyMapping{0x3A, false, 0x14}; // Caps Lock
        case 0x3A: return WinKeyMapping{0x3B, false, 0x70}; // F1
        case 0x3B: return WinKeyMapping{0x3C, false, 0x71}; // F2
        case 0x3C: return WinKeyMapping{0x3D, false, 0x72}; // F3
        case 0x3D: return WinKeyMapping{0x3E, false, 0x73}; // F4
        case 0x3E: return WinKeyMapping{0x3F, false, 0x74}; // F5
        case 0x3F: return WinKeyMapping{0x40, false, 0x75}; // F6
        case 0x40: return WinKeyMapping{0x41, false, 0x76}; // F7
        case 0x41: return WinKeyMapping{0x42, false, 0x77}; // F8
        case 0x42: return WinKeyMapping{0x43, false, 0x78}; // F9
        case 0x43: return WinKeyMapping{0x44, false, 0x79}; // F10
        case 0x44: return WinKeyMapping{0x57, false, 0x7A}; // F11
        case 0x45: return WinKeyMapping{0x58, false, 0x7B}; // F12

        // Navigation (all extended scan codes on PS/2 Set 1)
        case 0x49: return WinKeyMapping{0x52, true,  0x2D}; // Insert
        case 0x4A: return WinKeyMapping{0x47, true,  0x24}; // Home
        case 0x4B: return WinKeyMapping{0x49, true,  0x21}; // Page Up
        case 0x4C: return WinKeyMapping{0x53, true,  0x2E}; // Delete
        case 0x4D: return WinKeyMapping{0x4F, true,  0x23}; // End
        case 0x4E: return WinKeyMapping{0x51, true,  0x22}; // Page Down
        case 0x4F: return WinKeyMapping{0x4D, true,  0x27}; // Right Arrow
        case 0x50: return WinKeyMapping{0x4B, true,  0x25}; // Left Arrow
        case 0x51: return WinKeyMapping{0x50, true,  0x28}; // Down Arrow
        case 0x52: return WinKeyMapping{0x48, true,  0x26}; // Up Arrow

        // Numpad
        case 0x53: return WinKeyMapping{0x45, true,  0x90}; // Num Lock
        case 0x54: return WinKeyMapping{0x35, true,  0x6F}; // Numpad /
        case 0x55: return WinKeyMapping{0x37, false, 0x6A}; // Numpad *
        case 0x56: return WinKeyMapping{0x4A, false, 0x6D}; // Numpad -
        case 0x57: return WinKeyMapping{0x4E, false, 0x6B}; // Numpad +
        case 0x58: return WinKeyMapping{0x1C, true,  0x0D}; // Numpad Enter
        case 0x59: return WinKeyMapping{0x4F, false, 0x61}; // Numpad 1
        case 0x5A: return WinKeyMapping{0x50, false, 0x62}; // Numpad 2
        case 0x5B: return WinKeyMapping{0x51, false, 0x63}; // Numpad 3
        case 0x5C: return WinKeyMapping{0x4B, false, 0x64}; // Numpad 4
        case 0x5D: return WinKeyMapping{0x4C, false, 0x65}; // Numpad 5
        case 0x5E: return WinKeyMapping{0x4D, false, 0x66}; // Numpad 6
        case 0x5F: return WinKeyMapping{0x47, false, 0x67}; // Numpad 7
        case 0x60: return WinKeyMapping{0x48, false, 0x68}; // Numpad 8
        case 0x61: return WinKeyMapping{0x49, false, 0x69}; // Numpad 9
        case 0x62: return WinKeyMapping{0x52, false, 0x60}; // Numpad 0
        case 0x63: return WinKeyMapping{0x53, false, 0x6E}; // Numpad .
        case 0x67: return WinKeyMapping{0x59, false, 0x92}; // Numpad =

        // Extended Function keys F13-F19
        case 0x68: return WinKeyMapping{0x64, false, 0x7C}; // F13
        case 0x69: return WinKeyMapping{0x65, false, 0x7D}; // F14
        case 0x6A: return WinKeyMapping{0x66, false, 0x7E}; // F15
        case 0x6B: return WinKeyMapping{0x67, false, 0x7F}; // F16
        case 0x6C: return WinKeyMapping{0x68, false, 0x80}; // F17
        case 0x6D: return WinKeyMapping{0x69, false, 0x81}; // F18
        case 0x6E: return WinKeyMapping{0x6A, false, 0x82}; // F19

        // Modifiers
        case 0xE0: return WinKeyMapping{0x1D, false, 0xA2}; // Left Control
        case 0xE1: return WinKeyMapping{0x2A, false, 0xA0}; // Left Shift
        case 0xE2: return WinKeyMapping{0x38, false, 0xA4}; // Left Alt
        case 0xE3: return WinKeyMapping{0x5B, true,  0x5B}; // Left Win (GUI)
        case 0xE4: return WinKeyMapping{0x1D, true,  0xA3}; // Right Control
        case 0xE5: return WinKeyMapping{0x36, false, 0xA1}; // Right Shift
        case 0xE6: return WinKeyMapping{0x38, true,  0xA5}; // Right Alt
        case 0xE7: return WinKeyMapping{0x5C, true,  0x5C}; // Right Win (GUI)

        default:   return std::nullopt;
    }
}

inline bool isModifierHidUsage(uint16_t hidUsage) {
    return hidUsage >= 0xE0 && hidUsage <= 0xE7;
}

} // namespace keymap
} // namespace dh
