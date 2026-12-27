#pragma once

#include <algorithm>
#include <cctype>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <optional>
#include <set>
#include <string>
#include <vector>

namespace dh {

// Exact macOS CGEventType rawValue constants emitted by DynamicHelper/RemoteInputInterceptor.swift
enum class MacEventType : int {
    LeftMouseDown     = 1,
    LeftMouseUp       = 2,
    RightMouseDown    = 3,
    RightMouseUp      = 4,
    MouseMoved        = 5,
    LeftMouseDragged  = 6,
    RightMouseDragged = 7,
    KeyDown           = 10,
    KeyUp             = 11,
    FlagsChanged      = 12,
    ScrollWheel       = 22,
    OtherMouseDown    = 25,
    OtherMouseUp      = 26,
    OtherMouseDragged = 27
};

enum class ScreenEdge : uint8_t {
    None = 0,
    Left,
    Right,
    Top,
    Bottom
};

struct FileManifestEntry {
    std::string name; // Safe relative POSIX path (e.g. "foo.pdf" or "MyFolder/sub/bar.png")
    uint64_t size = 0;
    bool isDir = false;
};

struct RemoteInputMessage {
    enum class Kind {
        InputEvent,
        ClipboardSync,
        ClipboardHistory,
        ReleaseAll,
        EdgeEnter,
        BoundaryConfig,
        FileSession,
        FileOffer,
        ShelfRemove,
        ShelfClear
    };

    Kind kind = Kind::InputEvent;
    std::string clipboardText;
    std::vector<std::string> clipboardHistoryItems;

    // Bidirectional edge crossing fields (for EdgeEnter & BoundaryConfig)
    ScreenEdge edge = ScreenEdge::None;
    ScreenEdge returnEdge = ScreenEdge::None;
    double edgePosition = 0.5;            // Normalized [0.0, 1.0] along edge (top->bottom or left->right)
    double edgeMinPos = 0.0;              // Active overlap start [0.0, 1.0] on Windows return edge
    double edgeMaxPos = 1.0;              // Active overlap end [0.0, 1.0] on Windows return edge
    bool boundaryEnabled = false;

    // File transfer & Dynamic Shelf sync fields (never log or persist token!)
    int fileSessionVersion = 0;
    std::string fileSessionToken;
    std::string fileOfferId;
    std::string fileOfferTarget = "clipboard"; // "clipboard" or "shelf"
    std::vector<FileManifestEntry> fileOfferFiles;
    std::string shelfFileName;

    MacEventType eventType = MacEventType::MouseMoved;
    uint16_t macKeyCode = 0;
    uint16_t hidPage = 0;
    uint16_t hidUsage = 0;
    std::vector<uint16_t> modifiersUsage;
    std::optional<bool> modifierPressed;  // Explicit press/release state from macOS flagsChanged
    int buttonNumber = 0;                 // 0:Left, 1:Right, 2:Middle, 3:X1(Back), 4:X2(Forward)
    double deltaX = 0.0;
    double deltaY = 0.0;
    double scrollDeltaX = 0.0;
    double scrollDeltaY = 0.0;
    bool scrollContinuous = false;        // true: trackpad pixel delta; false: mouse wheel notch
};

/// 18-byte big-endian binary UDP packet for ultra-low-latency mouse moves & smooth scrolling.
/// Layout: [0..3] magic 'DHMV' | [4..7] seq | [8] kind (1=Move, 2=Scroll) | [9] flags (bit0=continuous)
///       | [10..11] dx (int16) | [12..13] dy (int16) | [14..15] scrollX*10 (int16) | [16..17] scrollY*10 (int16)
struct BinaryUdpPacket {
    static constexpr uint32_t kMagic = 0x44484D56u; // "DHMV"
    static constexpr size_t kByteSize = 18;

    enum class Kind : uint8_t {
        MouseMove = 1,
        Scroll = 2
    };

    uint32_t seq = 0;
    Kind kind = Kind::MouseMove;
    uint8_t flags = 0;
    int16_t dx = 0;
    int16_t dy = 0;
    int16_t scrollX10 = 0;
    int16_t scrollY10 = 0;

    bool isContinuousScroll() const { return (flags & 0x01u) != 0; }
};

enum class FileChannelResponseKind : uint8_t {
    None = 0,
    FileReady,
    FileDone,
    FileError
};

struct FileChannelResponse {
    FileChannelResponseKind kind = FileChannelResponseKind::None;
    std::string id;
    std::string errorMessage;
};

namespace protocol {

inline constexpr size_t kMaxFileTransferCount = 1024;
inline constexpr uint64_t kMaxFileTransferTotalBytes = 2ULL * 1024ULL * 1024ULL * 1024ULL; // 2 GiB
inline constexpr size_t kMaxFileChannelHeaderBytes = 512 * 1024; // 512 KiB
inline constexpr size_t kMaxFolderDepth = 32;

inline std::string escapeJsonString(const std::string& input) {
    std::string out;
    out.reserve(input.size() + 8);
    for (unsigned char c : input) {
        switch (c) {
            case '"':  out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\b': out += "\\b"; break;
            case '\f': out += "\\f"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (c < 0x20) {
                    char buf[7];
                    std::snprintf(buf, sizeof(buf), "\\u%04x", c);
                    out += buf;
                } else {
                    out.push_back(static_cast<char>(c));
                }
                break;
        }
    }
    return out;
}

inline const char* screenEdgeToString(ScreenEdge edge) {
    switch (edge) {
        case ScreenEdge::Left:   return "left";
        case ScreenEdge::Right:  return "right";
        case ScreenEdge::Top:    return "top";
        case ScreenEdge::Bottom: return "bottom";
        default:                 return "none";
    }
}

inline ScreenEdge parseScreenEdge(const std::string& raw) {
    if (raw == "left") return ScreenEdge::Left;
    if (raw == "right") return ScreenEdge::Right;
    if (raw == "top") return ScreenEdge::Top;
    if (raw == "bottom") return ScreenEdge::Bottom;
    return ScreenEdge::None;
}

inline double clampUnit(double v) {
    if (!(v >= 0.0)) return 0.0;
    if (v > 1.0) return 1.0;
    return v;
}

inline bool isValidUuidString(const std::string& s) {
    if (s.size() != 36) return false;
    for (size_t i = 0; i < 36; ++i) {
        char c = s[i];
        if (i == 8 || i == 13 || i == 18 || i == 23) {
            if (c != '-') return false;
        } else {
            if (!std::isxdigit(static_cast<unsigned char>(c))) return false;
        }
    }
    return true;
}

inline std::string toAsciiLower(const std::string& s) {
    std::string out = s;
    for (char& c : out) {
        if (c >= 'A' && c <= 'Z') c = static_cast<char>(c - 'A' + 'a');
    }
    return out;
}

/// Validates a single UTF-8 basename for safe cross-platform / Windows storage.
inline bool isValidTransferBasename(const std::string& name) {
    if (name.empty() || name.size() > 255) return false;
    if (name == "." || name == "..") return false;
    if (name.back() == ' ' || name.back() == '.') return false;

    for (unsigned char c : name) {
        if (c < 0x20 || c == 0x7F) return false;
        switch (c) {
            case '/':
            case '\\':
            case ':':
            case '<':
            case '>':
            case '"':
            case '|':
            case '?':
            case '*':
                return false;
            default:
                break;
        }
    }

    // Reject Windows reserved device names (with or without extension, case-insensitive)
    std::string stem = name;
    size_t dotPos = stem.find('.');
    if (dotPos != std::string::npos) {
        stem = stem.substr(0, dotPos);
    }
    while (!stem.empty() && stem.back() == ' ') {
        stem.pop_back();
    }
    std::string lowerStem = toAsciiLower(stem);
    static constexpr const char* kReserved[] = {
        "con", "prn", "aux", "nul",
        "com1", "com2", "com3", "com4", "com5", "com6", "com7", "com8", "com9",
        "lpt1", "lpt2", "lpt3", "lpt4", "lpt5", "lpt6", "lpt7", "lpt8", "lpt9"
    };
    for (const char* r : kReserved) {
        if (lowerStem == r) return false;
    }
    return true;
}

/// Validates a relative POSIX transfer path ("foo.pdf" or "Folder/sub/file.txt").
/// Every segment must pass `isValidTransferBasename`; rejects leading/trailing/double slashes,
/// backslashes, colons, path traversal, Windows reserved names, and excessive depth.
inline bool isValidTransferRelativePath(const std::string& relPath) {
    if (relPath.empty() || relPath.size() > 512) return false;
    if (relPath.front() == '/' || relPath.back() == '/') return false;

    size_t start = 0;
    size_t depth = 0;
    while (start < relPath.size()) {
        size_t slash = relPath.find('/', start);
        std::string seg = (slash == std::string::npos)
            ? relPath.substr(start)
            : relPath.substr(start, slash - start);
        if (!isValidTransferBasename(seg)) return false;
        ++depth;
        if (depth > kMaxFolderDepth) return false;
        if (slash == std::string::npos) break;
        start = slash + 1;
    }
    return depth > 0;
}

/// Extracts the top-level root segment of a relative POSIX path ("Folder/a/b" -> "Folder").
inline std::string topLevelSegmentOf(const std::string& relPath) {
    size_t slash = relPath.find('/');
    return (slash == std::string::npos) ? relPath : relPath.substr(0, slash);
}

inline bool validateFileManifest(const std::vector<FileManifestEntry>& files, uint64_t* outTotalBytes = nullptr) {
    if (files.empty() || files.size() > kMaxFileTransferCount) return false;
    uint64_t total = 0;
    std::set<std::string> seenLowerPaths;
    std::set<std::string> fileLowerPaths;
    std::set<std::string> dirLowerPaths;

    for (const auto& entry : files) {
        if (!isValidTransferRelativePath(entry.name)) return false;
        if (entry.isDir && entry.size != 0) return false;
        if (entry.size > kMaxFileTransferTotalBytes || total > kMaxFileTransferTotalBytes - entry.size) {
            return false;
        }
        total += entry.size;
        std::string lower = toAsciiLower(entry.name);
        if (!seenLowerPaths.insert(lower).second) {
            return false; // Duplicate path
        }
        if (entry.isDir) {
            dirLowerPaths.insert(lower);
        } else {
            fileLowerPaths.insert(lower);
        }
    }

    // Ensure no ancestor of any entry collides with a regular file entry
    for (const auto& lower : seenLowerPaths) {
        size_t slash = lower.find('/');
        while (slash != std::string::npos) {
            std::string parent = lower.substr(0, slash);
            if (fileLowerPaths.count(parent) > 0) {
                return false;
            }
            slash = lower.find('/', slash + 1);
        }
    }

    if (outTotalBytes) *outTotalBytes = total;
    return true;
}

/// Builds the exact handshake message expected by DynamicHelper's SocketServer.handleClient()
inline std::string makeComputerInfoMessage(const std::string& computerName,
                                           const std::string& osName = "Windows",
                                           uint16_t udpInputPort = 59621,
                                           bool supportsEdgeReturn = true,
                                           int fileTransferVersion = 2) {
    return "computerInfo:{\"name\":\"" + escapeJsonString(computerName) +
           "\",\"os\":\"" + escapeJsonString(osName) +
           "\",\"udpPort\":" + std::to_string(udpInputPort) +
           ",\"edgeReturn\":" + (supportsEdgeReturn ? "true" : "false") +
           ",\"fileTransfer\":" + std::to_string(fileTransferVersion) + "}\n";
}

inline std::string makeShelfRemoveMessage(const std::string& fileName) {
    return "shelfRemove:{\"name\":\"" + escapeJsonString(fileName) + "\"}\n";
}

inline std::string makeShelfClearMessage() {
    return "shelfClear:{}\n";
}

inline std::string makeFileChannelDownloadHeader(const std::string& token, const std::string& offerId) {
    return "fileChannel:{\"token\":\"" + escapeJsonString(token) +
           "\",\"id\":\"" + escapeJsonString(offerId) +
           "\",\"mode\":\"download\"}\n";
}

inline std::string makeFileChannelUploadHeader(const std::string& token,
                                               const std::string& batchId,
                                               const std::string& action,
                                               const std::vector<FileManifestEntry>& files,
                                               ScreenEdge dragEdge = ScreenEdge::None,
                                               double dragPos = 0.5) {
    std::string out = "fileChannel:{\"token\":\"" + escapeJsonString(token) +
                      "\",\"id\":\"" + escapeJsonString(batchId) +
                      "\",\"mode\":\"upload\",\"action\":\"" + escapeJsonString(action) + "\"";
    if (action == "drag" && dragEdge != ScreenEdge::None) {
        char posBuf[32]{};
        std::snprintf(posBuf, sizeof(posBuf), "%.4f", clampUnit(dragPos));
        out += std::string(",\"edge\":\"") + screenEdgeToString(dragEdge) + "\",\"pos\":" + posBuf;
    }
    out += ",\"files\":[";
    for (size_t i = 0; i < files.size(); ++i) {
        if (i > 0) out += ",";
        out += "{\"name\":\"" + escapeJsonString(files[i].name) +
               "\",\"size\":" + std::to_string(files[i].size);
        if (files[i].isDir) {
            out += ",\"isDir\":true";
        }
        out += "}";
    }
    out += "]}\n";
    return out;
}

/// Builds the Windows -> Mac edge return notification with exact normalized cursor position [0, 1]
inline std::string makeEdgeReturnMessage(ScreenEdge edge, double pos) {
    char posBuf[32]{};
    std::snprintf(posBuf, sizeof(posBuf), "%.4f", clampUnit(pos));
    return std::string("edgeReturn:{\"edge\":\"") + screenEdgeToString(edge) +
           "\",\"pos\":" + posBuf + "}\n";
}

inline void encodeBinaryUdpPacket(const BinaryUdpPacket& pkt, uint8_t out[BinaryUdpPacket::kByteSize]) {
    auto writeU32 = [&](size_t off, uint32_t v) {
        out[off + 0] = static_cast<uint8_t>((v >> 24) & 0xFF);
        out[off + 1] = static_cast<uint8_t>((v >> 16) & 0xFF);
        out[off + 2] = static_cast<uint8_t>((v >> 8) & 0xFF);
        out[off + 3] = static_cast<uint8_t>(v & 0xFF);
    };
    auto writeI16 = [&](size_t off, int16_t v) {
        uint16_t u = static_cast<uint16_t>(v);
        out[off + 0] = static_cast<uint8_t>((u >> 8) & 0xFF);
        out[off + 1] = static_cast<uint8_t>(u & 0xFF);
    };
    writeU32(0, BinaryUdpPacket::kMagic);
    writeU32(4, pkt.seq);
    out[8] = static_cast<uint8_t>(pkt.kind);
    out[9] = pkt.flags;
    writeI16(10, pkt.dx);
    writeI16(12, pkt.dy);
    writeI16(14, pkt.scrollX10);
    writeI16(16, pkt.scrollY10);
}

inline std::optional<BinaryUdpPacket> decodeBinaryUdpPacket(const uint8_t* data, size_t len) {
    if (!data || len < BinaryUdpPacket::kByteSize) return std::nullopt;
    auto readU32 = [&](size_t off) -> uint32_t {
        return (static_cast<uint32_t>(data[off + 0]) << 24) |
               (static_cast<uint32_t>(data[off + 1]) << 16) |
               (static_cast<uint32_t>(data[off + 2]) << 8) |
               static_cast<uint32_t>(data[off + 3]);
    };
    auto readI16 = [&](size_t off) -> int16_t {
        uint16_t u = static_cast<uint16_t>((static_cast<uint16_t>(data[off + 0]) << 8) |
                                           static_cast<uint16_t>(data[off + 1]));
        return static_cast<int16_t>(u);
    };

    if (readU32(0) != BinaryUdpPacket::kMagic) return std::nullopt;
    uint8_t rawKind = data[8];
    if (rawKind != static_cast<uint8_t>(BinaryUdpPacket::Kind::MouseMove) &&
        rawKind != static_cast<uint8_t>(BinaryUdpPacket::Kind::Scroll)) {
        return std::nullopt;
    }

    BinaryUdpPacket pkt;
    pkt.seq = readU32(4);
    pkt.kind = static_cast<BinaryUdpPacket::Kind>(rawKind);
    pkt.flags = data[9];
    pkt.dx = readI16(10);
    pkt.dy = readI16(12);
    pkt.scrollX10 = readI16(14);
    pkt.scrollY10 = readI16(16);
    return pkt;
}

inline RemoteInputMessage toRemoteInputMessage(const BinaryUdpPacket& pkt) {
    RemoteInputMessage msg;
    msg.kind = RemoteInputMessage::Kind::InputEvent;
    if (pkt.kind == BinaryUdpPacket::Kind::MouseMove) {
        msg.eventType = MacEventType::MouseMoved;
        msg.deltaX = static_cast<double>(pkt.dx);
        msg.deltaY = static_cast<double>(pkt.dy);
    } else {
        msg.eventType = MacEventType::ScrollWheel;
        msg.deltaX = static_cast<double>(pkt.dx);
        msg.deltaY = static_cast<double>(pkt.dy);
        msg.scrollDeltaX = static_cast<double>(pkt.scrollX10) / 10.0;
        msg.scrollDeltaY = static_cast<double>(pkt.scrollY10) / 10.0;
        msg.scrollContinuous = pkt.isContinuousScroll();
    }
    return msg;
}

/// Builds a newline-framed multi-line-safe clipboard sync message for DynamicHelper
inline std::string makeClipboardMessage(const std::string& text) {
    return "clipboardSync:{\"text\":\"" + escapeJsonString(text) + "\"}\n";
}

namespace detail {

inline bool skipWhitespace(const std::string& s, size_t& pos) {
    while (pos < s.size() && (s[pos] == ' ' || s[pos] == '\t' || s[pos] == '\r' || s[pos] == '\n')) {
        ++pos;
    }
    return pos < s.size();
}

/// Finds the value offset after `"key":` inside a JSON object substring [begin, end).
inline bool locateKey(const std::string& s, size_t begin, size_t end, const std::string& key, size_t& valuePos) {
    const std::string needle = "\"" + key + "\"";
    size_t pos = begin;
    bool inString = false;
    int depth = 0;

    while (pos < end) {
        char c = s[pos];
        if (inString) {
            if (c == '\\' && pos + 1 < end) {
                pos += 2;
                continue;
            }
            if (c == '"') {
                inString = false;
            }
            ++pos;
            continue;
        }

        if (c == '"') {
            if (depth == 1 && pos + needle.size() <= end && s.compare(pos, needle.size(), needle) == 0) {
                size_t colon = pos + needle.size();
                while (colon < end && (s[colon] == ' ' || s[colon] == '\t')) ++colon;
                if (colon < end && s[colon] == ':') {
                    valuePos = colon + 1;
                    skipWhitespace(s, valuePos);
                    return valuePos < end;
                }
            }
            inString = true;
            ++pos;
            continue;
        }

        if (c == '{' || c == '[') ++depth;
        else if (c == '}' || c == ']') --depth;
        ++pos;
    }
    return false;
}

inline bool parseStringAt(const std::string& s, size_t pos, std::string& out) {
    out.clear();
    if (pos >= s.size() || s[pos] != '"') return false;
    ++pos;
    while (pos < s.size()) {
        char c = s[pos++];
        if (c == '\\' && pos < s.size()) {
            char esc = s[pos++];
            switch (esc) {
                case '"': out.push_back('"'); break;
                case '\\': out.push_back('\\'); break;
                case 'n': out.push_back('\n'); break;
                case 'r': out.push_back('\r'); break;
                case 't': out.push_back('\t'); break;
                default: out.push_back(esc); break;
            }
        } else if (c == '"') {
            return true;
        } else {
            out.push_back(c);
        }
    }
    return false;
}

inline bool parseUInt64At(const std::string& s, size_t pos, uint64_t& out) {
    if (pos >= s.size()) return false;
    if (s[pos] == '-') return false;
    if (!std::isdigit(static_cast<unsigned char>(s[pos]))) return false;
    char* endPtr = nullptr;
    unsigned long long val = std::strtoull(s.c_str() + pos, &endPtr, 10);
    if (endPtr == (s.c_str() + pos)) return false;
    // Reject floats / negative overflow
    if (*endPtr == '.' || *endPtr == 'e' || *endPtr == 'E') return false;
    out = static_cast<uint64_t>(val);
    return true;
}

inline bool parseNumberAt(const std::string& s, size_t pos, double& out) {
    if (pos >= s.size()) return false;
    // Allow quoted integer strings (e.g. "eventType":"10")
    if (s[pos] == '"') {
        ++pos;
        if (pos >= s.size()) return false;
    }
    char* endPtr = nullptr;
    out = std::strtod(s.c_str() + pos, &endPtr);
    return endPtr != (s.c_str() + pos);
}

inline bool parseUInt16ArrayAt(const std::string& s, size_t pos, std::vector<uint16_t>& out) {
    out.clear();
    if (pos >= s.size() || s[pos] != '[') return false;
    ++pos;
    while (pos < s.size()) {
        skipWhitespace(s, pos);
        if (pos >= s.size()) return false;
        if (s[pos] == ']') return true;
        double val = 0;
        if (!parseNumberAt(s, pos, val)) return false;
        if (val >= 0 && val <= 65535) {
            out.push_back(static_cast<uint16_t>(val));
        }
        while (pos < s.size() && s[pos] != ',' && s[pos] != ']') ++pos;
        if (pos < s.size() && s[pos] == ',') ++pos;
    }
    return false;
}

inline bool findObjectBounds(const std::string& s, size_t pos, size_t& objBegin, size_t& objEnd) {
    if (pos >= s.size() || s[pos] != '{') return false;
    objBegin = pos;
    int depth = 0;
    bool inString = false;
    while (pos < s.size()) {
        char c = s[pos];
        if (inString) {
            if (c == '\\' && pos + 1 < s.size()) {
                pos += 2;
                continue;
            }
            if (c == '"') inString = false;
            ++pos;
            continue;
        }
        if (c == '"') inString = true;
        else if (c == '{') ++depth;
        else if (c == '}') {
            --depth;
            if (depth == 0) {
                objEnd = pos + 1;
                return true;
            }
        }
        ++pos;
    }
    return false;
}

inline bool parseStringArrayAt(const std::string& s, size_t pos, std::vector<std::string>& out, size_t maxItems = 32) {
    out.clear();
    if (pos >= s.size() || s[pos] != '[') return false;
    ++pos;
    while (pos < s.size()) {
        skipWhitespace(s, pos);
        if (pos >= s.size()) return false;
        if (s[pos] == ']') return true;
        if (s[pos] != '"') return false;
        std::string item;
        if (!parseStringAt(s, pos, item)) return false;
        if (out.size() < maxItems) {
            out.push_back(std::move(item));
        }
        // Advance past the string token
        ++pos;
        while (pos < s.size()) {
            if (s[pos] == '\\' && pos + 1 < s.size()) { pos += 2; continue; }
            if (s[pos] == '"') { ++pos; break; }
            ++pos;
        }
        skipWhitespace(s, pos);
        if (pos < s.size() && s[pos] == ',') {
            ++pos;
            continue;
        }
        if (pos < s.size() && s[pos] == ']') {
            return true;
        }
        return false;
    }
    return false;
}

inline bool parseFileManifestArrayAt(const std::string& s, size_t pos, std::vector<FileManifestEntry>& out) {
    out.clear();
    if (pos >= s.size() || s[pos] != '[') return false;
    ++pos;
    while (pos < s.size()) {
        skipWhitespace(s, pos);
        if (pos >= s.size()) return false;
        if (s[pos] == ']') return true;
        if (out.size() >= kMaxFileTransferCount) return false;

        size_t objBegin = 0, objEnd = 0;
        if (!findObjectBounds(s, pos, objBegin, objEnd)) return false;

        FileManifestEntry entry;
        size_t valPos = 0;
        if (!locateKey(s, objBegin, objEnd, "name", valPos) ||
            !parseStringAt(s, valPos, entry.name)) {
            return false;
        }
        if (!locateKey(s, objBegin, objEnd, "size", valPos) ||
            !parseUInt64At(s, valPos, entry.size)) {
            return false;
        }
        if (locateKey(s, objBegin, objEnd, "isDir", valPos)) {
            entry.isDir = (s.compare(valPos, 4, "true") == 0);
        }
        out.push_back(std::move(entry));

        pos = objEnd;
        skipWhitespace(s, pos);
        if (pos < s.size() && s[pos] == ',') {
            ++pos;
            continue;
        }
        if (pos < s.size() && s[pos] == ']') {
            return true;
        }
        return false;
    }
    return false;
}

} // namespace detail

inline FileChannelResponse parseFileChannelResponse(const std::string& rawLine) {
    FileChannelResponse resp;
    std::string line = rawLine;
    while (!line.empty() && (line.back() == '\r' || line.back() == '\n')) {
        line.pop_back();
    }
    if (line.empty()) return resp;

    size_t objStart = 0;
    if (line.compare(0, 10, "fileReady:") == 0) {
        resp.kind = FileChannelResponseKind::FileReady;
        objStart = 10;
    } else if (line.compare(0, 9, "fileDone:") == 0) {
        resp.kind = FileChannelResponseKind::FileDone;
        objStart = 9;
    } else if (line.compare(0, 10, "fileError:") == 0) {
        resp.kind = FileChannelResponseKind::FileError;
        objStart = 10;
    } else {
        return resp;
    }

    detail::skipWhitespace(line, objStart);
    if (objStart < line.size() && line[objStart] == '{') {
        size_t valPos = 0;
        if (detail::locateKey(line, objStart, line.size(), "id", valPos)) {
            detail::parseStringAt(line, valPos, resp.id);
        }
        if (detail::locateKey(line, objStart, line.size(), "error", valPos)) {
            detail::parseStringAt(line, valPos, resp.errorMessage);
        } else if (detail::locateKey(line, objStart, line.size(), "message", valPos)) {
            detail::parseStringAt(line, valPos, resp.errorMessage);
        }
    }
    return resp;
}

/// Parses a single newline-delimited protocol line received from DynamicHelper.
inline std::optional<RemoteInputMessage> parseLine(const std::string& rawLine) {
    // Strip trailing \r if present
    std::string line = rawLine;
    while (!line.empty() && (line.back() == '\r' || line.back() == '\n')) {
        line.pop_back();
    }
    if (line.empty()) {
        return std::nullopt;
    }

    static constexpr const char* kReleasePrefix = "release:";
    static constexpr size_t kReleasePrefixLen = 8;
    if (line.size() >= kReleasePrefixLen && line.compare(0, kReleasePrefixLen, kReleasePrefix) == 0) {
        RemoteInputMessage msg;
        msg.kind = RemoteInputMessage::Kind::ReleaseAll;
        return msg;
    }

    static constexpr const char* kClipboardPrefix = "clipboard:";
    static constexpr size_t kClipboardPrefixLen = 10;
    if (line.size() >= kClipboardPrefixLen && line.compare(0, kClipboardPrefixLen, kClipboardPrefix) == 0) {
        RemoteInputMessage msg;
        msg.kind = RemoteInputMessage::Kind::ClipboardSync;
        msg.clipboardText = line.substr(kClipboardPrefixLen);
        return msg;
    }

    static constexpr const char* kEnterPrefix = "enter:";
    static constexpr size_t kEnterPrefixLen = 6;
    if (line.size() >= kEnterPrefixLen && line.compare(0, kEnterPrefixLen, kEnterPrefix) == 0) {
        size_t objStart = kEnterPrefixLen;
        detail::skipWhitespace(line, objStart);
        if (objStart >= line.size() || line[objStart] != '{') return std::nullopt;

        RemoteInputMessage msg;
        msg.kind = RemoteInputMessage::Kind::EdgeEnter;
        size_t valPos = 0;
        std::string strVal;
        double num = 0.0;
        if (detail::locateKey(line, objStart, line.size(), "edge", valPos) &&
            detail::parseStringAt(line, valPos, strVal)) {
            msg.edge = parseScreenEdge(strVal);
        }
        if (msg.edge == ScreenEdge::None) return std::nullopt;
        msg.returnEdge = msg.edge;
        if (detail::locateKey(line, objStart, line.size(), "returnEdge", valPos) &&
            detail::parseStringAt(line, valPos, strVal)) {
            ScreenEdge re = parseScreenEdge(strVal);
            if (re != ScreenEdge::None) msg.returnEdge = re;
        }
        if (detail::locateKey(line, objStart, line.size(), "pos", valPos) &&
            detail::parseNumberAt(line, valPos, num)) {
            msg.edgePosition = clampUnit(num);
        }
        if (detail::locateKey(line, objStart, line.size(), "minPos", valPos) &&
            detail::parseNumberAt(line, valPos, num)) {
            msg.edgeMinPos = clampUnit(num);
        }
        if (detail::locateKey(line, objStart, line.size(), "maxPos", valPos) &&
            detail::parseNumberAt(line, valPos, num)) {
            msg.edgeMaxPos = clampUnit(num);
        }
        if (msg.edgeMinPos > msg.edgeMaxPos) {
            std::swap(msg.edgeMinPos, msg.edgeMaxPos);
        }
        msg.boundaryEnabled = true;
        return msg;
    }

    static constexpr const char* kBoundaryPrefix = "boundary:";
    static constexpr size_t kBoundaryPrefixLen = 9;
    if (line.size() >= kBoundaryPrefixLen && line.compare(0, kBoundaryPrefixLen, kBoundaryPrefix) == 0) {
        size_t objStart = kBoundaryPrefixLen;
        detail::skipWhitespace(line, objStart);
        if (objStart >= line.size() || line[objStart] != '{') return std::nullopt;

        RemoteInputMessage msg;
        msg.kind = RemoteInputMessage::Kind::BoundaryConfig;
        size_t valPos = 0;
        std::string strVal;
        double num = 0.0;
        if (detail::locateKey(line, objStart, line.size(), "enabled", valPos)) {
            msg.boundaryEnabled = (line.compare(valPos, 4, "true") == 0);
        }
        if (detail::locateKey(line, objStart, line.size(), "returnEdge", valPos) &&
            detail::parseStringAt(line, valPos, strVal)) {
            msg.returnEdge = parseScreenEdge(strVal);
        } else if (detail::locateKey(line, objStart, line.size(), "edge", valPos) &&
                   detail::parseStringAt(line, valPos, strVal)) {
            msg.returnEdge = parseScreenEdge(strVal);
        }
        if (detail::locateKey(line, objStart, line.size(), "minPos", valPos) &&
            detail::parseNumberAt(line, valPos, num)) {
            msg.edgeMinPos = clampUnit(num);
        }
        if (detail::locateKey(line, objStart, line.size(), "maxPos", valPos) &&
            detail::parseNumberAt(line, valPos, num)) {
            msg.edgeMaxPos = clampUnit(num);
        }
        if (msg.edgeMinPos > msg.edgeMaxPos) {
            std::swap(msg.edgeMinPos, msg.edgeMaxPos);
        }
        return msg;
    }

    static constexpr const char* kClipboardSyncPrefix = "clipboardSync:";
    static constexpr size_t kClipboardSyncPrefixLen = 14;
    if (line.size() >= kClipboardSyncPrefixLen && line.compare(0, kClipboardSyncPrefixLen, kClipboardSyncPrefix) == 0) {
        size_t objStart = kClipboardSyncPrefixLen;
        detail::skipWhitespace(line, objStart);
        if (objStart >= line.size() || line[objStart] != '{') return std::nullopt;
        size_t valPos = 0;
        std::string textVal;
        if (detail::locateKey(line, objStart, line.size(), "text", valPos) &&
            detail::parseStringAt(line, valPos, textVal)) {
            RemoteInputMessage msg;
            msg.kind = RemoteInputMessage::Kind::ClipboardSync;
            msg.clipboardText = std::move(textVal);
            return msg;
        }
        return std::nullopt;
    }

    static constexpr const char* kClipboardHistoryPrefix = "clipboardHistory:";
    static constexpr size_t kClipboardHistoryPrefixLen = 17;
    if (line.size() >= kClipboardHistoryPrefixLen && line.compare(0, kClipboardHistoryPrefixLen, kClipboardHistoryPrefix) == 0) {
        size_t objStart = kClipboardHistoryPrefixLen;
        detail::skipWhitespace(line, objStart);
        if (objStart >= line.size() || line[objStart] != '{') return std::nullopt;
        size_t valPos = 0;
        RemoteInputMessage msg;
        msg.kind = RemoteInputMessage::Kind::ClipboardHistory;
        if (detail::locateKey(line, objStart, line.size(), "items", valPos) &&
            detail::parseStringArrayAt(line, valPos, msg.clipboardHistoryItems, 25)) {
            return msg;
        }
        return std::nullopt;
    }

    static constexpr const char* kShelfRemovePrefix = "shelfRemove:";
    static constexpr size_t kShelfRemovePrefixLen = 12;
    if (line.size() >= kShelfRemovePrefixLen && line.compare(0, kShelfRemovePrefixLen, kShelfRemovePrefix) == 0) {
        size_t objStart = kShelfRemovePrefixLen;
        detail::skipWhitespace(line, objStart);
        if (objStart >= line.size() || line[objStart] != '{') return std::nullopt;
        size_t valPos = 0;
        std::string nameVal;
        if (detail::locateKey(line, objStart, line.size(), "name", valPos) &&
            detail::parseStringAt(line, valPos, nameVal) && !nameVal.empty()) {
            RemoteInputMessage msg;
            msg.kind = RemoteInputMessage::Kind::ShelfRemove;
            msg.shelfFileName = std::move(nameVal);
            return msg;
        }
        return std::nullopt;
    }

    static constexpr const char* kShelfClearPrefix = "shelfClear:";
    static constexpr size_t kShelfClearPrefixLen = 11;
    if (line.size() >= kShelfClearPrefixLen && line.compare(0, kShelfClearPrefixLen, kShelfClearPrefix) == 0) {
        RemoteInputMessage msg;
        msg.kind = RemoteInputMessage::Kind::ShelfClear;
        return msg;
    }

    static constexpr const char* kFileSessionPrefix = "fileSession:";
    static constexpr size_t kFileSessionPrefixLen = 12;
    if (line.size() >= kFileSessionPrefixLen && line.compare(0, kFileSessionPrefixLen, kFileSessionPrefix) == 0) {
        size_t objStart = kFileSessionPrefixLen;
        detail::skipWhitespace(line, objStart);
        if (objStart >= line.size() || line[objStart] != '{') return std::nullopt;

        RemoteInputMessage msg;
        msg.kind = RemoteInputMessage::Kind::FileSession;
        size_t valPos = 0;
        double num = 0.0;
        if (detail::locateKey(line, objStart, line.size(), "version", valPos) &&
            detail::parseNumberAt(line, valPos, num)) {
            msg.fileSessionVersion = static_cast<int>(num);
        }
        if (detail::locateKey(line, objStart, line.size(), "token", valPos)) {
            detail::parseStringAt(line, valPos, msg.fileSessionToken);
        }
        if ((msg.fileSessionVersion != 1 && msg.fileSessionVersion != 2) ||
            !isValidUuidString(msg.fileSessionToken)) {
            return std::nullopt;
        }
        return msg;
    }

    static constexpr const char* kFileOfferPrefix = "fileOffer:";
    static constexpr size_t kFileOfferPrefixLen = 10;
    if (line.size() >= kFileOfferPrefixLen && line.compare(0, kFileOfferPrefixLen, kFileOfferPrefix) == 0) {
        size_t objStart = kFileOfferPrefixLen;
        detail::skipWhitespace(line, objStart);
        if (objStart >= line.size() || line[objStart] != '{') return std::nullopt;

        RemoteInputMessage msg;
        msg.kind = RemoteInputMessage::Kind::FileOffer;
        size_t valPos = 0;
        if (detail::locateKey(line, objStart, line.size(), "id", valPos)) {
            detail::parseStringAt(line, valPos, msg.fileOfferId);
        }
        if (!isValidUuidString(msg.fileOfferId)) return std::nullopt;
        std::string targetVal;
        if (detail::locateKey(line, objStart, line.size(), "target", valPos) &&
            detail::parseStringAt(line, valPos, targetVal) &&
            (targetVal == "shelf" || targetVal == "clipboard")) {
            msg.fileOfferTarget = std::move(targetVal);
        }
        if (!detail::locateKey(line, objStart, line.size(), "files", valPos) ||
            !detail::parseFileManifestArrayAt(line, valPos, msg.fileOfferFiles)) {
            return std::nullopt;
        }
        if (!validateFileManifest(msg.fileOfferFiles)) return std::nullopt;
        return msg;
    }

    // Must be JSON object
    size_t start = 0;
    detail::skipWhitespace(line, start);
    if (start >= line.size() || line[start] != '{') {
        return std::nullopt;
    }

    size_t valPos = 0;
    double eventTypeNum = 0;
    if (!detail::locateKey(line, start, line.size(), "eventType", valPos) ||
        !detail::parseNumberAt(line, valPos, eventTypeNum)) {
        return std::nullopt;
    }

    RemoteInputMessage msg;
    msg.kind = RemoteInputMessage::Kind::InputEvent;
    msg.eventType = static_cast<MacEventType>(static_cast<int>(eventTypeNum));

    double num = 0;
    if (detail::locateKey(line, start, line.size(), "keyCode", valPos) &&
        detail::parseNumberAt(line, valPos, num) && num >= 0 && num <= 65535) {
        msg.macKeyCode = static_cast<uint16_t>(num);
    }
    if (detail::locateKey(line, start, line.size(), "hidpage", valPos) &&
        detail::parseNumberAt(line, valPos, num) && num >= 0 && num <= 65535) {
        msg.hidPage = static_cast<uint16_t>(num);
    }
    if (detail::locateKey(line, start, line.size(), "hidusage", valPos) &&
        detail::parseNumberAt(line, valPos, num) && num >= 0 && num <= 65535) {
        msg.hidUsage = static_cast<uint16_t>(num);
    }
    if (detail::locateKey(line, start, line.size(), "ModifiersUsage", valPos)) {
        detail::parseUInt16ArrayAt(line, valPos, msg.modifiersUsage);
    }
    if (detail::locateKey(line, start, line.size(), "modifierPressed", valPos)) {
        if (line.compare(valPos, 4, "true") == 0) {
            msg.modifierPressed = true;
        } else if (line.compare(valPos, 5, "false") == 0) {
            msg.modifierPressed = false;
        }
    }
    if (detail::locateKey(line, start, line.size(), "buttonNumber", valPos) &&
        detail::parseNumberAt(line, valPos, num)) {
        msg.buttonNumber = static_cast<int>(num);
    }
    if (detail::locateKey(line, start, line.size(), "scrollDeltaX", valPos) &&
        detail::parseNumberAt(line, valPos, num)) {
        msg.scrollDeltaX = num;
    }
    if (detail::locateKey(line, start, line.size(), "scrollDeltaY", valPos) &&
        detail::parseNumberAt(line, valPos, num)) {
        msg.scrollDeltaY = num;
    }
    if (detail::locateKey(line, start, line.size(), "scrollContinuous", valPos)) {
        msg.scrollContinuous = (line.compare(valPos, 4, "true") == 0);
    }
    if (detail::locateKey(line, start, line.size(), "position", valPos)) {
        size_t pBegin = 0, pEnd = 0;
        if (detail::findObjectBounds(line, valPos, pBegin, pEnd)) {
            size_t coordPos = 0;
            if (detail::locateKey(line, pBegin, pEnd, "x", coordPos) &&
                detail::parseNumberAt(line, coordPos, num)) {
                msg.deltaX = num;
            }
            if (detail::locateKey(line, pBegin, pEnd, "y", coordPos) &&
                detail::parseNumberAt(line, coordPos, num)) {
                msg.deltaY = num;
            }
        }
    }

    return msg;
}

/// Bounded TCP stream line framer so partial or coalesced TCP segments are handled cleanly.
class LineFramer {
public:
    static constexpr size_t kMaxLineBytes = 512 * 1024;

    void feed(const char* data, size_t len, std::vector<std::string>& outLines) {
        if (!data || len == 0) return;
        for (size_t i = 0; i < len; ++i) {
            char c = data[i];
            if (c == '\n') {
                if (!discarding_) {
                    outLines.push_back(std::move(buffer_));
                }
                buffer_.clear();
                discarding_ = false;
            } else if (!discarding_) {
                if (buffer_.size() < kMaxLineBytes) {
                    buffer_.push_back(c);
                } else {
                    buffer_.clear();
                    discarding_ = true;
                }
            }
        }
    }

    void reset() {
        buffer_.clear();
        discarding_ = false;
    }

private:
    std::string buffer_;
    bool discarding_ = false;
};

} // namespace protocol
} // namespace dh
