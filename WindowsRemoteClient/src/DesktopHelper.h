#pragma once

#if defined(_WIN32)

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>

#include <algorithm>
#include <chrono>
#include <cwctype>
#include <string>

#include "Logger.h"

namespace dh {

inline std::string wideToUtf8(const std::wstring& w) {
    if (w.empty()) return {};
    int needed = WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()), nullptr, 0, nullptr, nullptr);
    if (needed <= 0) return {};
    std::string out(static_cast<size_t>(needed), '\0');
    WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()), out.data(), needed, nullptr, nullptr);
    return out;
}

inline std::wstring utf8ToWide(const std::string& s) {
    if (s.empty()) return {};
    int needed = MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
    if (needed <= 0) return {};
    std::wstring out(static_cast<size_t>(needed), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), out.data(), needed);
    return out;
}

/// Manages thread desktop attachment on a dedicated windowless worker thread.
/// Enables SendInput() to control Default desktop, Winlogon (Login / Lock screen),
/// and UAC Secure Desktop seamlessly when running as NT AUTHORITY\SYSTEM.
class DesktopAttacher {
public:
    DesktopAttacher() = default;
    ~DesktopAttacher() { closeCurrentDesktop(); }

    DesktopAttacher(const DesktopAttacher&) = delete;
    DesktopAttacher& operator=(const DesktopAttacher&) = delete;

    /// Ensures the calling thread is attached to the currently active input desktop.
    /// Must ONLY be called from a dedicated thread that owns no windows or hooks.
    bool ensureAttachedToActiveInputDesktop(bool forceCheck = false) {
        const auto now = std::chrono::steady_clock::now();
        if (!forceCheck && currentDesktop_ != nullptr &&
            (now - lastCheckTime_) < std::chrono::milliseconds(100)) {
            return true;
        }
        lastCheckTime_ = now;

        constexpr DWORD kDesktopAccess =
            DESKTOP_READOBJECTS | DESKTOP_WRITEOBJECTS |
            DESKTOP_SWITCHDESKTOP | DESKTOP_CREATEMENU |
            DESKTOP_CREATEWINDOW | GENERIC_WRITE | GENERIC_READ;

        HDESK inputDesk = OpenInputDesktop(0, FALSE, kDesktopAccess);
        if (!inputDesk) {
            inputDesk = OpenInputDesktop(0, FALSE, MAXIMUM_ALLOWED);
        }
        if (!inputDesk) {
            // Fall back to explicit Winlogon / Default if OpenInputDesktop is temporarily unavailable
            inputDesk = OpenDesktopW(L"Winlogon", 0, FALSE, MAXIMUM_ALLOWED);
            if (!inputDesk) {
                inputDesk = OpenDesktopW(L"Default", 0, FALSE, MAXIMUM_ALLOWED);
            }
        }
        if (!inputDesk) {
            return currentDesktop_ != nullptr;
        }

        const std::wstring newName = queryDesktopName(inputDesk);
        if (currentDesktop_ != nullptr && !newName.empty() && equalsIgnoreCase(newName, currentDesktopName_)) {
            CloseDesktop(inputDesk);
            return true;
        }

        if (SetThreadDesktop(inputDesk)) {
            if (currentDesktop_ != nullptr) {
                CloseDesktop(currentDesktop_);
            }
            currentDesktop_ = inputDesk;
            const std::string prevUtf8 = wideToUtf8(currentDesktopName_);
            currentDesktopName_ = newName;
            Logger::instance().info("Attached input thread to desktop: " +
                                    (prevUtf8.empty() ? "<init>" : prevUtf8) + " -> " +
                                    (newName.empty() ? "<unknown>" : wideToUtf8(newName)));
            return true;
        }

        const DWORD err = GetLastError();
        CloseDesktop(inputDesk);
        Logger::instance().warn("SetThreadDesktop failed (error=" + std::to_string(err) +
                                ") for desktop: " + wideToUtf8(newName));
        return currentDesktop_ != nullptr;
    }

    bool isSecureDesktop() const {
        return equalsIgnoreCase(currentDesktopName_, L"Winlogon") ||
               equalsIgnoreCase(currentDesktopName_, L"Screen-saver");
    }

    bool isDefaultDesktop() const {
        return equalsIgnoreCase(currentDesktopName_, L"Default");
    }

    std::string currentDesktopNameUtf8() const {
        return wideToUtf8(currentDesktopName_);
    }

    /// Triggers the Secure Attention Sequence (Ctrl+Alt+Del) via sas.dll.
    /// Succeeds when running under LocalSystem (requires SoftwareSASGeneration policy or SYSTEM service).
    static bool triggerWindowsSAS() {
        HMODULE sasModule = LoadLibraryW(L"sas.dll");
        if (!sasModule) {
            Logger::instance().warn("sas.dll not available for SendSAS");
            return false;
        }
        using SendSASFn = VOID(WINAPI*)(BOOL asUser);
        auto rawProc = reinterpret_cast<void*>(GetProcAddress(sasModule, "SendSAS"));
        auto fn = reinterpret_cast<SendSASFn>(rawProc);
        bool ok = false;
        if (fn) {
            fn(FALSE);
            ok = true;
            Logger::instance().info("Triggered SendSAS(FALSE) for Ctrl+Alt+Del");
        }
        FreeLibrary(sasModule);
        return ok;
    }

    static std::wstring queryDesktopName(HDESK desk) {
        if (!desk) return {};
        DWORD needed = 0;
        GetUserObjectInformationW(desk, UOI_NAME, nullptr, 0, &needed);
        if (needed == 0 || needed > 4096) return {};
        std::wstring name(needed / sizeof(wchar_t), L'\0');
        if (!GetUserObjectInformationW(desk, UOI_NAME, name.data(), needed, &needed)) {
            return {};
        }
        while (!name.empty() && name.back() == L'\0') {
            name.pop_back();
        }
        return name;
    }

private:
    static bool equalsIgnoreCase(const std::wstring& a, const std::wstring& b) {
        if (a.size() != b.size()) return false;
        for (size_t i = 0; i < a.size(); ++i) {
            if (std::towlower(a[i]) != std::towlower(b[i])) return false;
        }
        return true;
    }

    void closeCurrentDesktop() {
        if (currentDesktop_ != nullptr) {
            CloseDesktop(currentDesktop_);
            currentDesktop_ = nullptr;
        }
        currentDesktopName_.clear();
    }

    HDESK currentDesktop_ = nullptr;
    std::wstring currentDesktopName_;
    std::chrono::steady_clock::time_point lastCheckTime_{};
};

} // namespace dh

#endif // _WIN32
