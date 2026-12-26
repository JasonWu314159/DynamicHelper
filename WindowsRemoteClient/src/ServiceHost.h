#pragma once

#if defined(_WIN32)

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <windows.h>
#include <aclapi.h>
#include <objbase.h>
#include <shellapi.h>
#include <shlobj.h>
#include <wtsapi32.h>

#include <atomic>
#include <filesystem>
#include <iostream>
#include <string>
#include <vector>

#include "DesktopHelper.h"
#include "Logger.h"

namespace dh {

class ServiceHost {
public:
    static constexpr const wchar_t* kServiceName = L"DynamicHelperRemoteService";
    static constexpr const wchar_t* kDisplayName = L"DynamicHelper Remote Control Service";
    static constexpr const wchar_t* kDescription =
        L"Allows DynamicHelper on macOS to control keyboard and mouse across Windows login screen (Winlogon), UAC, and user desktop.";

    static std::wstring getExecutablePath() {
        wchar_t path[MAX_PATH]{};
        DWORD len = GetModuleFileNameW(nullptr, path, MAX_PATH);
        return std::wstring(path, len);
    }

    static std::wstring agentStopEventName(DWORD sessionId) {
        return L"Global\\DynamicHelperRemoteAgentStop_" + std::to_wstring(sessionId);
    }

    static int installAndStartService() {
        SC_HANDLE scm = OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CREATE_SERVICE | SC_MANAGER_CONNECT);
        if (!scm) {
            std::cerr << "Failed to open Service Control Manager (err=" << GetLastError()
                      << "). Please run as Administrator.\n";
            return 1;
        }

        const std::wstring exePath = getExecutablePath();
        const std::wstring cmdLine = L"\"" + exePath + L"\" --service";

        SC_HANDLE svc = OpenServiceW(scm, kServiceName, SERVICE_ALL_ACCESS);
        if (svc) {
            if (!ChangeServiceConfigW(
                    svc, SERVICE_WIN32_OWN_PROCESS, SERVICE_AUTO_START, SERVICE_ERROR_NORMAL,
                    cmdLine.c_str(), nullptr, nullptr, nullptr, L"LocalSystem", nullptr, kDisplayName)) {
                std::cerr << "Failed to update existing service config (err=" << GetLastError() << ")\n";
                CloseServiceHandle(svc);
                CloseServiceHandle(scm);
                return 1;
            }
            std::cout << "Updated existing Windows service: DynamicHelperRemoteService\n";
        } else {
            svc = CreateServiceW(
                scm,
                kServiceName,
                kDisplayName,
                SERVICE_ALL_ACCESS,
                SERVICE_WIN32_OWN_PROCESS,
                SERVICE_AUTO_START,
                SERVICE_ERROR_NORMAL,
                cmdLine.c_str(),
                nullptr,
                nullptr,
                nullptr,
                L"LocalSystem",
                nullptr);
            if (!svc) {
                std::cerr << "CreateServiceW failed (err=" << GetLastError() << ")\n";
                CloseServiceHandle(scm);
                return 1;
            }
            std::cout << "Installed Windows service: DynamicHelperRemoteService (LocalSystem, Auto-Start)\n";
        }

        SERVICE_DESCRIPTIONW desc{};
        desc.lpDescription = const_cast<LPWSTR>(kDescription);
        ChangeServiceConfig2W(svc, SERVICE_CONFIG_DESCRIPTION, &desc);

        // Configure automatic restart on failure so 24/7 operation is resilient
        SC_ACTION actions[3] = {
            { SC_ACTION_RESTART, 3000 },
            { SC_ACTION_RESTART, 5000 },
            { SC_ACTION_RESTART, 10000 }
        };
        SERVICE_FAILURE_ACTIONSW failureActions{};
        failureActions.dwResetPeriod = 86400;
        failureActions.cActions = 3;
        failureActions.lpsaActions = actions;
        ChangeServiceConfig2W(svc, SERVICE_CONFIG_FAILURE_ACTIONS, &failureActions);

        // Allow standard logged-in users to start/stop the service (Quit All / reopen from Desktop shortcut without UAC)
        grantUserServiceStartStop(svc);

        // Enable SoftwareSASGeneration policy (value=1: Services) so Ctrl+Alt+Del via SendSAS works on Winlogon
        enableSoftwareSASPolicy();

        // Prepare shared ProgramData directory writable by standard users (so Tray UI can save config.json)
        prepareSharedDataDirectory();

        // Register System Tray UI auto-start on user login
        configureTrayAutoStart(true, exePath);

        // Create Desktop shortcut ("DynamicHelper Remote.lnk") so users can easily reopen after quitting
        if (createDesktopShortcut(exePath, true)) {
            std::cout << "Created Desktop shortcut: DynamicHelper Remote\n";
        }

        // Add Windows Firewall rules for UDP 53863 discovery, UDP 59621 fast input & outbound TCP 59620
        configureFirewallRules(true);

        if (!StartServiceW(svc, 0, nullptr)) {
            DWORD err = GetLastError();
            if (err == ERROR_SERVICE_ALREADY_RUNNING) {
                std::cout << "Service is already running.\n";
            } else {
                std::cerr << "StartServiceW failed (err=" << err << ")\n";
                CloseServiceHandle(svc);
                CloseServiceHandle(scm);
                return 1;
            }
        } else {
            std::cout << "Service started successfully. Login screen & desktop control is now active!\n";
        }

        CloseServiceHandle(svc);
        CloseServiceHandle(scm);
        return 0;
    }

    static int uninstallService() {
        SC_HANDLE scm = OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CONNECT);
        if (!scm) {
            std::cerr << "Failed to open Service Control Manager (err=" << GetLastError()
                      << "). Please run as Administrator.\n";
            return 1;
        }

        SC_HANDLE svc = OpenServiceW(scm, kServiceName, SERVICE_STOP | SERVICE_QUERY_STATUS | DELETE);
        if (!svc) {
            DWORD err = GetLastError();
            CloseServiceHandle(scm);
            if (err == ERROR_SERVICE_DOES_NOT_EXIST) {
                std::cout << "Service is not installed.\n";
                configureFirewallRules(false);
                return 0;
            }
            std::cerr << "OpenServiceW failed (err=" << err << ")\n";
            return 1;
        }

        SERVICE_STATUS status{};
        ControlService(svc, SERVICE_CONTROL_STOP, &status);
        for (int i = 0; i < 30; ++i) {
            if (QueryServiceStatus(svc, &status) && status.dwCurrentState == SERVICE_STOPPED) {
                break;
            }
            Sleep(200);
        }

        if (!DeleteService(svc)) {
            std::cerr << "DeleteService failed (err=" << GetLastError() << ")\n";
            CloseServiceHandle(svc);
            CloseServiceHandle(scm);
            return 1;
        }

        CloseServiceHandle(svc);
        CloseServiceHandle(scm);
        configureTrayAutoStart(false, L"");
        removeDesktopShortcuts();
        configureFirewallRules(false);
        std::cout << "Service uninstalled, desktop shortcut, tray auto-start and firewall rules removed.\n";
        return 0;
    }

    static bool startServiceIfStopped(bool allowElevateFallback = true) {
        SC_HANDLE scm = OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CONNECT);
        if (!scm) return false;

        SC_HANDLE querySvc = OpenServiceW(scm, kServiceName, SERVICE_QUERY_STATUS);
        if (!querySvc) {
            DWORD err = GetLastError();
            CloseServiceHandle(scm);
            return (err == ERROR_SERVICE_DOES_NOT_EXIST);
        }
        SERVICE_STATUS_PROCESS ssp{};
        DWORD bytes = 0;
        if (QueryServiceStatusEx(querySvc, SC_STATUS_PROCESS_INFO, reinterpret_cast<LPBYTE>(&ssp), sizeof(ssp), &bytes)) {
            if (ssp.dwCurrentState == SERVICE_RUNNING || ssp.dwCurrentState == SERVICE_START_PENDING) {
                CloseServiceHandle(querySvc);
                CloseServiceHandle(scm);
                return true;
            }
        }
        CloseServiceHandle(querySvc);

        SC_HANDLE svc = OpenServiceW(scm, kServiceName, SERVICE_START | SERVICE_QUERY_STATUS);
        if (!svc) {
            DWORD err = GetLastError();
            CloseServiceHandle(scm);
            if (err == ERROR_ACCESS_DENIED && allowElevateFallback) {
                return runElevatedSelf(L"--start-service");
            }
            return false;
        }

        bool ok = false;
        if (StartServiceW(svc, 0, nullptr) || GetLastError() == ERROR_SERVICE_ALREADY_RUNNING) {
            ok = true;
            for (int i = 0; i < 25; ++i) {
                SERVICE_STATUS status{};
                if (QueryServiceStatus(svc, &status) && status.dwCurrentState == SERVICE_RUNNING) {
                    break;
                }
                Sleep(200);
            }
        }
        CloseServiceHandle(svc);
        CloseServiceHandle(scm);
        return ok;
    }

    static bool stopServiceIfRunning(bool allowElevateFallback = true) {
        SC_HANDLE scm = OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CONNECT);
        if (!scm) return false;

        SC_HANDLE querySvc = OpenServiceW(scm, kServiceName, SERVICE_QUERY_STATUS);
        if (!querySvc) {
            DWORD err = GetLastError();
            CloseServiceHandle(scm);
            return (err == ERROR_SERVICE_DOES_NOT_EXIST);
        }
        SERVICE_STATUS_PROCESS ssp{};
        DWORD bytes = 0;
        if (QueryServiceStatusEx(querySvc, SC_STATUS_PROCESS_INFO, reinterpret_cast<LPBYTE>(&ssp), sizeof(ssp), &bytes)) {
            if (ssp.dwCurrentState == SERVICE_STOPPED) {
                CloseServiceHandle(querySvc);
                CloseServiceHandle(scm);
                return true;
            }
        }
        CloseServiceHandle(querySvc);

        SC_HANDLE svc = OpenServiceW(scm, kServiceName, SERVICE_STOP | SERVICE_QUERY_STATUS);
        if (!svc) {
            DWORD err = GetLastError();
            CloseServiceHandle(scm);
            if (err == ERROR_ACCESS_DENIED && allowElevateFallback) {
                return runElevatedSelf(L"--stop-service");
            }
            return false;
        }

        SERVICE_STATUS status{};
        bool ok = false;
        if (ControlService(svc, SERVICE_CONTROL_STOP, &status) || GetLastError() == ERROR_SERVICE_NOT_ACTIVE) {
            ok = true;
            for (int i = 0; i < 30; ++i) {
                if (QueryServiceStatus(svc, &status) && status.dwCurrentState == SERVICE_STOPPED) {
                    break;
                }
                Sleep(200);
            }
        }
        CloseServiceHandle(svc);
        CloseServiceHandle(scm);
        return ok;
    }

    static bool createDesktopShortcut(const std::wstring& exePath, bool preferPublicDesktop = false) {
        HRESULT hrInit = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
        const bool needUninit = SUCCEEDED(hrInit);

        PWSTR desktopFolder = nullptr;
        if (preferPublicDesktop) {
            if (FAILED(SHGetKnownFolderPath(FOLDERID_PublicDesktop, 0, nullptr, &desktopFolder))) {
                desktopFolder = nullptr;
            }
        }
        if (!desktopFolder) {
            if (FAILED(SHGetKnownFolderPath(FOLDERID_Desktop, 0, nullptr, &desktopFolder))) {
                if (needUninit) CoUninitialize();
                return false;
            }
        }

        std::wstring lnkPath = std::wstring(desktopFolder) + L"\\DynamicHelper Remote.lnk";
        CoTaskMemFree(desktopFolder);

        IShellLinkW* psl = nullptr;
        HRESULT hr = CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER,
                                      IID_IShellLinkW, reinterpret_cast<void**>(&psl));
        bool ok = false;
        if (SUCCEEDED(hr) && psl) {
            std::wstring workDir = std::filesystem::path(exePath).parent_path().wstring();
            psl->SetPath(exePath.c_str());
            psl->SetArguments(L"--tray");
            psl->SetWorkingDirectory(workDir.c_str());
            psl->SetDescription(L"DynamicHelper Remote - 遠端操控與系統列設定");
            psl->SetIconLocation(L"%SystemRoot%\\System32\\mstsc.exe", 0);

            IPersistFile* ppf = nullptr;
            if (SUCCEEDED(psl->QueryInterface(IID_IPersistFile, reinterpret_cast<void**>(&ppf))) && ppf) {
                ok = SUCCEEDED(ppf->Save(lnkPath.c_str(), TRUE));
                ppf->Release();
            }
            psl->Release();
        }

        if (needUninit) CoUninitialize();
        return ok;
    }

    static void removeDesktopShortcuts() {
        auto removeInFolder = [](REFKNOWNFOLDERID folderId) {
            PWSTR desktopFolder = nullptr;
            if (SUCCEEDED(SHGetKnownFolderPath(folderId, 0, nullptr, &desktopFolder)) && desktopFolder) {
                std::wstring lnkPath = std::wstring(desktopFolder) + L"\\DynamicHelper Remote.lnk";
                DeleteFileW(lnkPath.c_str());
                CoTaskMemFree(desktopFolder);
            }
        };
        removeInFolder(FOLDERID_PublicDesktop);
        removeInFolder(FOLDERID_Desktop);
    }

    static int printStatus() {
        SC_HANDLE scm = OpenSCManagerW(nullptr, nullptr, SC_MANAGER_CONNECT);
        if (!scm) {
            std::cerr << "Cannot open SCM (err=" << GetLastError() << ")\n";
            return 1;
        }
        SC_HANDLE svc = OpenServiceW(scm, kServiceName, SERVICE_QUERY_STATUS);
        if (!svc) {
            std::cout << "Service status: NOT INSTALLED\n";
            CloseServiceHandle(scm);
            return 0;
        }
        SERVICE_STATUS_PROCESS ssp{};
        DWORD bytesNeeded = 0;
        if (QueryServiceStatusEx(svc, SC_STATUS_PROCESS_INFO, reinterpret_cast<LPBYTE>(&ssp), sizeof(ssp), &bytesNeeded)) {
            const char* stateStr = "UNKNOWN";
            switch (ssp.dwCurrentState) {
                case SERVICE_STOPPED:          stateStr = "STOPPED"; break;
                case SERVICE_START_PENDING:    stateStr = "START_PENDING"; break;
                case SERVICE_STOP_PENDING:     stateStr = "STOP_PENDING"; break;
                case SERVICE_RUNNING:          stateStr = "RUNNING"; break;
                case SERVICE_PAUSED:           stateStr = "PAUSED"; break;
                default: break;
            }
            std::cout << "Service status: " << stateStr << " (PID=" << ssp.dwProcessId << ")\n";
        }
        std::cout << "Active console session: " << WTSGetActiveConsoleSessionId() << "\n";
        CloseServiceHandle(svc);
        CloseServiceHandle(scm);
        return 0;
    }

    static int runAsService() {
        SERVICE_TABLE_ENTRYW table[] = {
            { const_cast<LPWSTR>(kServiceName), serviceMain },
            { nullptr, nullptr }
        };
        if (!StartServiceCtrlDispatcherW(table)) {
            Logger::instance().error("StartServiceCtrlDispatcherW failed (err=" + std::to_string(GetLastError()) + ")");
            return 1;
        }
        return 0;
    }

private:
    static bool runElevatedSelf(const wchar_t* args) {
        std::wstring exe = getExecutablePath();
        SHELLEXECUTEINFOW sei{};
        sei.cbSize = sizeof(sei);
        sei.fMask = SEE_MASK_NOCLOSEPROCESS;
        sei.lpVerb = L"runas";
        sei.lpFile = exe.c_str();
        sei.lpParameters = args;
        sei.nShow = SW_HIDE;
        if (!ShellExecuteExW(&sei)) {
            return false;
        }
        bool ok = true;
        if (sei.hProcess) {
            WaitForSingleObject(sei.hProcess, 15000);
            DWORD exitCode = 1;
            if (GetExitCodeProcess(sei.hProcess, &exitCode)) {
                ok = (exitCode == 0);
            }
            CloseHandle(sei.hProcess);
        }
        return ok;
    }

    static void grantUserServiceStartStop(SC_HANDLE svc) {
        DWORD needed = 0;
        QueryServiceObjectSecurity(svc, DACL_SECURITY_INFORMATION, nullptr, 0, &needed);
        if (needed == 0) return;
        std::vector<BYTE> sdBuf(needed);
        if (!QueryServiceObjectSecurity(svc, DACL_SECURITY_INFORMATION, sdBuf.data(), needed, &needed)) {
            return;
        }

        BOOL daclPresent = FALSE;
        BOOL daclDefaulted = FALSE;
        PACL oldDacl = nullptr;
        if (!GetSecurityDescriptorDacl(reinterpret_cast<PSECURITY_DESCRIPTOR>(sdBuf.data()),
                                       &daclPresent, &oldDacl, &daclDefaulted)) {
            return;
        }

        BYTE sidBuf[SECURITY_MAX_SID_SIZE]{};
        DWORD sidSize = sizeof(sidBuf);
        if (!CreateWellKnownSid(WinBuiltinUsersSid, nullptr, sidBuf, &sidSize)) {
            return;
        }

        EXPLICIT_ACCESS_W ea{};
        ea.grfAccessPermissions = SERVICE_QUERY_STATUS | SERVICE_START | SERVICE_STOP;
        ea.grfAccessMode = GRANT_ACCESS;
        ea.grfInheritance = NO_INHERITANCE;
        ea.Trustee.TrusteeForm = TRUSTEE_IS_SID;
        ea.Trustee.TrusteeType = TRUSTEE_IS_WELL_KNOWN_GROUP;
        ea.Trustee.ptstrName = reinterpret_cast<LPWSTR>(sidBuf);

        PACL newDacl = nullptr;
        if (SetEntriesInAclW(1, &ea, oldDacl, &newDacl) == ERROR_SUCCESS && newDacl) {
            SECURITY_DESCRIPTOR newSd{};
            if (InitializeSecurityDescriptor(&newSd, SECURITY_DESCRIPTOR_REVISION) &&
                SetSecurityDescriptorDacl(&newSd, TRUE, newDacl, FALSE)) {
                SetServiceObjectSecurity(svc, DACL_SECURITY_INFORMATION, &newSd);
            }
            LocalFree(newDacl);
        }
    }

    static void prepareSharedDataDirectory() {
        wchar_t buf[MAX_PATH]{};
        DWORD len = GetEnvironmentVariableW(L"ProgramData", buf, MAX_PATH);
        if (len == 0 || len >= MAX_PATH) return;
        std::wstring dir = std::wstring(buf, len) + L"\\DynamicHelperRemote";
        CreateDirectoryW(dir.c_str(), nullptr);
        // Grant BUILTIN\Users (SID S-1-5-32-545) Modify permission so Tray UI saves config.json without UAC
        runSilentCommand(L"icacls \"" + dir + L"\" /grant *S-1-5-32-545:(OI)(CI)M /T");
    }

    static void configureTrayAutoStart(bool install, const std::wstring& exePath) {
        HKEY hKey = nullptr;
        if (RegOpenKeyExW(HKEY_LOCAL_MACHINE,
                          L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Run",
                          0, KEY_SET_VALUE, &hKey) != ERROR_SUCCESS) {
            return;
        }
        if (install) {
            std::wstring val = L"\"" + exePath + L"\" --tray --minimized";
            RegSetValueExW(hKey, L"DynamicHelperRemoteTray", 0, REG_SZ,
                           reinterpret_cast<const BYTE*>(val.c_str()),
                           static_cast<DWORD>((val.size() + 1) * sizeof(wchar_t)));
        } else {
            RegDeleteValueW(hKey, L"DynamicHelperRemoteTray");
        }
        RegCloseKey(hKey);
    }

    static void enableSoftwareSASPolicy() {
        HKEY hKey = nullptr;
        if (RegCreateKeyExW(HKEY_LOCAL_MACHINE,
                            L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Policies\\System",
                            0, nullptr, 0, KEY_SET_VALUE | KEY_QUERY_VALUE, nullptr, &hKey, nullptr) == ERROR_SUCCESS) {
            DWORD current = 0;
            DWORD size = sizeof(current);
            DWORD type = 0;
            LONG q = RegQueryValueExW(hKey, L"SoftwareSASGeneration", nullptr, &type,
                                      reinterpret_cast<LPBYTE>(&current), &size);
            if (q != ERROR_SUCCESS || current == 0) {
                DWORD value = 1; // 1 = Services allowed to generate SAS
                RegSetValueExW(hKey, L"SoftwareSASGeneration", 0, REG_DWORD,
                               reinterpret_cast<const BYTE*>(&value), sizeof(value));
            }
            RegCloseKey(hKey);
        }
    }

    static void runSilentCommand(const std::wstring& cmdLine) {
        STARTUPINFOW si{};
        si.cb = sizeof(si);
        PROCESS_INFORMATION pi{};
        std::wstring mutableCmd = cmdLine;
        if (CreateProcessW(nullptr, mutableCmd.data(), nullptr, nullptr, FALSE,
                           CREATE_NO_WINDOW, nullptr, nullptr, &si, &pi)) {
            WaitForSingleObject(pi.hProcess, 10000);
            CloseHandle(pi.hProcess);
            CloseHandle(pi.hThread);
        }
    }

    static void configureFirewallRules(bool install) {
        // Remove any prior rules first to stay idempotent
        runSilentCommand(L"netsh advfirewall firewall delete rule name=\"DynamicHelper Remote UDP Discovery\"");
        runSilentCommand(L"netsh advfirewall firewall delete rule name=\"DynamicHelper Remote UDP Fast Input\"");
        runSilentCommand(L"netsh advfirewall firewall delete rule name=\"DynamicHelper Remote TCP Control\"");
        if (install) {
            const std::wstring exe = getExecutablePath();
            runSilentCommand(
                L"netsh advfirewall firewall add rule name=\"DynamicHelper Remote UDP Discovery\" "
                L"dir=in action=allow protocol=UDP localport=53863 profile=any program=\"" + exe + L"\" enable=yes");
            runSilentCommand(
                L"netsh advfirewall firewall add rule name=\"DynamicHelper Remote UDP Fast Input\" "
                L"dir=in action=allow protocol=UDP localport=59621 profile=any program=\"" + exe + L"\" enable=yes");
            runSilentCommand(
                L"netsh advfirewall firewall add rule name=\"DynamicHelper Remote TCP Control\" "
                L"dir=out action=allow protocol=TCP remoteport=59620 profile=any program=\"" + exe + L"\" enable=yes");
        }
    }

    static bool enablePrivilege(HANDLE token, LPCWSTR privName) {
        LUID luid{};
        if (!LookupPrivilegeValueW(nullptr, privName, &luid)) return false;
        TOKEN_PRIVILEGES tp{};
        tp.PrivilegeCount = 1;
        tp.Privileges[0].Luid = luid;
        tp.Privileges[0].Attributes = SE_PRIVILEGE_ENABLED;
        return AdjustTokenPrivileges(token, FALSE, &tp, sizeof(tp), nullptr, nullptr) != FALSE;
    }

    static bool launchAgentInSession(DWORD sessionId, HANDLE& outProcessHandle) {
        outProcessHandle = nullptr;
        if (sessionId == 0xFFFFFFFF) return false;

        HANDLE selfToken = nullptr;
        if (!OpenProcessToken(GetCurrentProcess(),
                              TOKEN_DUPLICATE | TOKEN_QUERY | TOKEN_ASSIGN_PRIMARY |
                              TOKEN_ADJUST_SESSIONID | TOKEN_ADJUST_DEFAULT | TOKEN_ADJUST_PRIVILEGES,
                              &selfToken)) {
            Logger::instance().error("OpenProcessToken failed (err=" + std::to_string(GetLastError()) + ")");
            return false;
        }

        enablePrivilege(selfToken, SE_TCB_NAME);
        enablePrivilege(selfToken, SE_ASSIGNPRIMARYTOKEN_NAME);
        enablePrivilege(selfToken, SE_INCREASE_QUOTA_NAME);

        HANDLE agentToken = nullptr;
        BOOL dupOk = DuplicateTokenEx(
            selfToken,
            MAXIMUM_ALLOWED,
            nullptr,
            SecurityIdentification,
            TokenPrimary,
            &agentToken);
        CloseHandle(selfToken);

        if (!dupOk || !agentToken) {
            Logger::instance().error("DuplicateTokenEx failed (err=" + std::to_string(GetLastError()) + ")");
            return false;
        }

        if (!SetTokenInformation(agentToken, TokenSessionId, &sessionId, sizeof(sessionId))) {
            Logger::instance().error("SetTokenInformation(TokenSessionId=" + std::to_string(sessionId) +
                                     ") failed (err=" + std::to_string(GetLastError()) + ")");
            CloseHandle(agentToken);
            return false;
        }

        // Grant UIAccess so SendInput bypasses UIPI across elevated windows & Secure Desktop
        DWORD uiAccess = 1;
        SetTokenInformation(agentToken, TokenUIAccess, &uiAccess, sizeof(uiAccess));

        const std::wstring exePath = getExecutablePath();
        std::wstring cmdLine = L"\"" + exePath + L"\" --agent --session " + std::to_wstring(sessionId);

        STARTUPINFOW si{};
        si.cb = sizeof(si);
        si.lpDesktop = const_cast<LPWSTR>(L"winsta0\\default");

        PROCESS_INFORMATION pi{};
        BOOL created = CreateProcessAsUserW(
            agentToken,
            exePath.c_str(),
            cmdLine.data(),
            nullptr,
            nullptr,
            FALSE,
            CREATE_NO_WINDOW | NORMAL_PRIORITY_CLASS,
            nullptr,
            nullptr,
            &si,
            &pi);

        CloseHandle(agentToken);

        if (!created) {
            Logger::instance().error("CreateProcessAsUserW failed for session " + std::to_string(sessionId) +
                                     " (err=" + std::to_string(GetLastError()) + ")");
            return false;
        }

        CloseHandle(pi.hThread);
        outProcessHandle = pi.hProcess;
        Logger::instance().info("Spawned SYSTEM agent PID=" + std::to_string(pi.dwProcessId) +
                                " in console session " + std::to_string(sessionId));
        return true;
    }

    static void terminateAgent(HANDLE& procHandle, DWORD sessionId) {
        if (!procHandle) return;

        // First ask agent to shut down gracefully via its named stop event
        if (sessionId != 0xFFFFFFFF) {
            std::wstring evtName = agentStopEventName(sessionId);
            HANDLE hEvt = OpenEventW(EVENT_MODIFY_STATE, FALSE, evtName.c_str());
            if (hEvt) {
                SetEvent(hEvt);
                CloseHandle(hEvt);
            }
        }

        if (WaitForSingleObject(procHandle, 2500) != WAIT_OBJECT_0) {
            TerminateProcess(procHandle, 0);
            WaitForSingleObject(procHandle, 1500);
        }
        CloseHandle(procHandle);
        procHandle = nullptr;
    }

    static void reportStatus(DWORD state, DWORD exitCode = NO_ERROR, DWORD waitHint = 0) {
        status_.dwServiceType = SERVICE_WIN32_OWN_PROCESS;
        status_.dwCurrentState = state;
        status_.dwWin32ExitCode = exitCode;
        status_.dwWaitHint = waitHint;
        if (state == SERVICE_RUNNING) {
            status_.dwControlsAccepted = SERVICE_ACCEPT_STOP | SERVICE_ACCEPT_SHUTDOWN | SERVICE_ACCEPT_SESSIONCHANGE;
        } else {
            status_.dwControlsAccepted = 0;
        }
        if (statusHandle_) {
            SetServiceStatus(statusHandle_, &status_);
        }
    }

    static DWORD WINAPI serviceCtrlHandler(DWORD control, DWORD eventType, LPVOID /*eventData*/, LPVOID /*context*/) {
        switch (control) {
            case SERVICE_CONTROL_STOP:
            case SERVICE_CONTROL_SHUTDOWN:
                reportStatus(SERVICE_STOP_PENDING, NO_ERROR, 4000);
                if (stopEvent_) SetEvent(stopEvent_);
                return NO_ERROR;

            case SERVICE_CONTROL_SESSIONCHANGE:
                Logger::instance().info("Service received SESSIONCHANGE eventType=" + std::to_string(eventType));
                if (sessionChangeEvent_) SetEvent(sessionChangeEvent_);
                return NO_ERROR;

            case SERVICE_CONTROL_INTERROGATE:
                return NO_ERROR;

            default:
                return ERROR_CALL_NOT_IMPLEMENTED;
        }
    }

    static void WINAPI serviceMain(DWORD /*argc*/, LPWSTR* /*argv*/) {
        statusHandle_ = RegisterServiceCtrlHandlerExW(kServiceName, serviceCtrlHandler, nullptr);
        if (!statusHandle_) return;

        reportStatus(SERVICE_START_PENDING, NO_ERROR, 3000);

        stopEvent_ = CreateEventW(nullptr, TRUE, FALSE, nullptr);
        sessionChangeEvent_ = CreateEventW(nullptr, FALSE, FALSE, nullptr);
        if (!stopEvent_ || !sessionChangeEvent_) {
            reportStatus(SERVICE_STOPPED, GetLastError());
            return;
        }

        reportStatus(SERVICE_RUNNING);
        Logger::instance().info("DynamicHelperRemoteService started in Session 0");

        HANDLE agentProcess = nullptr;
        DWORD agentSessionId = 0xFFFFFFFF;

        while (WaitForSingleObject(stopEvent_, 0) != WAIT_OBJECT_0) {
            const DWORD activeSession = WTSGetActiveConsoleSessionId();

            // If active console session changed, migrate the agent to the new session
            if (agentProcess != nullptr && activeSession != agentSessionId) {
                Logger::instance().info("Active console session changed: " + std::to_string(agentSessionId) +
                                        " -> " + std::to_string(activeSession));
                terminateAgent(agentProcess, agentSessionId);
                agentSessionId = 0xFFFFFFFF;
            }

            // Ensure an agent is running in the active console session (including pre-login Winlogon!)
            if (agentProcess == nullptr && activeSession != 0xFFFFFFFF) {
                if (launchAgentInSession(activeSession, agentProcess)) {
                    agentSessionId = activeSession;
                }
            }

            HANDLE waitHandles[3] = { stopEvent_, sessionChangeEvent_, agentProcess };
            DWORD waitCount = (agentProcess != nullptr) ? 3 : 2;
            DWORD waitResult = WaitForMultipleObjects(waitCount, waitHandles, FALSE, 2000);

            if (waitResult == WAIT_OBJECT_0) {
                break; // Service stop requested
            } else if (waitResult == WAIT_OBJECT_0 + 2 && agentProcess != nullptr) {
                DWORD exitCode = 0;
                GetExitCodeProcess(agentProcess, &exitCode);
                Logger::instance().warn("Console session agent exited unexpectedly (code=" +
                                        std::to_string(exitCode) + "); respawning in 1s");
                CloseHandle(agentProcess);
                agentProcess = nullptr;
                agentSessionId = 0xFFFFFFFF;
                WaitForSingleObject(stopEvent_, 1000);
            }
        }

        terminateAgent(agentProcess, agentSessionId);
        Logger::instance().info("DynamicHelperRemoteService stopped cleanly");

        if (stopEvent_) { CloseHandle(stopEvent_); stopEvent_ = nullptr; }
        if (sessionChangeEvent_) { CloseHandle(sessionChangeEvent_); sessionChangeEvent_ = nullptr; }
        reportStatus(SERVICE_STOPPED);
    }

    inline static SERVICE_STATUS_HANDLE statusHandle_ = nullptr;
    inline static SERVICE_STATUS status_{};
    inline static HANDLE stopEvent_ = nullptr;
    inline static HANDLE sessionChangeEvent_ = nullptr;
};

} // namespace dh

#endif // _WIN32
