#include <atomic>
#include <filesystem>
#include <iostream>
#include <string>

#include "Config.h"
#include "Logger.h"

#if defined(_WIN32)

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>

#include "InputInjector.h"
#include "NetworkClient.h"
#include "ServiceHost.h"
#include "TrayUI.h"

namespace {

std::atomic<bool> gConsoleStop{false};
HANDLE gConsoleStopEvent = nullptr;

BOOL WINAPI consoleCtrlHandler(DWORD ctrlType) {
    switch (ctrlType) {
        case CTRL_C_EVENT:
        case CTRL_BREAK_EVENT:
        case CTRL_CLOSE_EVENT:
        case CTRL_LOGOFF_EVENT:
        case CTRL_SHUTDOWN_EVENT:
            gConsoleStop.store(true, std::memory_order_relaxed);
            if (gConsoleStopEvent) SetEvent(gConsoleStopEvent);
            return TRUE;
        default:
            return FALSE;
    }
}

std::string sharedDataDir() {
    wchar_t buf[MAX_PATH]{};
    DWORD len = GetEnvironmentVariableW(L"ProgramData", buf, MAX_PATH);
    if (len > 0 && len < MAX_PATH) {
        return dh::wideToUtf8(std::wstring(buf, len)) + "\\DynamicHelperRemote";
    }
    return ".";
}

std::string defaultLogPath() {
    return sharedDataDir() + "\\remote.log";
}

std::string resolveConfigPath() {
    const std::string progDataCfg = sharedDataDir() + "\\config.json";
    if (std::filesystem::exists(progDataCfg)) {
        return progDataCfg;
    }
    auto exeDir = std::filesystem::path(dh::ServiceHost::getExecutablePath()).parent_path();
    auto besideExe = exeDir / "config.json";
    if (std::filesystem::exists(besideExe)) {
        // Mirror into ProgramData so Tray UI and Service share the same editable config
        std::error_code ec;
        std::filesystem::create_directories(sharedDataDir(), ec);
        std::filesystem::copy_file(besideExe, progDataCfg, std::filesystem::copy_options::skip_existing, ec);
        if (std::filesystem::exists(progDataCfg)) {
            return progDataCfg;
        }
        return besideExe.string();
    }
    return progDataCfg;
}

int runAgentLoop(DWORD sessionId, bool isConsoleMode) {
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);

    const std::string dataDir = sharedDataDir();
    const std::string cfgPath = resolveConfigPath();
    dh::AppConfig cfg = dh::loadConfigFromFile(cfgPath);

    dh::Logger::instance().configure(defaultLogPath(), isConsoleMode);
    dh::Logger::instance().info(
        std::string("Starting DynamicHelperRemote in ") +
        (isConsoleMode ? "console" : "SYSTEM agent") +
        " mode (session=" + std::to_string(sessionId) +
        ", UDP=" + std::to_string(cfg.udpDiscoveryPort) +
        ", TCP=" + std::to_string(cfg.tcpControlPort) +
        ", macHost=" + (cfg.macHost.empty() ? "<auto>" : cfg.macHost) + ")");

    HANDLE stopEvt = nullptr;
    if (isConsoleMode) {
        gConsoleStopEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
        stopEvt = gConsoleStopEvent;
        SetConsoleCtrlHandler(consoleCtrlHandler, TRUE);
    } else {
        std::wstring evtName = dh::ServiceHost::agentStopEventName(sessionId);
        stopEvt = CreateEventW(nullptr, TRUE, FALSE, evtName.c_str());
    }
    HANDLE reloadEvt = dh::ToastIPC::createCrossSessionEvent(dh::TrayUI::kReloadEventName);
    HANDLE shelfCmdEvt = dh::ToastIPC::createCrossSessionEvent(dh::ShelfStore::kShelfCmdEventName);
    // Pre-create Global\ notification events in SYSTEM context so non-admin TrayUI can OpenEventW them!
    HANDLE toastEvt = dh::ToastIPC::createCrossSessionEvent(dh::ToastIPC::kToastEventName);
    HANDLE shelfChangedEvt = dh::ToastIPC::createCrossSessionEvent(dh::ShelfStore::kShelfChangedEventName);

    dh::InputInjector injector(cfg, dataDir);
    injector.start();

    dh::NetworkClient client(cfg, injector, dataDir);
    if (!client.start()) {
        injector.stop();
        if (shelfCmdEvt) CloseHandle(shelfCmdEvt);
        if (reloadEvt) CloseHandle(reloadEvt);
        if (stopEvt) CloseHandle(stopEvt);
        return 1;
    }

    if (stopEvt) {
        while (true) {
            HANDLE handles[3]{};
            DWORD count = 0;
            handles[count++] = stopEvt;
            const DWORD reloadIdx = reloadEvt ? count : 99;
            if (reloadEvt) handles[count++] = reloadEvt;
            const DWORD shelfIdx = shelfCmdEvt ? count : 99;
            if (shelfCmdEvt) handles[count++] = shelfCmdEvt;

            DWORD res = WaitForMultipleObjects(count, handles, FALSE, INFINITE);
            if (res == WAIT_OBJECT_0) {
                break;
            }
            if (reloadEvt && res == WAIT_OBJECT_0 + reloadIdx) {
                dh::AppConfig updated = dh::loadConfigFromFile(resolveConfigPath());
                dh::Logger::instance().info(
                    "Reloaded config.json (macHost=" +
                    (updated.macHost.empty() ? "<auto>" : updated.macHost) +
                    ", preferPhysicalLan=" + (updated.preferPhysicalLan ? "true" : "false") +
                    ", swapCmdCtrl=" + (updated.swapCommandAndControl ? "true" : "false") + ")");
                injector.updateConfig(updated);
                client.updateConfig(updated);
            } else if (shelfCmdEvt && res == WAIT_OBJECT_0 + shelfIdx) {
                if (auto cmd = dh::ShelfStore::consumeCommand(dataDir)) {
                    client.handleShelfCommand(*cmd);
                }
            }
        }
    } else {
        while (!gConsoleStop.load(std::memory_order_relaxed)) {
            Sleep(250);
        }
    }

    dh::Logger::instance().info("Shutting down agent...");
    client.stop();
    injector.stop();

    if (shelfChangedEvt) CloseHandle(shelfChangedEvt);
    if (toastEvt) CloseHandle(toastEvt);
    if (shelfCmdEvt) CloseHandle(shelfCmdEvt);
    if (reloadEvt) CloseHandle(reloadEvt);
    if (stopEvt) {
        CloseHandle(stopEvt);
        if (isConsoleMode) gConsoleStopEvent = nullptr;
    }
    return 0;
}

void printUsage() {
    std::cout
        << "DynamicHelper Remote Control - Windows Client\n"
        << "Usage:\n"
        << "  DynamicHelperRemote.exe                Launch System Tray + Status/Settings UI\n"
        << "  DynamicHelperRemote.exe --tray         Launch System Tray + Status/Settings UI (--minimized to start hidden)\n"
        << "  DynamicHelperRemote.exe --install      Install & start LocalSystem Windows Service + Tray + Desktop shortcut (Admin)\n"
        << "  DynamicHelperRemote.exe --uninstall    Stop & remove Windows Service, shortcut, tray auto-start, and firewall rules (Admin)\n"
        << "  DynamicHelperRemote.exe --start-service Start installed Windows Service\n"
        << "  DynamicHelperRemote.exe --stop-service  Stop installed Windows Service\n"
        << "  DynamicHelperRemote.exe --create-shortcut Create Desktop shortcut (DynamicHelper Remote.lnk)\n"
        << "  DynamicHelperRemote.exe --status       Show service status and active console session\n"
        << "  DynamicHelperRemote.exe --console      Run agent interactively in console (current user desktop only)\n"
        << "  DynamicHelperRemote.exe --service      Internal entry point invoked by Windows SCM\n"
        << "  DynamicHelperRemote.exe --agent        Internal entry point spawned by service in console session\n";
}

} // namespace

int wmain(int argc, wchar_t* argv[]) {
    SetConsoleOutputCP(CP_UTF8);

    std::wstring mode = (argc >= 2) ? argv[1] : L"--tray";

    if (mode == L"--help" || mode == L"-h" || mode == L"/?") {
        printUsage();
        return 0;
    }
    if (mode == L"--tray") {
        bool startMinimized = false;
        for (int i = 2; i < argc; ++i) {
            if (std::wstring(argv[i]) == L"--minimized") {
                startMinimized = true;
            }
        }
        // Detach console window if double-clicked from Explorer or auto-started at login
        HWND consoleWnd = GetConsoleWindow();
        if (consoleWnd) {
            DWORD procList[2]{};
            if (GetConsoleProcessList(procList, 2) <= 1) {
                ShowWindow(consoleWnd, SW_HIDE);
            }
        }
        return dh::TrayUI::run(resolveConfigPath(), sharedDataDir(), defaultLogPath(), startMinimized);
    }
    if (mode == L"--install") {
        return dh::ServiceHost::installAndStartService();
    }
    if (mode == L"--uninstall") {
        return dh::ServiceHost::uninstallService();
    }
    if (mode == L"--start-service") {
        return dh::ServiceHost::startServiceIfStopped(false) ? 0 : 1;
    }
    if (mode == L"--stop-service") {
        return dh::ServiceHost::stopServiceIfRunning(false) ? 0 : 1;
    }
    if (mode == L"--create-shortcut") {
        return dh::ServiceHost::createDesktopShortcut(dh::ServiceHost::getExecutablePath(), false) ? 0 : 1;
    }
    if (mode == L"--status") {
        return dh::ServiceHost::printStatus();
    }
    if (mode == L"--service") {
        dh::Logger::instance().configure(defaultLogPath(), false);
        return dh::ServiceHost::runAsService();
    }
    if (mode == L"--agent") {
        DWORD sessionId = 0xFFFFFFFF;
        ProcessIdToSessionId(GetCurrentProcessId(), &sessionId);
        for (int i = 2; i + 1 < argc; ++i) {
            if (std::wstring(argv[i]) == L"--session") {
                try {
                    sessionId = static_cast<DWORD>(std::stoul(argv[i + 1]));
                } catch (...) {}
            }
        }
        return runAgentLoop(sessionId, false);
    }
    if (mode == L"--console") {
        DWORD sessionId = 0xFFFFFFFF;
        ProcessIdToSessionId(GetCurrentProcessId(), &sessionId);
        return runAgentLoop(sessionId, true);
    }

    printUsage();
    return 1;
}

#else

int main() {
    std::cout << "DynamicHelperRemote is a Windows (Win32) binary.\n"
              << "Build on Windows with CMake or build_msvc.bat, or run tests/test_protocol_keymap.cpp on macOS.\n";
    return 0;
}

#endif
