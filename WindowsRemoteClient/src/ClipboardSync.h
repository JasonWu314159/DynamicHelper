#pragma once

#if defined(_WIN32)

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <windows.h>
#include <shellapi.h>
#include <shlobj.h>

#include <cstring>
#include <cwchar>
#include <filesystem>
#include <optional>
#include <set>
#include <string>
#include <vector>

#include "DesktopHelper.h"
#include "Protocol.h"

namespace dh {

struct ValidatedLocalFile {
    std::wstring fullPath;
    std::string basenameUtf8;
    uint64_t size = 0;
};

class ClipboardSync {
public:
    /// Writes UTF-8 text into the current desktop's Windows clipboard (CF_UNICODETEXT).
    /// Must only be called when attached to the Default desktop (not Winlogon).
    static bool writeUtf8Text(const std::string& utf8) {
        const std::wstring wide = utf8ToWide(utf8);
        if (!openClipboardWithRetry()) {
            return false;
        }

        struct ClipboardCloser {
            ~ClipboardCloser() { CloseClipboard(); }
        } closer;

        if (!EmptyClipboard()) {
            return false;
        }

        const size_t bytes = (wide.size() + 1) * sizeof(wchar_t);
        HGLOBAL hMem = GlobalAlloc(GMEM_MOVEABLE, bytes);
        if (!hMem) {
            return false;
        }

        void* ptr = GlobalLock(hMem);
        if (!ptr) {
            GlobalFree(hMem);
            return false;
        }
        std::memcpy(ptr, wide.c_str(), bytes);
        GlobalUnlock(hMem);

        if (!SetClipboardData(CF_UNICODETEXT, hMem)) {
            GlobalFree(hMem);
            return false;
        }
        // System now owns hMem
        return true;
    }

    /// Writes absolute Windows file paths into CF_HDROP (multi-file Explorer clipboard).
    /// Must only be called when attached to the Default desktop (not Winlogon).
    /// If `expectedSeq` is provided and the user has copied newer content in the meantime,
    /// leaves the user's newer clipboard untouched and returns false.
    static bool writeFileList(const std::vector<std::wstring>& paths,
                              std::optional<DWORD> expectedSeq = std::nullopt) {
        if (paths.empty()) return false;
        if (expectedSeq.has_value() && GetClipboardSequenceNumber() != *expectedSeq) {
            return false;
        }

        if (!openClipboardWithRetry()) {
            return false;
        }

        struct ClipboardCloser {
            ~ClipboardCloser() { CloseClipboard(); }
        } closer;

        // Re-check sequence number after acquiring clipboard lock
        if (expectedSeq.has_value() && GetClipboardSequenceNumber() != *expectedSeq) {
            return false;
        }

        // Calculate double-NUL-terminated UTF-16LE buffer size after DROPFILES header
        size_t wcharCount = 1; // Final terminating NUL
        for (const auto& p : paths) {
            wcharCount += p.size() + 1;
        }
        const size_t totalBytes = sizeof(DROPFILES) + wcharCount * sizeof(wchar_t);

        HGLOBAL hMem = GlobalAlloc(GMEM_MOVEABLE | GMEM_ZEROINIT, totalBytes);
        if (!hMem) {
            return false;
        }

        auto* base = static_cast<uint8_t*>(GlobalLock(hMem));
        if (!base) {
            GlobalFree(hMem);
            return false;
        }

        auto* df = reinterpret_cast<DROPFILES*>(base);
        df->pFiles = sizeof(DROPFILES);
        df->pt.x = 0;
        df->pt.y = 0;
        df->fNC = FALSE;
        df->fWide = TRUE;

        auto* cursor = reinterpret_cast<wchar_t*>(base + sizeof(DROPFILES));
        for (const auto& p : paths) {
            std::memcpy(cursor, p.c_str(), (p.size() + 1) * sizeof(wchar_t));
            cursor += p.size() + 1;
        }
        *cursor = L'\0'; // Double-NUL terminator

        GlobalUnlock(hMem);

        if (!EmptyClipboard()) {
            GlobalFree(hMem);
            return false;
        }

        if (!SetClipboardData(CF_HDROP, hMem)) {
            GlobalFree(hMem);
            return false;
        }
        // System now owns hMem
        return true;
    }

    static bool hasFileList() {
        return IsClipboardFormatAvailable(CF_HDROP) != FALSE;
    }

    /// Extracts file paths from an HDROP handle (usable for both CF_HDROP clipboard & OLE IDropTarget).
    static std::vector<std::wstring> extractPathsFromHDrop(HDROP hDrop) {
        std::vector<std::wstring> out;
        if (!hDrop) return out;
        UINT count = DragQueryFileW(hDrop, 0xFFFFFFFFu, nullptr, 0);
        if (count == 0) return out;
        // Read up to limit + 1 so callers can detect oversized batches and reject cleanly
        const UINT cap = static_cast<UINT>(protocol::kMaxFileTransferCount + 1);
        const UINT toRead = (count > cap) ? cap : count;
        out.reserve(toRead);
        for (UINT i = 0; i < toRead; ++i) {
            UINT len = DragQueryFileW(hDrop, i, nullptr, 0);
            if (len == 0 || len > 32767) continue;
            std::wstring path(len, L'\0');
            if (DragQueryFileW(hDrop, i, path.data(), len + 1) > 0) {
                out.push_back(std::move(path));
            }
        }
        return out;
    }

    /// Reads CF_HDROP file paths from the current desktop's Windows clipboard.
    static std::optional<std::vector<std::wstring>> readFileList(DWORD* outSequenceNumber = nullptr) {
        if (outSequenceNumber) {
            *outSequenceNumber = GetClipboardSequenceNumber();
        }
        if (!IsClipboardFormatAvailable(CF_HDROP)) {
            return std::nullopt;
        }
        if (!openClipboardWithRetry()) {
            return std::nullopt;
        }

        struct ClipboardCloser {
            ~ClipboardCloser() { CloseClipboard(); }
        } closer;

        HANDLE hData = GetClipboardData(CF_HDROP);
        if (!hData) {
            return std::nullopt;
        }
        auto* hDrop = static_cast<HDROP>(GlobalLock(hData));
        if (!hDrop) {
            return std::nullopt;
        }
        std::vector<std::wstring> paths = extractPathsFromHDrop(hDrop);
        GlobalUnlock(hData);
        if (paths.empty()) {
            return std::nullopt;
        }
        return paths;
    }

    /// Validates local Windows paths for upload: regular readable files only, no directories,
    /// no symlinks / reparse points, 1..64 files, <= 2 GiB total, valid unique basenames.
    static std::optional<std::vector<ValidatedLocalFile>> validateLocalUploadFiles(
        const std::vector<std::wstring>& paths) {
        if (paths.empty() || paths.size() > protocol::kMaxFileTransferCount) {
            return std::nullopt;
        }

        std::vector<ValidatedLocalFile> validated;
        validated.reserve(paths.size());
        std::set<std::string> seenLowerNames;
        uint64_t totalBytes = 0;

        for (const auto& path : paths) {
            if (path.empty()) return std::nullopt;

            // Open with FILE_FLAG_OPEN_REPARSE_POINT so symlinks/junctions are detected directly on the handle
            HANDLE hFile = CreateFileW(
                path.c_str(),
                GENERIC_READ,
                FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                nullptr,
                OPEN_EXISTING,
                FILE_FLAG_OPEN_REPARSE_POINT,
                nullptr);
            if (hFile == INVALID_HANDLE_VALUE) {
                return std::nullopt;
            }

            BY_HANDLE_FILE_INFORMATION info{};
            BOOL gotInfo = GetFileInformationByHandle(hFile, &info);
            CloseHandle(hFile);
            if (!gotInfo) {
                return std::nullopt;
            }

            if ((info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0 ||
                (info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0 ||
                (info.dwFileAttributes & FILE_ATTRIBUTE_DEVICE) != 0) {
                return std::nullopt;
            }

            const uint64_t fileSize =
                (static_cast<uint64_t>(info.nFileSizeHigh) << 32) | static_cast<uint64_t>(info.nFileSizeLow);
            if (fileSize > protocol::kMaxFileTransferTotalBytes ||
                totalBytes > protocol::kMaxFileTransferTotalBytes - fileSize) {
                return std::nullopt;
            }

            std::wstring baseW = std::filesystem::path(path).filename().wstring();
            std::string baseUtf8 = wideToUtf8(baseW);
            if (!protocol::isValidTransferBasename(baseUtf8)) {
                return std::nullopt;
            }
            if (!seenLowerNames.insert(protocol::toAsciiLower(baseUtf8)).second) {
                return std::nullopt;
            }

            totalBytes += fileSize;
            validated.push_back(ValidatedLocalFile{ path, std::move(baseUtf8), fileSize });
        }

        return validated;
    }

    /// Reads UTF-8 text from the current desktop's Windows clipboard if CF_UNICODETEXT is available.
    static std::optional<std::string> readUtf8Text(DWORD* outSequenceNumber = nullptr) {
        if (outSequenceNumber) {
            *outSequenceNumber = GetClipboardSequenceNumber();
        }
        if (!IsClipboardFormatAvailable(CF_UNICODETEXT)) {
            return std::nullopt;
        }
        if (!openClipboardWithRetry()) {
            return std::nullopt;
        }

        struct ClipboardCloser {
            ~ClipboardCloser() { CloseClipboard(); }
        } closer;

        HANDLE hData = GetClipboardData(CF_UNICODETEXT);
        if (!hData) {
            return std::nullopt;
        }
        const auto* raw = static_cast<const wchar_t*>(GlobalLock(hData));
        if (!raw) {
            return std::nullopt;
        }
        // Bound clipboard text to 128 KB to avoid giant network transfers
        constexpr size_t kMaxChars = 65536;
        size_t len = wcsnlen(raw, kMaxChars);
        std::wstring wide(raw, len);
        GlobalUnlock(hData);
        return wideToUtf8(wide);
    }

private:
    static bool openClipboardWithRetry() {
        for (int attempt = 0; attempt < 5; ++attempt) {
            if (OpenClipboard(nullptr)) {
                return true;
            }
            Sleep(10);
        }
        return false;
    }
};

} // namespace dh

#endif // _WIN32
