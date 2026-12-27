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
#include <functional>
#include <optional>
#include <set>
#include <string>
#include <vector>

#include "DesktopHelper.h"
#include "Protocol.h"

namespace dh {

struct ValidatedLocalFile {
    std::wstring fullPath;
    std::string relPathUtf8; // Relative POSIX path ("foo.pdf" or "MyFolder/sub/bar.png")
    uint64_t size = 0;
    bool isDir = false;
};

struct ValidatedUploadBatch {
    std::vector<ValidatedLocalFile> entries;      // Flattened manifest entries (files + empty dirs)
    std::vector<ValidatedLocalFile> topLevelRoots; // Top-level user-selected files/folders for shelf display
    uint64_t totalBytes = 0;
};

class ClipboardSync {
public:
    /// Writes UTF-8 text into the current desktop's Windows clipboard (CF_UNICODETEXT).
    /// Must only be called when attached to the Default desktop (not Winlogon).
    static bool writeUtf8Text(const std::string& utf8, HWND ownerHwnd = nullptr) {
        const std::wstring wide = utf8ToWide(utf8);
        if (!openClipboardWithRetry(ownerHwnd)) {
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
                              std::optional<DWORD> expectedSeq = std::nullopt,
                              HWND ownerHwnd = nullptr) {
        if (paths.empty()) return false;
        if (expectedSeq.has_value() && GetClipboardSequenceNumber() != *expectedSeq) {
            return false;
        }

        if (!openClipboardWithRetry(ownerHwnd)) {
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

    /// Validates local Windows files AND folders (recursively) for upload:
    /// regular readable files & directories (including empty subdirectories),
    /// strictly rejecting symlinks / reparse points / junctions at every level,
    /// <= 1024 entries, <= 2 GiB total, valid unique relative paths.
    static std::optional<ValidatedUploadBatch> validateLocalUploadBatch(
        const std::vector<std::wstring>& paths) {
        if (paths.empty() || paths.size() > protocol::kMaxFileTransferCount) {
            return std::nullopt;
        }

        ValidatedUploadBatch batch;
        std::set<std::string> seenLowerRelPaths;
        std::set<std::string> seenLowerRoots;

        std::function<bool(const std::wstring&, const std::string&, size_t, uint64_t&)> walkDir;
        walkDir = [&](const std::wstring& dirPath, const std::string& relPrefix, size_t depth, uint64_t& dirBytesOut) -> bool {
            if (depth > protocol::kMaxFolderDepth) return false;
            std::wstring pattern = dirPath + L"\\*";
            WIN32_FIND_DATAW fd{};
            HANDLE hFind = FindFirstFileW(pattern.c_str(), &fd);
            if (hFind == INVALID_HANDLE_VALUE) {
                return false;
            }
            bool hadChild = false;
            bool ok = true;
            do {
                if (std::wcscmp(fd.cFileName, L".") == 0 || std::wcscmp(fd.cFileName, L"..") == 0) {
                    continue;
                }
                if ((fd.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0 ||
                    (fd.dwFileAttributes & FILE_ATTRIBUTE_DEVICE) != 0) {
                    ok = false;
                    break;
                }
                std::string childName = wideToUtf8(fd.cFileName);
                if (!protocol::isValidTransferBasename(childName)) {
                    ok = false;
                    break;
                }
                std::string childRel = relPrefix + "/" + childName;
                if (!protocol::isValidTransferRelativePath(childRel)) {
                    ok = false;
                    break;
                }
                std::wstring childFull = dirPath + L"\\" + fd.cFileName;
                hadChild = true;

                if ((fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
                    uint64_t subBytes = 0;
                    if (!walkDir(childFull, childRel, depth + 1, subBytes)) {
                        ok = false;
                        break;
                    }
                    dirBytesOut += subBytes;
                } else {
                    if (batch.entries.size() >= protocol::kMaxFileTransferCount) {
                        ok = false;
                        break;
                    }
                    HANDLE hFile = CreateFileW(
                        childFull.c_str(), GENERIC_READ,
                        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                        nullptr, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
                    if (hFile == INVALID_HANDLE_VALUE) { ok = false; break; }
                    BY_HANDLE_FILE_INFORMATION info{};
                    BOOL gotInfo = GetFileInformationByHandle(hFile, &info);
                    CloseHandle(hFile);
                    if (!gotInfo ||
                        (info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0 ||
                        (info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0 ||
                        (info.dwFileAttributes & FILE_ATTRIBUTE_DEVICE) != 0) {
                        ok = false;
                        break;
                    }
                    const uint64_t fileSize =
                        (static_cast<uint64_t>(info.nFileSizeHigh) << 32) | static_cast<uint64_t>(info.nFileSizeLow);
                    if (fileSize > protocol::kMaxFileTransferTotalBytes ||
                        batch.totalBytes > protocol::kMaxFileTransferTotalBytes - fileSize) {
                        ok = false;
                        break;
                    }
                    if (!seenLowerRelPaths.insert(protocol::toAsciiLower(childRel)).second) {
                        ok = false;
                        break;
                    }
                    batch.totalBytes += fileSize;
                    dirBytesOut += fileSize;
                    batch.entries.push_back(ValidatedLocalFile{ childFull, std::move(childRel), fileSize, false });
                }
            } while (FindNextFileW(hFind, &fd));
            FindClose(hFind);

            if (!ok) return false;
            if (!hadChild) {
                // Preserve empty directory explicitly in manifest
                if (batch.entries.size() >= protocol::kMaxFileTransferCount) return false;
                if (!seenLowerRelPaths.insert(protocol::toAsciiLower(relPrefix)).second) return false;
                batch.entries.push_back(ValidatedLocalFile{ dirPath, relPrefix, 0, true });
            }
            return true;
        };

        for (const auto& rawPath : paths) {
            if (rawPath.empty()) return std::nullopt;
            // Trim trailing slash if any
            std::wstring path = rawPath;
            while (path.size() > 3 && (path.back() == L'\\' || path.back() == L'/')) {
                path.pop_back();
            }

            DWORD attrs = GetFileAttributesW(path.c_str());
            if (attrs == INVALID_FILE_ATTRIBUTES) return std::nullopt;
            if ((attrs & FILE_ATTRIBUTE_REPARSE_POINT) != 0 || (attrs & FILE_ATTRIBUTE_DEVICE) != 0) {
                return std::nullopt;
            }

            std::wstring baseW = std::filesystem::path(path).filename().wstring();
            std::string baseUtf8 = wideToUtf8(baseW);
            if (!protocol::isValidTransferBasename(baseUtf8)) return std::nullopt;
            if (!seenLowerRoots.insert(protocol::toAsciiLower(baseUtf8)).second) return std::nullopt;

            if ((attrs & FILE_ATTRIBUTE_DIRECTORY) != 0) {
                uint64_t folderBytes = 0;
                if (!walkDir(path, baseUtf8, 1, folderBytes)) {
                    return std::nullopt;
                }
                batch.topLevelRoots.push_back(ValidatedLocalFile{ path, baseUtf8, folderBytes, true });
            } else {
                if (batch.entries.size() >= protocol::kMaxFileTransferCount) return std::nullopt;
                HANDLE hFile = CreateFileW(
                    path.c_str(), GENERIC_READ,
                    FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                    nullptr, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
                if (hFile == INVALID_HANDLE_VALUE) return std::nullopt;
                BY_HANDLE_FILE_INFORMATION info{};
                BOOL gotInfo = GetFileInformationByHandle(hFile, &info);
                CloseHandle(hFile);
                if (!gotInfo ||
                    (info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0 ||
                    (info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0 ||
                    (info.dwFileAttributes & FILE_ATTRIBUTE_DEVICE) != 0) {
                    return std::nullopt;
                }
                const uint64_t fileSize =
                    (static_cast<uint64_t>(info.nFileSizeHigh) << 32) | static_cast<uint64_t>(info.nFileSizeLow);
                if (fileSize > protocol::kMaxFileTransferTotalBytes ||
                    batch.totalBytes > protocol::kMaxFileTransferTotalBytes - fileSize) {
                    return std::nullopt;
                }
                if (!seenLowerRelPaths.insert(protocol::toAsciiLower(baseUtf8)).second) return std::nullopt;
                batch.totalBytes += fileSize;
                ValidatedLocalFile item{ path, baseUtf8, fileSize, false };
                batch.entries.push_back(item);
                batch.topLevelRoots.push_back(std::move(item));
            }
        }

        if (batch.entries.empty()) return std::nullopt;
        return batch;
    }

    static std::optional<std::vector<ValidatedLocalFile>> validateLocalUploadFiles(
        const std::vector<std::wstring>& paths) {
        auto batch = validateLocalUploadBatch(paths);
        if (!batch.has_value()) return std::nullopt;
        return std::move(batch->entries);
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
    static bool openClipboardWithRetry(HWND ownerHwnd = nullptr) {
        for (int attempt = 0; attempt < 5; ++attempt) {
            if (OpenClipboard(ownerHwnd)) {
                return true;
            }
            Sleep(10);
        }
        return false;
    }
};

} // namespace dh

#endif // _WIN32
