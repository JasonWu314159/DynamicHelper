#pragma once

#if defined(_WIN32)

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>

#include <atomic>
#include <chrono>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <functional>
#include <mutex>
#include <set>
#include <string>
#include <thread>
#include <vector>

#include "ClipboardSync.h"
#include "Config.h"
#include "DesktopHelper.h"
#include "Keymap.h"
#include "Logger.h"
#include "Protocol.h"
#include "ToastIPC.h"

namespace dh {

/// Dedicated windowless Win32 input-injection engine.
/// Automatically tracks active desktop switches (Default <-> Winlogon <-> UAC)
/// and cleanly releases all held keys/buttons on disconnect.
class InputInjector {
public:
    using ClipboardOutCallback = std::function<void(const std::string&)>;
    using ClipboardInCallback = std::function<void(const std::string&)>;
    using ClipboardHistoryCallback = std::function<void(const std::vector<std::string>&)>;
    using ClipboardFilesOutCallback = std::function<void(const std::vector<ValidatedLocalFile>&)>;
    using EdgeReturnCallback = std::function<void(ScreenEdge, double)>;
    using FileSessionCallback = std::function<void(const std::string&, int)>;
    using FileSessionClearCallback = std::function<void()>;
    using FileOfferCallback = std::function<void(const std::string&, const std::string&, const std::vector<FileManifestEntry>&, DWORD)>;
    using ShelfRemoveCallback = std::function<void(const std::string&)>;
    using ShelfClearCallback = std::function<void()>;
    using ControlStateCallback = std::function<void(bool, bool, ScreenEdge, double, double)>;

    explicit InputInjector(const AppConfig& config, std::string stateDir = "")
        : config_(config), stateDir_(std::move(stateDir)) {}

    ~InputInjector() { stop(); }

    InputInjector(const InputInjector&) = delete;
    InputInjector& operator=(const InputInjector&) = delete;

    void setClipboardOutCallback(ClipboardOutCallback cb) {
        std::lock_guard<std::mutex> lock(cbMutex_);
        clipboardOutCb_ = std::move(cb);
    }

    void setClipboardInCallback(ClipboardInCallback cb) {
        std::lock_guard<std::mutex> lock(cbMutex_);
        clipboardInCb_ = std::move(cb);
    }

    void setClipboardHistoryCallback(ClipboardHistoryCallback cb) {
        std::lock_guard<std::mutex> lock(cbMutex_);
        clipboardHistoryCb_ = std::move(cb);
    }

    void setClipboardFilesOutCallback(ClipboardFilesOutCallback cb) {
        std::lock_guard<std::mutex> lock(cbMutex_);
        clipboardFilesOutCb_ = std::move(cb);
    }

    void setEdgeReturnCallback(EdgeReturnCallback cb) {
        std::lock_guard<std::mutex> lock(cbMutex_);
        edgeReturnOutCb_ = std::move(cb);
    }

    void setFileSessionCallback(FileSessionCallback cb) {
        std::lock_guard<std::mutex> lock(cbMutex_);
        fileSessionCb_ = std::move(cb);
    }

    void setFileSessionClearCallback(FileSessionClearCallback cb) {
        std::lock_guard<std::mutex> lock(cbMutex_);
        fileSessionClearCb_ = std::move(cb);
    }

    void setFileOfferCallback(FileOfferCallback cb) {
        std::lock_guard<std::mutex> lock(cbMutex_);
        fileOfferCb_ = std::move(cb);
    }

    void setShelfRemoveCallback(ShelfRemoveCallback cb) {
        std::lock_guard<std::mutex> lock(cbMutex_);
        shelfRemoveCb_ = std::move(cb);
    }

    void setShelfClearCallback(ShelfClearCallback cb) {
        std::lock_guard<std::mutex> lock(cbMutex_);
        shelfClearCb_ = std::move(cb);
    }

    void setControlStateCallback(ControlStateCallback cb) {
        std::lock_guard<std::mutex> lock(cbMutex_);
        controlStateCb_ = std::move(cb);
    }

    void enqueueCompletedDownload(std::vector<std::wstring> paths, DWORD expectedClipboardSeq) {
        {
            std::lock_guard<std::mutex> lock(queueMutex_);
            pendingDownloads_.push_back(CompletedDownload{ std::move(paths), expectedClipboardSeq });
        }
        queueCv_.notify_one();
    }

    void updateConfig(const AppConfig& newConfig) {
        std::lock_guard<std::mutex> lock(queueMutex_);
        pendingConfig_ = newConfig;
        hasPendingConfig_ = true;
        queueCv_.notify_one();
    }

    void start() {
        if (running_.exchange(true)) return;
        worker_ = std::thread([this]() { workerLoop(); });
    }

    void stop() {
        if (!running_.exchange(false)) return;
        {
            std::lock_guard<std::mutex> lock(queueMutex_);
            queue_.clear();
            pendingReset_ = true;
        }
        queueCv_.notify_all();
        if (worker_.joinable()) {
            worker_.join();
        }
    }

    void enqueueMessage(RemoteInputMessage msg) {
        {
            std::lock_guard<std::mutex> lock(queueMutex_);
            // Bound queue size to prevent unbounded backlog during bursts
            if (queue_.size() >= 2048) {
                // Coalesce/drop stale pure mouse moves before dropping clicks/keys
                if (msg.kind == RemoteInputMessage::Kind::InputEvent &&
                    msg.eventType == MacEventType::MouseMoved) {
                    return;
                }
                queue_.pop_front();
            }
            queue_.push_back(std::move(msg));
        }
        queueCv_.notify_one();
    }

    void enqueueDisconnectReset() {
        {
            std::lock_guard<std::mutex> lock(queueMutex_);
            queue_.clear();
            pendingReset_ = true;
        }
        queueCv_.notify_one();
    }

    void setConnected(bool connected) {
        isConnected_.store(connected, std::memory_order_relaxed);
        if (!connected) {
            enqueueDisconnectReset();
        }
    }

private:
    void workerLoop() {
        // Attach immediately on startup (works on Winlogon before any user logs in!)
        desktop_.ensureAttachedToActiveInputDesktop(true);
        lastClipboardSeq_ = GetClipboardSequenceNumber();
        lastClipboardPollTick_ = GetTickCount64();

        while (running_.load(std::memory_order_relaxed)) {
            RemoteInputMessage msg;
            CompletedDownload completedDownload;
            bool hasMsg = false;
            bool hasDownload = false;
            bool shouldReset = false;
            bool applyNewConfig = false;
            AppConfig nextConfig;

            {
                std::unique_lock<std::mutex> lock(queueMutex_);
                queueCv_.wait_for(lock, std::chrono::milliseconds(100), [this]() {
                    return !running_.load(std::memory_order_relaxed) ||
                           !queue_.empty() ||
                           !pendingDownloads_.empty() ||
                           pendingReset_ ||
                           hasPendingConfig_;
                });
                if (hasPendingConfig_) {
                    nextConfig = pendingConfig_;
                    hasPendingConfig_ = false;
                    applyNewConfig = true;
                }
                if (pendingReset_) {
                    pendingReset_ = false;
                    shouldReset = true;
                } else if (!pendingDownloads_.empty()) {
                    completedDownload = std::move(pendingDownloads_.front());
                    pendingDownloads_.pop_front();
                    hasDownload = true;
                } else if (!queue_.empty()) {
                    msg = std::move(queue_.front());
                    queue_.pop_front();
                    hasMsg = true;
                }
            }

            if (applyNewConfig) {
                if (config_.swapCommandAndControl != nextConfig.swapCommandAndControl) {
                    releaseAllModifiers();
                }
                config_ = nextConfig;
            }

            if (shouldReset) {
                desktop_.ensureAttachedToActiveInputDesktop(true);
                releaseAllPressedInputs();
                accumX_ = 0.0;
                accumY_ = 0.0;
                accumScrollX_ = 0.0;
                accumScrollY_ = 0.0;
                edgeReturnEnabled_ = false;
                edgeReturnSide_ = ScreenEdge::None;
                edgePressure_ = 0.0;
                const bool wasCtrl = isControlling_;
                isControlling_ = false;
                fileSessionActive_ = false;
                notifyControlStateChanged();
                if (wasCtrl) {
                    ToastIPC::publishToast(stateDir_, ToastTone::Warning, "已中斷 Mac 遠端控制", "", 3000);
                }
                continue;
            }

            if (hasDownload) {
                desktop_.ensureAttachedToActiveInputDesktop(false);
                handleCompletedDownload(completedDownload);
                continue;
            }

            if (hasMsg) {
                desktop_.ensureAttachedToActiveInputDesktop(false);
                if (msg.kind == RemoteInputMessage::Kind::ReleaseAll) {
                    releaseAllPressedInputs();
                    accumX_ = 0.0;
                    accumY_ = 0.0;
                    accumScrollX_ = 0.0;
                    accumScrollY_ = 0.0;
                    edgePressure_ = 0.0;
                    const bool wasCtrl = isControlling_;
                    isControlling_ = false;
                    if (fileSessionVersion_ < 2) {
                        fileSessionActive_ = false;
                    }
                    notifyFileSessionCleared();
                    notifyControlStateChanged();
                    if (wasCtrl) {
                        ToastIPC::publishToast(stateDir_, ToastTone::Info, "已交回 Mac 控制", "", 2800);
                    }
                } else if (msg.kind == RemoteInputMessage::Kind::ClipboardSync) {
                    handleIncomingClipboard(msg.clipboardText);
                } else if (msg.kind == RemoteInputMessage::Kind::ClipboardHistory) {
                    ClipboardHistoryCallback cb;
                    {
                        std::lock_guard<std::mutex> lock(cbMutex_);
                        cb = clipboardHistoryCb_;
                    }
                    if (cb) cb(msg.clipboardHistoryItems);
                } else if (msg.kind == RemoteInputMessage::Kind::ShelfRemove) {
                    ShelfRemoveCallback cb;
                    {
                        std::lock_guard<std::mutex> lock(cbMutex_);
                        cb = shelfRemoveCb_;
                    }
                    if (cb) cb(msg.shelfFileName);
                } else if (msg.kind == RemoteInputMessage::Kind::ShelfClear) {
                    ShelfClearCallback cb;
                    {
                        std::lock_guard<std::mutex> lock(cbMutex_);
                        cb = shelfClearCb_;
                    }
                    if (cb) cb();
                } else if (msg.kind == RemoteInputMessage::Kind::EdgeEnter) {
                    markControlStartedIfNeeded();
                    handleEdgeEnter(msg);
                    notifyControlStateChanged();
                } else if (msg.kind == RemoteInputMessage::Kind::BoundaryConfig) {
                    handleBoundaryConfig(msg);
                    notifyControlStateChanged();
                } else if (msg.kind == RemoteInputMessage::Kind::FileSession) {
                    fileSessionActive_ = true;
                    fileSessionVersion_ = msg.fileSessionVersion;
                    // Refresh baseline seq so historical Windows clipboard files are never auto-uploaded on connect
                    lastClipboardSeq_ = GetClipboardSequenceNumber();
                    notifyFileSessionStarted(msg.fileSessionToken, msg.fileSessionVersion);
                    notifyControlStateChanged();
                } else if (msg.kind == RemoteInputMessage::Kind::FileOffer) {
                    const DWORD clipSeq = GetClipboardSequenceNumber();
                    notifyFileOffer(msg.fileOfferId, msg.fileOfferTarget, msg.fileOfferFiles, clipSeq);
                } else {
                    markControlStartedIfNeeded();
                    handleInputEvent(msg);
                }
            }

            // Fast periodic clipboard & desktop maintenance (every 100ms even while moving mouse so Ctrl+C uploads immediately!)
            if (running_.load(std::memory_order_relaxed) && isConnected_.load(std::memory_order_relaxed)) {
                const ULONGLONG nowTick = GetTickCount64();
                if (!hasMsg || (nowTick - lastClipboardPollTick_ >= 100)) {
                    lastClipboardPollTick_ = nowTick;
                    desktop_.ensureAttachedToActiveInputDesktop(false);
                    pollOutboundClipboardIfNeeded();
                }
            }
        }

        // Final safety release before thread exits
        desktop_.ensureAttachedToActiveInputDesktop(true);
        releaseAllPressedInputs();
    }

    struct CompletedDownload {
        std::vector<std::wstring> paths;
        DWORD expectedClipboardSeq = 0;
    };

    void markControlStartedIfNeeded() {
        if (isControlling_) return;
        isControlling_ = true;
        // Refresh baseline so historical clipboard contents are never pushed on session enter
        lastClipboardSeq_ = GetClipboardSequenceNumber();
        notifyControlStateChanged();
        ToastIPC::publishToast(stateDir_, ToastTone::Info, "正在被 Mac 遠端控制", "可按 ⌥⌘Esc 或移至邊緣返回", 3500);
    }

    void notifyControlStateChanged() {
        ControlStateCallback cb;
        {
            std::lock_guard<std::mutex> lock(cbMutex_);
            cb = controlStateCb_;
        }
        if (cb) {
            cb(isControlling_, edgeReturnEnabled_, edgeReturnSide_, edgeMinPos_, edgeMaxPos_);
        }
    }

    void notifyFileSessionStarted(const std::string& token, int version) {
        FileSessionCallback cb;
        {
            std::lock_guard<std::mutex> lock(cbMutex_);
            cb = fileSessionCb_;
        }
        if (cb) cb(token, version);
    }

    void notifyFileSessionCleared() {
        FileSessionClearCallback cb;
        {
            std::lock_guard<std::mutex> lock(cbMutex_);
            cb = fileSessionClearCb_;
        }
        if (cb) cb();
    }

    void notifyFileOffer(const std::string& offerId, const std::string& target,
                         const std::vector<FileManifestEntry>& files, DWORD clipSeq) {
        FileOfferCallback cb;
        {
            std::lock_guard<std::mutex> lock(cbMutex_);
            cb = fileOfferCb_;
        }
        if (cb) cb(offerId, target, files, clipSeq);
    }

    void handleCompletedDownload(const CompletedDownload& dl) {
        if (dl.paths.empty()) return;
        const size_t count = dl.paths.size();
        const std::string firstName = wideToUtf8(std::filesystem::path(dl.paths[0]).filename().wstring());
        const std::string summary = (count == 1) ? firstName : (firstName + " 等 " + std::to_string(count) + " 個檔案");

        if (!desktop_.isDefaultDesktop()) {
            ToastIPC::publishToast(stateDir_, ToastTone::Success,
                                   "已接收 " + std::to_string(count) + " 個檔案",
                                   "已儲存於 ReceivedFiles（安全桌面不寫入剪貼簿）", 4000);
            return;
        }

        if (ClipboardSync::writeFileList(dl.paths, dl.expectedClipboardSeq)) {
            // Suppress echo so received files are never uploaded back to Mac
            lastClipboardSeq_ = GetClipboardSequenceNumber();
            ToastIPC::publishToast(stateDir_, ToastTone::Success,
                                   "已接收 " + std::to_string(count) + " 個檔案（可按 Ctrl+V 貼上）",
                                   summary, 4000);
        } else {
            ToastIPC::publishToast(stateDir_, ToastTone::Success,
                                   "已接收 " + std::to_string(count) + " 個檔案",
                                   "已保留檔案，未覆蓋較新的剪貼簿內容", 4000);
        }
    }

    void handleIncomingClipboard(const std::string& text) {
        if (text.empty()) return;
        ClipboardInCallback inCb;
        {
            std::lock_guard<std::mutex> lock(cbMutex_);
            inCb = clipboardInCb_;
        }
        if (inCb) inCb(text);

        if (!config_.syncClipboardToWindows) return;
        if (desktop_.isSecureDesktop()) {
            // Never touch clipboard while on Winlogon / Lock Screen
            return;
        }
        if (ClipboardSync::writeUtf8Text(text)) {
            lastClipboardText_ = text;
            lastClipboardSeq_ = GetClipboardSequenceNumber();
            ToastIPC::publishToast(stateDir_, ToastTone::Clipboard, "已同步剪貼簿", "已接收來自 Mac 的文字內容", 3200);
        }
    }

    void pollOutboundClipboardIfNeeded() {
        if (!desktop_.isDefaultDesktop()) return;

        const DWORD seq = GetClipboardSequenceNumber();
        if (seq == lastClipboardSeq_) return;
        lastClipboardSeq_ = seq;

        // Priority 1: CF_HDROP file clipboard (never send text paths if clipboard holds files!)
        if (ClipboardSync::hasFileList()) {
            if (!fileSessionActive_) {
                return;
            }
            if (fileSessionVersion_ < 2 && !isControlling_) {
                return;
            }
            auto paths = ClipboardSync::readFileList();
            if (!paths.has_value()) return;
            auto validated = ClipboardSync::validateLocalUploadFiles(*paths);
            if (!validated.has_value()) {
                ToastIPC::publishToast(stateDir_, ToastTone::Warning,
                                       "無法同步所選項目", "支援檔案與資料夾（≤ 1024 檔 / 2 GiB，不含捷徑）", 3800);
                return;
            }
            ClipboardFilesOutCallback cb;
            {
                std::lock_guard<std::mutex> lock(cbMutex_);
                cb = clipboardFilesOutCb_;
            }
            if (cb) {
                cb(*validated);
            }
            return;
        }

        // Priority 2: Plain text clipboard
        if (!config_.syncClipboardToMac) return;
        auto text = ClipboardSync::readUtf8Text();
        if (!text.has_value() || text->empty() || *text == lastClipboardText_) {
            return;
        }
        lastClipboardText_ = *text;

        ClipboardOutCallback cb;
        {
            std::lock_guard<std::mutex> lock(cbMutex_);
            cb = clipboardOutCb_;
        }
        if (cb) {
            cb(*text);
            ToastIPC::publishToast(stateDir_, ToastTone::Clipboard, "已同步剪貼簿至 Mac", "", 3000);
        }
    }

    void handleInputEvent(const RemoteInputMessage& msg) {
        switch (msg.eventType) {
            case MacEventType::MouseMoved: {
                const bool canReturn = !leftButtonDown_ && !rightButtonDown_ && !middleButtonDown_ &&
                                       !xButton1Down_ && !xButton2Down_ && pressedModifiers_.empty();
                injectMouseMove(msg.deltaX, msg.deltaY, canReturn);
                break;
            }
            case MacEventType::LeftMouseDragged:
            case MacEventType::RightMouseDragged:
            case MacEventType::OtherMouseDragged:
                injectMouseMove(msg.deltaX, msg.deltaY, false);
                break;

            case MacEventType::LeftMouseDown:
                injectMouseMove(msg.deltaX, msg.deltaY);
                injectMouseButton(MOUSEEVENTF_LEFTDOWN);
                leftButtonDown_ = true;
                break;

            case MacEventType::LeftMouseUp:
                injectMouseMove(msg.deltaX, msg.deltaY);
                injectMouseButton(MOUSEEVENTF_LEFTUP);
                leftButtonDown_ = false;
                break;

            case MacEventType::RightMouseDown:
                injectMouseMove(msg.deltaX, msg.deltaY);
                injectMouseButton(MOUSEEVENTF_RIGHTDOWN);
                rightButtonDown_ = true;
                break;

            case MacEventType::RightMouseUp:
                injectMouseMove(msg.deltaX, msg.deltaY);
                injectMouseButton(MOUSEEVENTF_RIGHTUP);
                rightButtonDown_ = false;
                break;

            case MacEventType::OtherMouseDown:
                injectMouseMove(msg.deltaX, msg.deltaY);
                if (msg.buttonNumber == 3) {
                    injectMouseButton(MOUSEEVENTF_XDOWN, XBUTTON1);
                    xButton1Down_ = true;
                } else if (msg.buttonNumber == 4) {
                    injectMouseButton(MOUSEEVENTF_XDOWN, XBUTTON2);
                    xButton2Down_ = true;
                } else {
                    injectMouseButton(MOUSEEVENTF_MIDDLEDOWN);
                    middleButtonDown_ = true;
                }
                break;

            case MacEventType::OtherMouseUp:
                injectMouseMove(msg.deltaX, msg.deltaY);
                if (msg.buttonNumber == 3) {
                    injectMouseButton(MOUSEEVENTF_XUP, XBUTTON1);
                    xButton1Down_ = false;
                } else if (msg.buttonNumber == 4) {
                    injectMouseButton(MOUSEEVENTF_XUP, XBUTTON2);
                    xButton2Down_ = false;
                } else {
                    injectMouseButton(MOUSEEVENTF_MIDDLEUP);
                    middleButtonDown_ = false;
                }
                break;

            case MacEventType::ScrollWheel:
                injectMouseMove(msg.deltaX, msg.deltaY);
                injectScrollWheel(msg.scrollDeltaX, msg.scrollDeltaY, msg.scrollContinuous);
                break;

            case MacEventType::KeyDown:
                handleKeyEvent(msg, true);
                break;

            case MacEventType::KeyUp:
                handleKeyEvent(msg, false);
                break;

            case MacEventType::FlagsChanged:
                handleFlagsChanged(msg);
                break;
        }
    }

    void handleKeyEvent(const RemoteInputMessage& msg, bool isDown) {
        uint16_t hidUsage = msg.hidUsage;
        if (hidUsage == 0) {
            hidUsage = keymap::hidUsageFromMacKeyCode(msg.macKeyCode);
        }
        if (hidUsage == 0) return;

        // Special case: Ctrl + Alt + Forward Delete (0x4C) triggers Windows SAS (Ctrl+Alt+Del)
        if (isDown && config_.enableCtrlAltDelSAS && hidUsage == 0x4C && isCtrlHeld() && isAltHeld()) {
            releaseAllPressedInputs();
            DesktopAttacher::triggerWindowsSAS();
            return;
        }

        auto mapping = keymap::winKeyFromHidUsage(hidUsage, config_.swapCommandAndControl);
        if (!mapping.has_value()) return;

        injectKeyboard(*mapping, isDown);
        if (isDown) {
            pressedKeys_.insert(hidUsage);
        } else {
            pressedKeys_.erase(hidUsage);
        }
    }

    void handleFlagsChanged(const RemoteInputMessage& msg) {
        // Caps Lock (macKeyCode 57 / HID 0x39) toggles on flagsChanged
        if (msg.macKeyCode == 57) {
            if (auto mapping = keymap::winKeyFromHidUsage(0x39, false)) {
                injectKeyboard(*mapping, true);
                injectKeyboard(*mapping, false);
            }
            return;
        }

        const uint16_t hidUsage = keymap::hidUsageFromMacKeyCode(msg.macKeyCode);

        // Prefer explicit modifierPressed state sent by upgraded macOS DynamicHelper
        if (msg.modifierPressed.has_value()) {
            if (hidUsage != 0 && keymap::isModifierHidUsage(hidUsage)) {
                if (auto mapping = keymap::winKeyFromHidUsage(hidUsage, config_.swapCommandAndControl)) {
                    if (*msg.modifierPressed) {
                        if (!pressedModifiers_.count(hidUsage)) {
                            injectKeyboard(*mapping, true);
                            pressedModifiers_.insert(hidUsage);
                        }
                    } else {
                        if (pressedModifiers_.count(hidUsage)) {
                            injectKeyboard(*mapping, false);
                            pressedModifiers_.erase(hidUsage);
                        }
                    }
                }
            }
            if (msg.modifiersUsage.empty() && !*msg.modifierPressed) {
                releaseAllModifiers();
            }
            return;
        }

        // Backwards-compatible fallback for older macOS payloads without modifierPressed
        if (msg.modifiersUsage.empty()) {
            if (hidUsage != 0 && pressedModifiers_.count(hidUsage)) {
                if (auto mapping = keymap::winKeyFromHidUsage(hidUsage, config_.swapCommandAndControl)) {
                    injectKeyboard(*mapping, false);
                }
                pressedModifiers_.erase(hidUsage);
            }
            releaseAllModifiers();
            return;
        }

        if (hidUsage == 0 || !keymap::isModifierHidUsage(hidUsage)) return;

        auto mapping = keymap::winKeyFromHidUsage(hidUsage, config_.swapCommandAndControl);
        if (!mapping.has_value()) return;

        if (pressedModifiers_.count(hidUsage)) {
            injectKeyboard(*mapping, false);
            pressedModifiers_.erase(hidUsage);
        } else {
            injectKeyboard(*mapping, true);
            pressedModifiers_.insert(hidUsage);
        }
    }

    bool isCtrlHeld() const {
        const uint16_t leftCtrl = config_.swapCommandAndControl ? 0xE3 : 0xE0;
        const uint16_t rightCtrl = config_.swapCommandAndControl ? 0xE7 : 0xE4;
        return pressedModifiers_.count(leftCtrl) > 0 || pressedModifiers_.count(rightCtrl) > 0;
    }

    bool isAltHeld() const {
        return pressedModifiers_.count(0xE2) > 0 || pressedModifiers_.count(0xE6) > 0;
    }

    static BOOL CALLBACK collectMonitorRectProc(HMONITOR, HDC, LPRECT rc, LPARAM lParam) {
        if (rc && lParam) {
            auto* rects = reinterpret_cast<std::vector<RECT>*>(lParam);
            rects->push_back(*rc);
        }
        return TRUE;
    }

    static RECT findOuterEdgeMonitorRect(ScreenEdge edge) {
        std::vector<RECT> rects;
        EnumDisplayMonitors(nullptr, nullptr, collectMonitorRectProc, reinterpret_cast<LPARAM>(&rects));

        if (rects.empty()) {
            int vx = GetSystemMetrics(SM_XVIRTUALSCREEN);
            int vy = GetSystemMetrics(SM_YVIRTUALSCREEN);
            int vw = GetSystemMetrics(SM_CXVIRTUALSCREEN);
            int vh = GetSystemMetrics(SM_CYVIRTUALSCREEN);
            if (vw <= 0 || vh <= 0) {
                vx = 0;
                vy = 0;
                vw = GetSystemMetrics(SM_CXSCREEN);
                vh = GetSystemMetrics(SM_CYSCREEN);
            }
            return RECT{ vx, vy, vx + vw, vy + vh };
        }

        RECT best = rects.front();
        for (const auto& rc : rects) {
            switch (edge) {
                case ScreenEdge::Left:
                    if (rc.left < best.left) best = rc;
                    break;
                case ScreenEdge::Right:
                    if (rc.right > best.right) best = rc;
                    break;
                case ScreenEdge::Top:
                    if (rc.top < best.top) best = rc;
                    break;
                case ScreenEdge::Bottom:
                    if (rc.bottom > best.bottom) best = rc;
                    break;
                default:
                    break;
            }
        }
        return best;
    }

    void handleBoundaryConfig(const RemoteInputMessage& msg) {
        edgeReturnEnabled_ = msg.boundaryEnabled && (msg.returnEdge != ScreenEdge::None);
        edgeReturnSide_ = msg.returnEdge;
        edgeMinPos_ = msg.edgeMinPos;
        edgeMaxPos_ = msg.edgeMaxPos;
        edgePressure_ = 0.0;
    }

    void handleEdgeEnter(const RemoteInputMessage& msg) {
        const auto now = std::chrono::steady_clock::now();
        edgeReturnEnabled_ = (msg.returnEdge != ScreenEdge::None);
        edgeReturnSide_ = msg.returnEdge;
        edgeMinPos_ = msg.edgeMinPos;
        edgeMaxPos_ = msg.edgeMaxPos;
        edgePressure_ = 0.0;
        edgeCooldownUntil_ = now + std::chrono::milliseconds(350);
        accumX_ = 0.0;
        accumY_ = 0.0;

        RECT rc = findOuterEdgeMonitorRect(msg.edge);
        const int width = static_cast<int>(rc.right - rc.left);
        const int height = static_cast<int>(rc.bottom - rc.top);
        if (width <= 1 || height <= 1) return;

        const double pos = protocol::clampUnit(msg.edgePosition);
        constexpr int kInset = 6;
        int targetX = static_cast<int>(rc.left) + width / 2;
        int targetY = static_cast<int>(rc.top) + height / 2;

        switch (msg.edge) {
            case ScreenEdge::Left:
                targetX = static_cast<int>(rc.left) + (width > kInset * 2 ? kInset : 1);
                targetY = static_cast<int>(rc.top) + static_cast<int>(std::llround(pos * static_cast<double>(height - 1)));
                break;
            case ScreenEdge::Right:
                targetX = static_cast<int>(rc.right) - 1 - (width > kInset * 2 ? kInset : 1);
                targetY = static_cast<int>(rc.top) + static_cast<int>(std::llround(pos * static_cast<double>(height - 1)));
                break;
            case ScreenEdge::Top:
                targetX = static_cast<int>(rc.left) + static_cast<int>(std::llround(pos * static_cast<double>(width - 1)));
                targetY = static_cast<int>(rc.top) + (height > kInset * 2 ? kInset : 1);
                break;
            case ScreenEdge::Bottom:
                targetX = static_cast<int>(rc.left) + static_cast<int>(std::llround(pos * static_cast<double>(width - 1)));
                targetY = static_cast<int>(rc.bottom) - 1 - (height > kInset * 2 ? kInset : 1);
                break;
            default:
                return;
        }

        if (!SetCursorPos(targetX, targetY)) {
            desktop_.ensureAttachedToActiveInputDesktop(true);
            SetCursorPos(targetX, targetY);
        }
    }

    void checkWindowsEdgeReturn(double rawDx, double rawDy) {
        if (!edgeReturnEnabled_ || edgeReturnSide_ == ScreenEdge::None) return;

        const auto now = std::chrono::steady_clock::now();
        if (now < edgeCooldownUntil_) {
            edgePressure_ = 0.0;
            return;
        }

        double outwardDelta = 0.0;
        switch (edgeReturnSide_) {
            case ScreenEdge::Left:   outwardDelta = -rawDx; break;
            case ScreenEdge::Right:  outwardDelta =  rawDx; break;
            case ScreenEdge::Top:    outwardDelta = -rawDy; break;
            case ScreenEdge::Bottom: outwardDelta =  rawDy; break;
            default: return;
        }

        if (outwardDelta <= 0.0) {
            edgePressure_ = 0.0;
            return;
        }

        POINT pt{};
        if (!GetCursorPos(&pt)) {
            return;
        }

        HMONITOR mon = MonitorFromPoint(pt, MONITOR_DEFAULTTONEAREST);
        MONITORINFO mi{};
        mi.cbSize = sizeof(mi);
        if (!mon || !GetMonitorInfoW(mon, &mi)) {
            return;
        }

        const RECT& rc = mi.rcMonitor;
        constexpr LONG kMargin = 2;
        constexpr LONG kProbeOutside = 8;
        bool atOuterEdge = false;
        double pos = 0.5;

        switch (edgeReturnSide_) {
            case ScreenEdge::Left:
                if (pt.x <= rc.left + kMargin) {
                    POINT outside{ pt.x - kProbeOutside, pt.y };
                    atOuterEdge = (MonitorFromPoint(outside, MONITOR_DEFAULTTONULL) == nullptr);
                    pos = static_cast<double>(pt.y - rc.top) / static_cast<double>((rc.bottom - rc.top > 1) ? (rc.bottom - rc.top - 1) : 1);
                }
                break;
            case ScreenEdge::Right:
                if (pt.x >= rc.right - 1 - kMargin) {
                    POINT outside{ pt.x + kProbeOutside, pt.y };
                    atOuterEdge = (MonitorFromPoint(outside, MONITOR_DEFAULTTONULL) == nullptr);
                    pos = static_cast<double>(pt.y - rc.top) / static_cast<double>((rc.bottom - rc.top > 1) ? (rc.bottom - rc.top - 1) : 1);
                }
                break;
            case ScreenEdge::Top:
                if (pt.y <= rc.top + kMargin) {
                    POINT outside{ pt.x, pt.y - kProbeOutside };
                    atOuterEdge = (MonitorFromPoint(outside, MONITOR_DEFAULTTONULL) == nullptr);
                    pos = static_cast<double>(pt.x - rc.left) / static_cast<double>((rc.right - rc.left > 1) ? (rc.right - rc.left - 1) : 1);
                }
                break;
            case ScreenEdge::Bottom:
                if (pt.y >= rc.bottom - 1 - kMargin) {
                    POINT outside{ pt.x, pt.y + kProbeOutside };
                    atOuterEdge = (MonitorFromPoint(outside, MONITOR_DEFAULTTONULL) == nullptr);
                    pos = static_cast<double>(pt.x - rc.left) / static_cast<double>((rc.right - rc.left > 1) ? (rc.right - rc.left - 1) : 1);
                }
                break;
            default:
                return;
        }

        pos = protocol::clampUnit(pos);
        if (!atOuterEdge || pos < edgeMinPos_ || pos > edgeMaxPos_) {
            edgePressure_ = 0.0;
            return;
        }

        if (now - lastEdgePressureTime_ > std::chrono::milliseconds(250)) {
            edgePressure_ = 0.0;
        }
        lastEdgePressureTime_ = now;
        edgePressure_ += outwardDelta;

        if (edgePressure_ < 22.0) {
            return;
        }

        edgePressure_ = 0.0;
        edgeCooldownUntil_ = now + std::chrono::milliseconds(600);
        releaseAllPressedInputs();
        accumX_ = 0.0;
        accumY_ = 0.0;

        EdgeReturnCallback cb;
        {
            std::lock_guard<std::mutex> lock(cbMutex_);
            cb = edgeReturnOutCb_;
        }
        if (cb) {
            cb(edgeReturnSide_, pos);
        }
    }

    void injectMouseMove(double rawDx, double rawDy, bool allowEdgeReturn = false) {
        accumX_ += rawDx * config_.mouseSensitivity;
        accumY_ += rawDy * config_.mouseSensitivity;
        const LONG dx = static_cast<LONG>(std::trunc(accumX_));
        const LONG dy = static_cast<LONG>(std::trunc(accumY_));
        if (dx != 0 || dy != 0) {
            accumX_ -= static_cast<double>(dx);
            accumY_ -= static_cast<double>(dy);

            INPUT input{};
            input.type = INPUT_MOUSE;
            input.mi.dx = dx;
            input.mi.dy = dy;
            input.mi.dwFlags = MOUSEEVENTF_MOVE;
            sendInputWithDesktopRetry(input);
        }

        if (allowEdgeReturn) {
            checkWindowsEdgeReturn(rawDx, rawDy);
        }
    }

    void injectMouseButton(DWORD buttonFlag, DWORD mouseData = 0) {
        INPUT input{};
        input.type = INPUT_MOUSE;
        input.mi.dwFlags = buttonFlag;
        input.mi.mouseData = mouseData;
        sendInputWithDesktopRetry(input);
    }

    void injectScrollWheel(double scrollDeltaX, double scrollDeltaY, bool continuous) {
        const double sign = config_.invertScroll ? -1.0 : 1.0;
        // Continuous trackpad deltas are in pixels (~1..30); discrete mouse notches are ~1..3
        const double scale = (continuous ? 12.0 : 120.0) * config_.scrollSensitivity * sign;

        if (scrollDeltaY != 0.0) {
            accumScrollY_ += scrollDeltaY * scale;
            const LONG wheelY = static_cast<LONG>(std::trunc(accumScrollY_));
            if (wheelY != 0) {
                accumScrollY_ -= static_cast<double>(wheelY);
                INPUT input{};
                input.type = INPUT_MOUSE;
                input.mi.dwFlags = MOUSEEVENTF_WHEEL;
                input.mi.mouseData = static_cast<DWORD>(wheelY);
                sendInputWithDesktopRetry(input);
            }
        }

        if (scrollDeltaX != 0.0) {
            // Note: Windows MOUSEEVENTF_HWHEEL positive = scroll right, opposite of macOS axis2 positive = left
            accumScrollX_ += (-scrollDeltaX) * scale;
            const LONG wheelX = static_cast<LONG>(std::trunc(accumScrollX_));
            if (wheelX != 0) {
                accumScrollX_ -= static_cast<double>(wheelX);
                INPUT input{};
                input.type = INPUT_MOUSE;
                input.mi.dwFlags = MOUSEEVENTF_HWHEEL;
                input.mi.mouseData = static_cast<DWORD>(wheelX);
                sendInputWithDesktopRetry(input);
            }
        }
    }

    void injectKeyboard(const WinKeyMapping& mapping, bool isDown) {
        INPUT input{};
        input.type = INPUT_KEYBOARD;
        if (mapping.scanCode != 0) {
            input.ki.wScan = mapping.scanCode;
            input.ki.dwFlags = KEYEVENTF_SCANCODE;
            if (mapping.extended) {
                input.ki.dwFlags |= KEYEVENTF_EXTENDEDKEY;
            }
        } else {
            input.ki.wVk = mapping.vkFallback;
        }
        if (!isDown) {
            input.ki.dwFlags |= KEYEVENTF_KEYUP;
        }
        sendInputWithDesktopRetry(input);
    }

    void sendInputWithDesktopRetry(INPUT& input) {
        if (SendInput(1, &input, sizeof(INPUT)) == 1) {
            return;
        }
        // If SendInput fails (typically right as Windows switches Default <-> Winlogon),
        // force-reattach to the active input desktop and retry once.
        desktop_.ensureAttachedToActiveInputDesktop(true);
        SendInput(1, &input, sizeof(INPUT));
    }

    void releaseAllModifiers() {
        for (uint16_t modUsage : pressedModifiers_) {
            if (auto mapping = keymap::winKeyFromHidUsage(modUsage, config_.swapCommandAndControl)) {
                injectKeyboard(*mapping, false);
            }
        }
        pressedModifiers_.clear();
    }

    void releaseAllPressedInputs() {
        for (uint16_t keyUsage : pressedKeys_) {
            if (auto mapping = keymap::winKeyFromHidUsage(keyUsage, config_.swapCommandAndControl)) {
                injectKeyboard(*mapping, false);
            }
        }
        pressedKeys_.clear();
        releaseAllModifiers();

        if (leftButtonDown_) {
            injectMouseButton(MOUSEEVENTF_LEFTUP);
            leftButtonDown_ = false;
        }
        if (rightButtonDown_) {
            injectMouseButton(MOUSEEVENTF_RIGHTUP);
            rightButtonDown_ = false;
        }
        if (middleButtonDown_) {
            injectMouseButton(MOUSEEVENTF_MIDDLEUP);
            middleButtonDown_ = false;
        }
        if (xButton1Down_) {
            injectMouseButton(MOUSEEVENTF_XUP, XBUTTON1);
            xButton1Down_ = false;
        }
        if (xButton2Down_) {
            injectMouseButton(MOUSEEVENTF_XUP, XBUTTON2);
            xButton2Down_ = false;
        }
    }

    AppConfig config_;
    std::string stateDir_;
    DesktopAttacher desktop_;

    std::atomic<bool> running_{false};
    std::atomic<bool> isConnected_{false};
    std::thread worker_;

    std::mutex queueMutex_;
    std::condition_variable queueCv_;
    std::deque<RemoteInputMessage> queue_;
    std::deque<CompletedDownload> pendingDownloads_;
    bool pendingReset_ = false;
    AppConfig pendingConfig_;
    bool hasPendingConfig_ = false;

    std::mutex cbMutex_;
    ClipboardOutCallback clipboardOutCb_;
    ClipboardInCallback clipboardInCb_;
    ClipboardHistoryCallback clipboardHistoryCb_;
    ClipboardFilesOutCallback clipboardFilesOutCb_;
    EdgeReturnCallback edgeReturnOutCb_;
    FileSessionCallback fileSessionCb_;
    FileSessionClearCallback fileSessionClearCb_;
    FileOfferCallback fileOfferCb_;
    ShelfRemoveCallback shelfRemoveCb_;
    ShelfClearCallback shelfClearCb_;
    ControlStateCallback controlStateCb_;

    // Accessed strictly on worker_
    bool isControlling_ = false;
    bool fileSessionActive_ = false;
    int fileSessionVersion_ = 2;
    ULONGLONG lastClipboardPollTick_ = 0;
    bool edgeReturnEnabled_ = false;
    ScreenEdge edgeReturnSide_ = ScreenEdge::None;
    double edgeMinPos_ = 0.0;
    double edgeMaxPos_ = 1.0;
    double edgePressure_ = 0.0;
    std::chrono::steady_clock::time_point lastEdgePressureTime_{};
    std::chrono::steady_clock::time_point edgeCooldownUntil_{};
    std::set<uint16_t> pressedKeys_;
    std::set<uint16_t> pressedModifiers_;
    bool leftButtonDown_ = false;
    bool rightButtonDown_ = false;
    bool middleButtonDown_ = false;
    bool xButton1Down_ = false;
    bool xButton2Down_ = false;
    double accumX_ = 0.0;
    double accumY_ = 0.0;
    double accumScrollX_ = 0.0;
    double accumScrollY_ = 0.0;
    DWORD lastClipboardSeq_ = 0;
    std::string lastClipboardText_;
};

} // namespace dh

#endif // _WIN32
