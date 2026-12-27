#pragma once

#if defined(_WIN32)

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <windows.h>

#include <algorithm>
#include <cstdint>
#include <filesystem>
#include <fstream>
#include <mutex>
#include <optional>
#include <sstream>
#include <string>
#include <vector>

#include "DesktopHelper.h"
#include "Protocol.h"
#include "ToastIPC.h"

namespace dh {

struct ShelfFileItem {
    std::string name;
    std::wstring localPath;
    uint64_t size = 0;
    std::string source; // "Mac" or "Windows"
    bool isDir = false;
};

struct ShelfCommand {
    enum class Kind { None, UploadFiles, RemoveFile, ClearShelf, ClearClipboard };
    Kind kind = Kind::None;
    std::string fileName;
    std::vector<std::wstring> paths;
};

/// Cross-session persisted Dynamic Shelf (synced files + CopyBook text history)
/// shared between the background SYSTEM agent and the user-session TrayUI / ShelfWindow.
class ShelfStore {
public:
    static constexpr const wchar_t* kShelfChangedEventName = L"Global\\DynamicHelperRemoteShelfChanged";
    static constexpr const wchar_t* kShelfCmdEventName = L"Global\\DynamicHelperRemoteShelfCmd";
    static constexpr size_t kMaxClipboardHistory = 20;

    static std::filesystem::path shelfJsonPath(const std::string& stateDir) {
        return stateDir.empty() ? std::filesystem::path("shelf.json")
                                : (std::filesystem::path(stateDir) / "shelf.json");
    }

    static std::filesystem::path shelfCmdPath(const std::string& stateDir) {
        return stateDir.empty() ? std::filesystem::path("shelf_cmd.json")
                                : (std::filesystem::path(stateDir) / "shelf_cmd.json");
    }

    static void signalShelfChanged() {
        if (HANDLE h = OpenEventW(EVENT_MODIFY_STATE, FALSE, kShelfChangedEventName)) {
            SetEvent(h);
            CloseHandle(h);
        }
    }

    static void signalShelfCmd() {
        if (HANDLE h = OpenEventW(EVENT_MODIFY_STATE, FALSE, kShelfCmdEventName)) {
            SetEvent(h);
            CloseHandle(h);
        }
    }

    static bool loadSnapshot(const std::string& stateDir,
                             std::vector<ShelfFileItem>& outFiles,
                             std::vector<std::string>& outClips) {
        outFiles.clear();
        outClips.clear();

        std::ifstream f(shelfJsonPath(stateDir));
        if (!f.is_open()) return false;
        std::ostringstream ss;
        ss << f.rdbuf();
        const std::string json = ss.str();

        size_t valPos = 0;
        if (protocol::detail::locateKey(json, 0, json.size(), "files", valPos) &&
            valPos < json.size() && json[valPos] == '[') {
            size_t p = valPos + 1;
            while (p < json.size()) {
                protocol::detail::skipWhitespace(json, p);
                if (p >= json.size() || json[p] == ']') break;
                size_t objBegin = 0, objEnd = 0;
                if (!protocol::detail::findObjectBounds(json, p, objBegin, objEnd)) break;

                ShelfFileItem item;
                size_t kPos = 0;
                std::string pathUtf8;
                if (protocol::detail::locateKey(json, objBegin, objEnd, "name", kPos)) {
                    protocol::detail::parseStringAt(json, kPos, item.name);
                }
                if (protocol::detail::locateKey(json, objBegin, objEnd, "path", kPos)) {
                    protocol::detail::parseStringAt(json, kPos, pathUtf8);
                    item.localPath = utf8ToWide(pathUtf8);
                }
                if (protocol::detail::locateKey(json, objBegin, objEnd, "size", kPos)) {
                    protocol::detail::parseUInt64At(json, kPos, item.size);
                }
                if (protocol::detail::locateKey(json, objBegin, objEnd, "source", kPos)) {
                    protocol::detail::parseStringAt(json, kPos, item.source);
                }
                if (protocol::detail::locateKey(json, objBegin, objEnd, "isDir", kPos)) {
                    item.isDir = (json.compare(kPos, 4, "true") == 0);
                }
                if (!item.name.empty() && !item.localPath.empty() &&
                    std::filesystem::exists(item.localPath)) {
                    outFiles.push_back(std::move(item));
                }

                p = objEnd;
                protocol::detail::skipWhitespace(json, p);
                if (p < json.size() && json[p] == ',') ++p;
            }
        }

        if (protocol::detail::locateKey(json, 0, json.size(), "clips", valPos)) {
            protocol::detail::parseStringArrayAt(json, valPos, outClips, kMaxClipboardHistory);
        }
        return true;
    }

    static bool saveSnapshot(const std::string& stateDir,
                             const std::vector<ShelfFileItem>& files,
                             const std::vector<std::string>& clips) {
        std::error_code ec;
        if (!stateDir.empty()) {
            std::filesystem::create_directories(stateDir, ec);
        }
        const auto target = shelfJsonPath(stateDir);
        const auto tmp = std::filesystem::path(target.string() + ".tmp");

        {
            std::ofstream f(tmp, std::ios::out | std::ios::trunc);
            if (!f.is_open()) return false;
            f << "{\n  \"files\": [\n";
            for (size_t i = 0; i < files.size(); ++i) {
                const auto& it = files[i];
                f << "    {\"name\":\"" << protocol::escapeJsonString(it.name)
                  << "\",\"path\":\"" << protocol::escapeJsonString(wideToUtf8(it.localPath))
                  << "\",\"size\":" << it.size
                  << ",\"source\":\"" << protocol::escapeJsonString(it.source)
                  << "\",\"isDir\":" << (it.isDir ? "true" : "false") << "}"
                  << (i + 1 < files.size() ? "," : "") << "\n";
            }
            f << "  ],\n  \"clips\": [\n";
            const size_t clipCount = std::min(clips.size(), kMaxClipboardHistory);
            for (size_t i = 0; i < clipCount; ++i) {
                f << "    \"" << protocol::escapeJsonString(clips[i]) << "\""
                  << (i + 1 < clipCount ? "," : "") << "\n";
            }
            f << "  ]\n}\n";
            if (!f.good()) return false;
        }
        if (!MoveFileExW(tmp.wstring().c_str(), target.wstring().c_str(), MOVEFILE_REPLACE_EXISTING)) {
            return false;
        }
        signalShelfChanged();
        return true;
    }

    static bool publishCommand(const std::string& stateDir, const ShelfCommand& cmd) {
        std::error_code ec;
        if (!stateDir.empty()) {
            std::filesystem::create_directories(stateDir, ec);
        }
        const auto target = shelfCmdPath(stateDir);
        const auto tmp = std::filesystem::path(target.string() + ".tmp");

        const char* kindStr = "none";
        switch (cmd.kind) {
            case ShelfCommand::Kind::UploadFiles:    kindStr = "upload"; break;
            case ShelfCommand::Kind::RemoveFile:     kindStr = "remove"; break;
            case ShelfCommand::Kind::ClearShelf:     kindStr = "clearShelf"; break;
            case ShelfCommand::Kind::ClearClipboard: kindStr = "clearClipboard"; break;
            default: return false;
        }

        {
            std::ofstream f(tmp, std::ios::out | std::ios::trunc);
            if (!f.is_open()) return false;
            f << "{\n"
              << "  \"kind\": \"" << kindStr << "\",\n"
              << "  \"name\": \"" << protocol::escapeJsonString(cmd.fileName) << "\",\n"
              << "  \"paths\": [";
            for (size_t i = 0; i < cmd.paths.size(); ++i) {
                if (i > 0) f << ",";
                f << "\"" << protocol::escapeJsonString(wideToUtf8(cmd.paths[i])) << "\"";
            }
            f << "]\n}\n";
            if (!f.good()) return false;
        }
        if (!MoveFileExW(tmp.wstring().c_str(), target.wstring().c_str(), MOVEFILE_REPLACE_EXISTING)) {
            return false;
        }
        signalShelfCmd();
        return true;
    }

    static std::optional<ShelfCommand> consumeCommand(const std::string& stateDir) {
        const auto target = shelfCmdPath(stateDir);
        std::ifstream f(target);
        if (!f.is_open()) return std::nullopt;
        std::ostringstream ss;
        ss << f.rdbuf();
        f.close();

        std::error_code ec;
        std::filesystem::remove(target, ec);

        const std::string json = ss.str();
        ShelfCommand cmd;
        size_t valPos = 0;
        std::string kindStr;
        if (protocol::detail::locateKey(json, 0, json.size(), "kind", valPos)) {
            protocol::detail::parseStringAt(json, valPos, kindStr);
        }
        if (kindStr == "upload") cmd.kind = ShelfCommand::Kind::UploadFiles;
        else if (kindStr == "remove") cmd.kind = ShelfCommand::Kind::RemoveFile;
        else if (kindStr == "clearShelf") cmd.kind = ShelfCommand::Kind::ClearShelf;
        else if (kindStr == "clearClipboard") cmd.kind = ShelfCommand::Kind::ClearClipboard;
        else return std::nullopt;

        if (protocol::detail::locateKey(json, 0, json.size(), "name", valPos)) {
            protocol::detail::parseStringAt(json, valPos, cmd.fileName);
        }
        std::vector<std::string> rawPaths;
        if (protocol::detail::locateKey(json, 0, json.size(), "paths", valPos) &&
            protocol::detail::parseStringArrayAt(json, valPos, rawPaths, protocol::kMaxFileTransferCount)) {
            for (const auto& p : rawPaths) {
                if (!p.empty()) cmd.paths.push_back(utf8ToWide(p));
            }
        }
        return cmd;
    }

    static std::string formatByteSize(uint64_t bytes) {
        char buf[32]{};
        if (bytes < 1024ULL) {
            std::snprintf(buf, sizeof(buf), "%llu B", static_cast<unsigned long long>(bytes));
        } else if (bytes < 1024ULL * 1024ULL) {
            std::snprintf(buf, sizeof(buf), "%.1f KB", static_cast<double>(bytes) / 1024.0);
        } else if (bytes < 1024ULL * 1024ULL * 1024ULL) {
            std::snprintf(buf, sizeof(buf), "%.1f MB", static_cast<double>(bytes) / (1024.0 * 1024.0));
        } else {
            std::snprintf(buf, sizeof(buf), "%.2f GB", static_cast<double>(bytes) / (1024.0 * 1024.0 * 1024.0));
        }
        return buf;
    }
};

} // namespace dh

#endif // _WIN32
