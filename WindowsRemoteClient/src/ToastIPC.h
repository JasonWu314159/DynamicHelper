#pragma once

#if defined(_WIN32)

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <windows.h>

#include <atomic>
#include <chrono>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <optional>
#include <sstream>
#include <string>
#include <vector>

#include "Config.h"
#include "DesktopHelper.h"
#include "Protocol.h"

namespace dh {

enum class ToastTone : uint8_t {
    Info = 0,       // Blue (controlling / transferring)
    Success,        // Green (received / sent / connected)
    Clipboard,      // Purple (clipboard synced)
    Warning         // Orange (error / disconnected)
};

struct ToastPayload {
    uint64_t seq = 0;
    ToastTone tone = ToastTone::Info;
    std::string title;
    std::string subtitle;
    int durationMs = 3500;
};

struct DragUploadRequest {
    ScreenEdge edge = ScreenEdge::None;
    double pos = 0.5;
    std::vector<std::wstring> paths;
};

class ToastIPC {
public:
    static constexpr const wchar_t* kToastEventName = L"Global\\DynamicHelperRemoteToastEvent";
    static constexpr const wchar_t* kDragUploadEventName = L"Global\\DynamicHelperRemoteDragUploadEvent";

    static HANDLE createCrossSessionEvent(const wchar_t* name) {
        SECURITY_DESCRIPTOR sd{};
        InitializeSecurityDescriptor(&sd, SECURITY_DESCRIPTOR_REVISION);
        // Permissive DACL so user-session TrayUI and SYSTEM agent can signal each other across sessions
        SetSecurityDescriptorDacl(&sd, TRUE, nullptr, FALSE);
        SECURITY_ATTRIBUTES sa{};
        sa.nLength = sizeof(sa);
        sa.lpSecurityDescriptor = &sd;
        sa.bInheritHandle = FALSE;
        return CreateEventW(&sa, FALSE, FALSE, name);
    }

    /// Used by non-elevated user-session TrayUI: opens the Global\ event created by the SYSTEM agent
    /// (standard users lack SeCreateGlobalPrivilege, so CreateEventW("Global\\...") fails with ACCESS_DENIED).
    static HANDLE openCrossSessionEvent(const wchar_t* name) {
        HANDLE h = OpenEventW(SYNCHRONIZE | EVENT_MODIFY_STATE, FALSE, name);
        if (h) return h;
        return createCrossSessionEvent(name);
    }

    static const char* toneToString(ToastTone tone) {
        switch (tone) {
            case ToastTone::Success:   return "success";
            case ToastTone::Clipboard: return "clipboard";
            case ToastTone::Warning:   return "warning";
            default:                   return "info";
        }
    }

    static ToastTone parseTone(const std::string& raw) {
        if (raw == "success") return ToastTone::Success;
        if (raw == "clipboard") return ToastTone::Clipboard;
        if (raw == "warning") return ToastTone::Warning;
        return ToastTone::Info;
    }

    static void publishToast(const std::string& stateDir,
                             ToastTone tone,
                             const std::string& title,
                             const std::string& subtitle = "",
                             int durationMs = 3500) {
        static std::atomic<uint64_t> sBump{0};
        const uint64_t epochMs = static_cast<uint64_t>(
            std::chrono::duration_cast<std::chrono::milliseconds>(
                std::chrono::system_clock::now().time_since_epoch()).count());
        const uint64_t seq = epochMs * 1000ULL + (sBump.fetch_add(1, std::memory_order_relaxed) % 1000ULL);

        std::error_code ec;
        if (!stateDir.empty()) {
            std::filesystem::create_directories(stateDir, ec);
        }
        const std::filesystem::path target = stateDir.empty()
            ? std::filesystem::path("toast.json")
            : (std::filesystem::path(stateDir) / "toast.json");
        const std::filesystem::path tmp = target.string() + ".tmp";

        {
            std::ofstream f(tmp, std::ios::out | std::ios::trunc);
            if (!f.is_open()) return;
            f << "{\n"
              << "  \"seq\": " << seq << ",\n"
              << "  \"tone\": \"" << toneToString(tone) << "\",\n"
              << "  \"title\": \"" << protocol::escapeJsonString(title) << "\",\n"
              << "  \"subtitle\": \"" << protocol::escapeJsonString(subtitle) << "\",\n"
              << "  \"durationMs\": " << durationMs << "\n"
              << "}\n";
        }
        MoveFileExW(tmp.wstring().c_str(), target.wstring().c_str(), MOVEFILE_REPLACE_EXISTING);

        if (HANDLE hEvt = OpenEventW(EVENT_MODIFY_STATE, FALSE, kToastEventName)) {
            SetEvent(hEvt);
            CloseHandle(hEvt);
        }
    }

    static std::optional<ToastPayload> readLatestToast(const std::string& stateDir) {
        const std::filesystem::path target = stateDir.empty()
            ? std::filesystem::path("toast.json")
            : (std::filesystem::path(stateDir) / "toast.json");
        std::ifstream f(target);
        if (!f.is_open()) return std::nullopt;
        std::ostringstream ss;
        ss << f.rdbuf();
        const std::string json = ss.str();

        ToastPayload p;
        std::string val;
        if (detail::findJsonKeyValue(json, "seq", val)) {
            try { p.seq = std::stoull(val); } catch (...) {}
        }
        if (p.seq == 0) return std::nullopt;
        if (detail::findJsonKeyValue(json, "tone", val)) {
            p.tone = parseTone(val);
        }
        if (detail::findJsonKeyValue(json, "title", val)) {
            p.title = val;
        }
        if (detail::findJsonKeyValue(json, "subtitle", val)) {
            p.subtitle = val;
        }
        if (detail::findJsonKeyValue(json, "durationMs", val)) {
            try {
                int d = std::stoi(val);
                if (d >= 1000 && d <= 10000) p.durationMs = d;
            } catch (...) {}
        }
        if (p.title.empty()) return std::nullopt;
        return p;
    }

    static bool publishDragUploadRequest(const std::string& stateDir,
                                         ScreenEdge edge,
                                         double pos,
                                         const std::vector<std::wstring>& paths) {
        if (paths.empty()) return false;
        std::error_code ec;
        if (!stateDir.empty()) {
            std::filesystem::create_directories(stateDir, ec);
        }
        const std::filesystem::path target = stateDir.empty()
            ? std::filesystem::path("drag_upload.json")
            : (std::filesystem::path(stateDir) / "drag_upload.json");
        const std::filesystem::path tmp = target.string() + ".tmp";

        {
            std::ofstream f(tmp, std::ios::out | std::ios::trunc);
            if (!f.is_open()) return false;
            char posBuf[32]{};
            std::snprintf(posBuf, sizeof(posBuf), "%.4f", protocol::clampUnit(pos));
            f << "{\n"
              << "  \"edge\": \"" << protocol::screenEdgeToString(edge) << "\",\n"
              << "  \"pos\": " << posBuf << ",\n"
              << "  \"paths\": [\n";
            for (size_t i = 0; i < paths.size(); ++i) {
                f << "    \"" << protocol::escapeJsonString(wideToUtf8(paths[i])) << "\""
                  << (i + 1 < paths.size() ? "," : "") << "\n";
            }
            f << "  ]\n}\n";
            if (!f.good()) return false;
        }
        if (!MoveFileExW(tmp.wstring().c_str(), target.wstring().c_str(), MOVEFILE_REPLACE_EXISTING)) {
            return false;
        }

        if (HANDLE hEvt = OpenEventW(EVENT_MODIFY_STATE, FALSE, kDragUploadEventName)) {
            SetEvent(hEvt);
            CloseHandle(hEvt);
        }
        return true;
    }

    static std::optional<DragUploadRequest> consumeDragUploadRequest(const std::string& stateDir) {
        const std::filesystem::path target = stateDir.empty()
            ? std::filesystem::path("drag_upload.json")
            : (std::filesystem::path(stateDir) / "drag_upload.json");
        std::ifstream f(target);
        if (!f.is_open()) return std::nullopt;
        std::ostringstream ss;
        ss << f.rdbuf();
        f.close();

        std::error_code ec;
        std::filesystem::remove(target, ec);

        const std::string json = ss.str();
        DragUploadRequest req;
        size_t valPos = 0;
        std::string strVal;
        double num = 0.5;
        if (protocol::detail::locateKey(json, 0, json.size(), "edge", valPos) &&
            protocol::detail::parseStringAt(json, valPos, strVal)) {
            req.edge = protocol::parseScreenEdge(strVal);
        }
        if (protocol::detail::locateKey(json, 0, json.size(), "pos", valPos) &&
            protocol::detail::parseNumberAt(json, valPos, num)) {
            req.pos = protocol::clampUnit(num);
        }
        if (protocol::detail::locateKey(json, 0, json.size(), "paths", valPos) &&
            valPos < json.size() && json[valPos] == '[') {
            size_t p = valPos + 1;
            while (p < json.size()) {
                protocol::detail::skipWhitespace(json, p);
                if (p >= json.size() || json[p] == ']') break;
                std::string pathUtf8;
                if (!protocol::detail::parseStringAt(json, p, pathUtf8)) break;
                if (!pathUtf8.empty()) {
                    req.paths.push_back(utf8ToWide(pathUtf8));
                }
                // Advance past parsed string
                if (p < json.size() && json[p] == '"') {
                    ++p;
                    while (p < json.size()) {
                        if (json[p] == '\\' && p + 1 < json.size()) { p += 2; continue; }
                        if (json[p] == '"') { ++p; break; }
                        ++p;
                    }
                }
                protocol::detail::skipWhitespace(json, p);
                if (p < json.size() && json[p] == ',') ++p;
            }
        }
        if (req.paths.empty()) return std::nullopt;
        return req;
    }
};

} // namespace dh

#endif // _WIN32
