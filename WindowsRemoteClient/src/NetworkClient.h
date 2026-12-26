#pragma once

#if defined(_WIN32)

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#include <mstcpip.h>
#include <windows.h>

#include <atomic>
#include <chrono>
#include <condition_variable>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#include "Config.h"
#include "FileTransferClient.h"
#include "InputInjector.h"
#include "LanHelper.h"
#include "Logger.h"
#include "Protocol.h"
#include "ToastIPC.h"

namespace dh {

class NetworkClient {
public:
    NetworkClient(const AppConfig& config, InputInjector& injector, const std::string& stateDir)
        : config_(config), injector_(injector), stateDir_(stateDir), fileTransfer_(stateDir) {
        loadLastMacIP();
    }

    ~NetworkClient() { stop(); }

    NetworkClient(const NetworkClient&) = delete;
    NetworkClient& operator=(const NetworkClient&) = delete;

    void updateConfig(const AppConfig& newConfig) {
        bool targetChanged = false;
        {
            std::lock_guard<std::mutex> lock(cfgMutex_);
            targetChanged = (config_.macHost != newConfig.macHost) ||
                            (config_.tcpControlPort != newConfig.tcpControlPort) ||
                            (config_.preferPhysicalLan != newConfig.preferPhysicalLan);
            config_ = newConfig;
        }
        if (targetChanged) {
            closeActiveTcpSocket();
            targetCv_.notify_all();
        }
        writeStatusSnapshot();
    }

    bool start() {
        if (running_.exchange(true)) return true;

        WSADATA wsa{};
        if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0) {
            Logger::instance().error("WSAStartup failed");
            running_.store(false);
            return false;
        }
        wsaInitialized_ = true;

        fileTransfer_.setDownloadCompleteCallback([this](const std::vector<std::wstring>& paths, DWORD clipSeq) {
            injector_.enqueueCompletedDownload(paths, clipSeq);
        });
        fileTransfer_.start();

        injector_.setClipboardOutCallback([this](const std::string& text) {
            sendRawToMac(protocol::makeClipboardMessage(text));
        });
        injector_.setClipboardFilesOutCallback([this](const std::vector<ValidatedLocalFile>& files) {
            fileTransfer_.enqueueUpload("clipboard", files);
        });
        injector_.setEdgeReturnCallback([this](ScreenEdge edge, double pos) {
            sendRawToMac(protocol::makeEdgeReturnMessage(edge, pos));
        });
        injector_.setFileSessionCallback([this](const std::string& token) {
            std::string macIP;
            std::string boundIP;
            {
                std::lock_guard<std::mutex> lock(targetMutex_);
                macIP = connectedIP_;
                boundIP = lastBoundLocalIP_;
            }
            const AppConfig cfg = currentConfig();
            fileTransfer_.setActiveSession(macIP, cfg.tcpControlPort, boundIP, cfg.preferPhysicalLan, token);
            {
                std::lock_guard<std::mutex> lock(targetMutex_);
                statusFileSessionActive_ = fileTransfer_.hasActiveSession();
            }
            writeStatusSnapshot();
        });
        injector_.setFileSessionClearCallback([this]() {
            fileTransfer_.clearActiveSession();
            {
                std::lock_guard<std::mutex> lock(targetMutex_);
                statusFileSessionActive_ = false;
            }
            writeStatusSnapshot();
        });
        injector_.setFileOfferCallback([this](const std::string& offerId,
                                               const std::vector<FileManifestEntry>& files,
                                               DWORD clipSeq) {
            fileTransfer_.enqueueDownloadOffer(offerId, files, clipSeq);
        });
        injector_.setControlStateCallback([this](bool controlling, bool edgeEnabled, ScreenEdge returnEdge,
                                                 double minPos, double maxPos) {
            {
                std::lock_guard<std::mutex> lock(targetMutex_);
                statusControlling_ = controlling;
                statusEdgeEnabled_ = edgeEnabled;
                statusReturnEdge_ = returnEdge;
                statusEdgeMinPos_ = minPos;
                statusEdgeMaxPos_ = maxPos;
            }
            writeStatusSnapshot();
        });

        writeStatusSnapshot();
        udpThread_ = std::thread([this]() { udpDiscoveryLoop(); });
        udpInputThread_ = std::thread([this]() { udpInputLoop(); });
        tcpThread_ = std::thread([this]() { tcpConnectionLoop(); });
        return true;
    }

    void handleDragUploadRequest(const DragUploadRequest& req) {
        if (!fileTransfer_.hasActiveSession()) {
            ToastIPC::publishToast(stateDir_, ToastTone::Warning,
                                   "尚未進入遠端控制工作階段", "請先從 Mac 開始控制再拖放檔案", 3500);
            return;
        }
        auto validated = ClipboardSync::validateLocalUploadFiles(req.paths);
        if (!validated.has_value()) {
            ToastIPC::publishToast(stateDir_, ToastTone::Warning,
                                   "無法傳輸所選檔案", "僅支援 64 個以內的一般檔案（總計 ≤ 2 GiB）", 3800);
            return;
        }
        if (req.edge != ScreenEdge::None) {
            // Genuine edge-drag handoff: open fileChannel(action="drag") WITHOUT sending edgeReturn!
            fileTransfer_.enqueueUpload("drag", *validated, req.edge, req.pos);
        } else {
            fileTransfer_.enqueueUpload("clipboard", *validated);
        }
    }

    void stop() {
        if (!running_.exchange(false)) return;

        closeActiveTcpSocket();
        {
            std::lock_guard<std::mutex> lock(targetMutex_);
            targetCv_.notify_all();
        }

        if (udpThread_.joinable()) udpThread_.join();
        if (udpInputThread_.joinable()) udpInputThread_.join();
        if (tcpThread_.joinable()) tcpThread_.join();

        fileTransfer_.stop();

        injector_.setClipboardOutCallback(nullptr);
        injector_.setClipboardFilesOutCallback(nullptr);
        injector_.setEdgeReturnCallback(nullptr);
        injector_.setFileSessionCallback(nullptr);
        injector_.setFileSessionClearCallback(nullptr);
        injector_.setFileOfferCallback(nullptr);
        injector_.setControlStateCallback(nullptr);
        injector_.setConnected(false);
        writeStatusSnapshot();

        if (wsaInitialized_) {
            WSACleanup();
            wsaInitialized_ = false;
        }
    }

private:
    AppConfig currentConfig() {
        std::lock_guard<std::mutex> lock(cfgMutex_);
        return config_;
    }

    static std::string resolveComputerName(const AppConfig& cfg) {
        if (!cfg.deviceName.empty()) {
            return cfg.deviceName;
        }
        wchar_t buf[MAX_COMPUTERNAME_LENGTH + 1]{};
        DWORD size = MAX_COMPUTERNAME_LENGTH + 1;
        if (GetComputerNameW(buf, &size) && size > 0) {
            return wideToUtf8(std::wstring(buf, size));
        }
        return "Windows-PC";
    }

    std::string lastMacFilePath() const {
        if (stateDir_.empty()) return "last_mac.txt";
        return (std::filesystem::path(stateDir_) / "last_mac.txt").string();
    }

    std::string statusFilePath() const {
        if (stateDir_.empty()) return "status.json";
        return (std::filesystem::path(stateDir_) / "status.json").string();
    }

    void loadLastMacIP() {
        std::ifstream f(lastMacFilePath());
        if (!f.is_open()) return;
        std::string line;
        if (std::getline(f, line)) {
            line = detail::trimWhitespace(line);
            if (!line.empty()) {
                std::lock_guard<std::mutex> lock(targetMutex_);
                rememberedMacIP_ = line;
            }
        }
    }

    void saveLastMacIP(const std::string& ip) {
        if (ip.empty()) return;
        {
            std::lock_guard<std::mutex> lock(targetMutex_);
            if (rememberedMacIP_ == ip) return;
            rememberedMacIP_ = ip;
        }
        std::error_code ec;
        if (!stateDir_.empty()) {
            std::filesystem::create_directories(stateDir_, ec);
        }
        std::ofstream f(lastMacFilePath(), std::ios::out | std::ios::trunc);
        if (f.is_open()) {
            f << ip << "\n";
        }
    }

    void writeStatusSnapshot() {
        std::string connIP;
        std::string lastIP;
        std::string boundNic;
        bool controlling = false;
        bool edgeEnabled = false;
        bool fileSessActive = false;
        ScreenEdge returnEdge = ScreenEdge::None;
        double minPos = 0.0;
        double maxPos = 1.0;
        {
            std::lock_guard<std::mutex> lock(targetMutex_);
            connIP = connectedIP_;
            lastIP = rememberedMacIP_;
            boundNic = lastBoundLocalIP_;
            controlling = statusControlling_;
            edgeEnabled = statusEdgeEnabled_;
            fileSessActive = statusFileSessionActive_;
            returnEdge = statusReturnEdge_;
            minPos = statusEdgeMinPos_;
            maxPos = statusEdgeMaxPos_;
        }
        const bool connected = tcpConnected_.load(std::memory_order_relaxed);
        const std::string lanSummary = LanHelper::formatLocalLanSummary();

        std::error_code ec;
        if (!stateDir_.empty()) {
            std::filesystem::create_directories(stateDir_, ec);
        }
        std::ofstream f(statusFilePath(), std::ios::out | std::ios::trunc);
        if (f.is_open()) {
            f << "{\n"
              << "  \"connected\": " << (connected ? "true" : "false") << ",\n"
              << "  \"connectedMacIP\": \"" << protocol::escapeJsonString(connIP) << "\",\n"
              << "  \"rememberedMacIP\": \"" << protocol::escapeJsonString(lastIP) << "\",\n"
              << "  \"boundLocalIP\": \"" << protocol::escapeJsonString(boundNic) << "\",\n"
              << "  \"localLan\": \"" << protocol::escapeJsonString(lanSummary) << "\",\n"
              << "  \"controlling\": " << (controlling ? "true" : "false") << ",\n"
              << "  \"edgeEnabled\": " << (edgeEnabled ? "true" : "false") << ",\n"
              << "  \"fileSessionActive\": " << (fileSessActive ? "true" : "false") << ",\n"
              << "  \"returnEdge\": \"" << protocol::screenEdgeToString(returnEdge) << "\",\n"
              << "  \"edgeMinPos\": " << minPos << ",\n"
              << "  \"edgeMaxPos\": " << maxPos << "\n"
              << "}\n";
        }
    }

    void udpDiscoveryLoop() {
        while (running_.load(std::memory_order_relaxed)) {
            const AppConfig cfg = currentConfig();
            SOCKET udpSock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
            if (udpSock == INVALID_SOCKET) {
                Logger::instance().error("Failed to create UDP socket: " + std::to_string(WSAGetLastError()));
                Sleep(1000);
                continue;
            }

            BOOL reuse = TRUE;
            setsockopt(udpSock, SOL_SOCKET, SO_REUSEADDR, reinterpret_cast<const char*>(&reuse), sizeof(reuse));
            BOOL broadcast = TRUE;
            setsockopt(udpSock, SOL_SOCKET, SO_BROADCAST, reinterpret_cast<const char*>(&broadcast), sizeof(broadcast));
            DWORD timeoutMs = 500;
            setsockopt(udpSock, SOL_SOCKET, SO_RCVTIMEO, reinterpret_cast<const char*>(&timeoutMs), sizeof(timeoutMs));

            sockaddr_in bindAddr{};
            bindAddr.sin_family = AF_INET;
            bindAddr.sin_port = htons(cfg.udpDiscoveryPort);
            bindAddr.sin_addr.s_addr = htonl(INADDR_ANY);

            if (bind(udpSock, reinterpret_cast<sockaddr*>(&bindAddr), sizeof(bindAddr)) == SOCKET_ERROR) {
                Logger::instance().error("UDP bind failed on port " + std::to_string(cfg.udpDiscoveryPort) +
                                         " (err=" + std::to_string(WSAGetLastError()) + ")");
                closesocket(udpSock);
                Sleep(2000);
                continue;
            }

            Logger::instance().info("Listening for Mac UDP discovery broadcasts on port " +
                                    std::to_string(cfg.udpDiscoveryPort));

            char buf[512];
            while (running_.load(std::memory_order_relaxed)) {
                sockaddr_in fromAddr{};
                int fromLen = sizeof(fromAddr);
                int received = recvfrom(udpSock, buf, sizeof(buf) - 1, 0,
                                        reinterpret_cast<sockaddr*>(&fromAddr), &fromLen);
                if (received <= 0) {
                    int err = WSAGetLastError();
                    if (err == WSAETIMEDOUT || err == WSAEWOULDBLOCK) {
                        continue;
                    }
                    if (!running_.load(std::memory_order_relaxed)) break;
                    Sleep(100);
                    continue;
                }

                buf[received] = '\0';
                std::string payload(buf, static_cast<size_t>(received));
                if (payload.find(cfg.discoveryToken) == std::string::npos) {
                    continue;
                }

                char ipBuf[INET_ADDRSTRLEN]{};
                if (!inet_ntop(AF_INET, &fromAddr.sin_addr, ipBuf, sizeof(ipBuf))) {
                    continue;
                }
                const std::string macIP(ipBuf);

                {
                    std::lock_guard<std::mutex> lock(targetMutex_);
                    if (tcpConnected_.load(std::memory_order_relaxed) && connectedIP_ == macIP) {
                        continue;
                    }
                    pendingMacIP_ = macIP;
                    hasPendingTarget_ = true;
                }
                targetCv_.notify_one();
            }

            closesocket(udpSock);
        }
    }

    /// Ultra-low-latency Binary UDP receiver for high-frequency mouse moves & smooth scrolling.
    void udpInputLoop() {
        while (running_.load(std::memory_order_relaxed)) {
            const AppConfig cfg = currentConfig();
            SOCKET udpSock = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
            if (udpSock == INVALID_SOCKET) {
                Sleep(1000);
                continue;
            }

            BOOL reuse = TRUE;
            setsockopt(udpSock, SOL_SOCKET, SO_REUSEADDR, reinterpret_cast<const char*>(&reuse), sizeof(reuse));
            DWORD timeoutMs = 500;
            setsockopt(udpSock, SOL_SOCKET, SO_RCVTIMEO, reinterpret_cast<const char*>(&timeoutMs), sizeof(timeoutMs));
            int rcvBuf = 256 * 1024;
            setsockopt(udpSock, SOL_SOCKET, SO_RCVBUF, reinterpret_cast<const char*>(&rcvBuf), sizeof(rcvBuf));

            sockaddr_in bindAddr{};
            bindAddr.sin_family = AF_INET;
            bindAddr.sin_port = htons(cfg.udpInputPort);
            bindAddr.sin_addr.s_addr = htonl(INADDR_ANY);

            if (bind(udpSock, reinterpret_cast<sockaddr*>(&bindAddr), sizeof(bindAddr)) == SOCKET_ERROR) {
                Logger::instance().warn("Binary UDP input bind failed on port " +
                                        std::to_string(cfg.udpInputPort) +
                                        " (err=" + std::to_string(WSAGetLastError()) + ")");
                closesocket(udpSock);
                Sleep(2000);
                continue;
            }

            uint8_t buf[64];
            uint32_t lastSeq = 0;
            bool hasSeq = false;
            std::string activeIPCache;

            while (running_.load(std::memory_order_relaxed)) {
                sockaddr_in fromAddr{};
                int fromLen = sizeof(fromAddr);
                int received = recvfrom(udpSock, reinterpret_cast<char*>(buf), sizeof(buf), 0,
                                        reinterpret_cast<sockaddr*>(&fromAddr), &fromLen);
                if (received <= 0) {
                    int err = WSAGetLastError();
                    if (err == WSAETIMEDOUT || err == WSAEWOULDBLOCK) {
                        if (!tcpConnected_.load(std::memory_order_relaxed)) {
                            hasSeq = false;
                            activeIPCache.clear();
                        }
                        continue;
                    }
                    if (!running_.load(std::memory_order_relaxed)) break;
                    continue;
                }

                if (!tcpConnected_.load(std::memory_order_relaxed)) {
                    hasSeq = false;
                    continue;
                }

                char ipBuf[INET_ADDRSTRLEN]{};
                if (!inet_ntop(AF_INET, &fromAddr.sin_addr, ipBuf, sizeof(ipBuf))) continue;

                {
                    std::lock_guard<std::mutex> lock(targetMutex_);
                    if (connectedIP_.empty() || connectedIP_ != ipBuf) continue;
                    if (activeIPCache != connectedIP_) {
                        activeIPCache = connectedIP_;
                        hasSeq = false;
                    }
                }

                auto pkt = protocol::decodeBinaryUdpPacket(buf, static_cast<size_t>(received));
                if (!pkt.has_value()) continue;

                if (hasSeq && static_cast<int32_t>(pkt->seq - lastSeq) <= 0) {
                    continue;
                }
                lastSeq = pkt->seq;
                hasSeq = true;

                injector_.enqueueMessage(protocol::toRemoteInputMessage(*pkt));
            }

            closesocket(udpSock);
        }
    }

    void tcpConnectionLoop() {
        auto lastDirectProbe = std::chrono::steady_clock::now() - std::chrono::seconds(10);

        while (running_.load(std::memory_order_relaxed)) {
            std::string targetIP;
            bool fromBroadcast = false;
            {
                std::unique_lock<std::mutex> lock(targetMutex_);
                targetCv_.wait_for(lock, std::chrono::milliseconds(500), [this]() {
                    return !running_.load(std::memory_order_relaxed) || hasPendingTarget_;
                });
                if (!running_.load(std::memory_order_relaxed)) break;
                if (hasPendingTarget_) {
                    targetIP = pendingMacIP_;
                    hasPendingTarget_ = false;
                    fromBroadcast = true;
                }
            }

            const AppConfig cfg = currentConfig();

            // VPN-proof direct connect fallback:
            // When Mac's VPN blocks UDP 255.255.255.255 broadcasts, proactively connect directly
            // to configured `macHost` (or remembered last Mac LAN IP) every 1.5s via the physical LAN NIC!
            if (targetIP.empty()) {
                const auto now = std::chrono::steady_clock::now();
                if (now - lastDirectProbe < std::chrono::milliseconds(1500)) {
                    continue;
                }
                lastDirectProbe = now;

                if (!cfg.macHost.empty()) {
                    if (auto resolved = LanHelper::resolveIPv4(cfg.macHost)) {
                        targetIP = *resolved;
                    }
                } else {
                    std::lock_guard<std::mutex> lock(targetMutex_);
                    targetIP = rememberedMacIP_;
                }
                if (targetIP.empty()) continue;
            }

            const std::string pcName = resolveComputerName(cfg);
            const std::string handshake = protocol::makeComputerInfoMessage(pcName, "Windows", cfg.udpInputPort);
            runSingleTcpSession(targetIP, cfg, handshake, !fromBroadcast);
        }
    }

    static bool connectWithTimeout(SOCKET sock, const sockaddr_in& serverAddr, int timeoutMs) {
        u_long nonBlocking = 1;
        ioctlsocket(sock, FIONBIO, &nonBlocking);

        int res = connect(sock, reinterpret_cast<const sockaddr*>(&serverAddr), sizeof(serverAddr));
        bool connected = false;
        if (res == 0) {
            connected = true;
        } else if (WSAGetLastError() == WSAEWOULDBLOCK) {
            fd_set writeSet{};
            FD_ZERO(&writeSet);
            FD_SET(sock, &writeSet);
            fd_set errSet{};
            FD_ZERO(&errSet);
            FD_SET(sock, &errSet);

            timeval tv{};
            tv.tv_sec = timeoutMs / 1000;
            tv.tv_usec = (timeoutMs % 1000) * 1000;

            int sel = select(0, nullptr, &writeSet, &errSet, &tv);
            if (sel > 0 && FD_ISSET(sock, &writeSet)) {
                int soErr = 0;
                int soLen = sizeof(soErr);
                if (getsockopt(sock, SOL_SOCKET, SO_ERROR, reinterpret_cast<char*>(&soErr), &soLen) == 0 && soErr == 0) {
                    connected = true;
                }
            }
        }

        u_long blocking = 0;
        ioctlsocket(sock, FIONBIO, &blocking);
        return connected;
    }

    void runSingleTcpSession(const std::string& macIP, const AppConfig& cfg,
                             const std::string& handshake, bool quietFail) {
        SOCKET sock = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
        if (sock == INVALID_SOCKET) {
            return;
        }

        // Bind to physical LAN NIC + force IP_UNICAST_IF when target is on the local router subnet
        // so campus/commercial VPN tunnels (FortiClient, Pulse/Ivanti, OpenVPN, WireGuard, etc.) are bypassed!
        std::string boundLocalIP;
        if (cfg.preferPhysicalLan) {
            if (auto nic = LanHelper::findPhysicalInterfaceForTarget(macIP)) {
                if (nic->interfaceIndex != 0) {
                    DWORD ifIndexNetOrder = htonl(nic->interfaceIndex);
                    setsockopt(sock, IPPROTO_IP, IP_UNICAST_IF,
                               reinterpret_cast<const char*>(&ifIndexNetOrder), sizeof(ifIndexNetOrder));
                }
                sockaddr_in localAddr{};
                localAddr.sin_family = AF_INET;
                localAddr.sin_port = 0;
                if (inet_pton(AF_INET, nic->ipString.c_str(), &localAddr.sin_addr) == 1) {
                    if (bind(sock, reinterpret_cast<sockaddr*>(&localAddr), sizeof(localAddr)) == 0) {
                        boundLocalIP = nic->ipString;
                    }
                }
            }
        }

        BOOL noDelay = TRUE;
        setsockopt(sock, IPPROTO_TCP, TCP_NODELAY, reinterpret_cast<const char*>(&noDelay), sizeof(noDelay));

        BOOL keepAlive = TRUE;
        setsockopt(sock, SOL_SOCKET, SO_KEEPALIVE, reinterpret_cast<const char*>(&keepAlive), sizeof(keepAlive));
        tcp_keepalive ka{};
        ka.onoff = 1;
        ka.keepalivetime = 5000;
        ka.keepaliveinterval = 1000;
        DWORD bytesReturned = 0;
        WSAIoctl(sock, SIO_KEEPALIVE_VALS, &ka, sizeof(ka), nullptr, 0, &bytesReturned, nullptr, nullptr);

        sockaddr_in serverAddr{};
        serverAddr.sin_family = AF_INET;
        serverAddr.sin_port = htons(cfg.tcpControlPort);
        if (inet_pton(AF_INET, macIP.c_str(), &serverAddr.sin_addr) != 1) {
            closesocket(sock);
            return;
        }

        if (!connectWithTimeout(sock, serverAddr, quietFail ? 550 : 1500)) {
            if (!quietFail) {
                Logger::instance().warn("TCP connect failed to " + macIP + ":" + std::to_string(cfg.tcpControlPort) +
                                        (boundLocalIP.empty() ? "" : " via LAN " + boundLocalIP));
            }
            closesocket(sock);
            return;
        }

        DWORD recvTimeoutMs = 1000;
        setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, reinterpret_cast<const char*>(&recvTimeoutMs), sizeof(recvTimeoutMs));

        {
            std::lock_guard<std::mutex> lock(sockMutex_);
            activeTcpSock_ = sock;
        }
        {
            std::lock_guard<std::mutex> lock(targetMutex_);
            connectedIP_ = macIP;
            lastBoundLocalIP_ = boundLocalIP;
        }
        tcpConnected_.store(true, std::memory_order_relaxed);
        injector_.setConnected(true);
        saveLastMacIP(macIP);
        writeStatusSnapshot();

        if (!sendAllLocked(sock, handshake)) {
            Logger::instance().warn("Failed to send computerInfo handshake");
            cleanupTcpSession(sock);
            return;
        }
        Logger::instance().info("Connected to Mac " + macIP +
                                (boundLocalIP.empty() ? "" : " (bound to physical LAN " + boundLocalIP + ")"));

        protocol::LineFramer framer;
        std::vector<std::string> lines;
        char recvBuf[4096];

        while (running_.load(std::memory_order_relaxed)) {
            int n = recv(sock, recvBuf, sizeof(recvBuf), 0);
            if (n > 0) {
                lines.clear();
                framer.feed(recvBuf, static_cast<size_t>(n), lines);
                for (const std::string& line : lines) {
                    if (auto parsed = protocol::parseLine(line)) {
                        injector_.enqueueMessage(std::move(*parsed));
                    }
                }
            } else if (n == 0) {
                Logger::instance().info("Mac closed TCP connection cleanly");
                break;
            } else {
                int err = WSAGetLastError();
                if (err == WSAETIMEDOUT || err == WSAEWOULDBLOCK) {
                    continue;
                }
                Logger::instance().info("TCP connection ended (err=" + std::to_string(err) + ")");
                break;
            }
        }

        cleanupTcpSession(sock);
    }

    void cleanupTcpSession(SOCKET sock) {
        fileTransfer_.clearActiveSession();
        tcpConnected_.store(false, std::memory_order_relaxed);
        injector_.setConnected(false);
        {
            std::lock_guard<std::mutex> lock(sockMutex_);
            if (activeTcpSock_ == sock) {
                activeTcpSock_ = INVALID_SOCKET;
            }
        }
        {
            std::lock_guard<std::mutex> lock(targetMutex_);
            connectedIP_.clear();
            statusControlling_ = false;
            statusFileSessionActive_ = false;
        }
        shutdown(sock, SD_BOTH);
        closesocket(sock);
        writeStatusSnapshot();
    }

    void closeActiveTcpSocket() {
        SOCKET sock = INVALID_SOCKET;
        {
            std::lock_guard<std::mutex> lock(sockMutex_);
            sock = activeTcpSock_;
            activeTcpSock_ = INVALID_SOCKET;
        }
        if (sock != INVALID_SOCKET) {
            shutdown(sock, SD_BOTH);
            closesocket(sock);
        }
    }

    bool sendRawToMac(const std::string& data) {
        std::lock_guard<std::mutex> lock(sockMutex_);
        if (activeTcpSock_ == INVALID_SOCKET) return false;
        return sendAllLocked(activeTcpSock_, data);
    }

    static bool sendAllLocked(SOCKET sock, const std::string& data) {
        size_t sentTotal = 0;
        while (sentTotal < data.size()) {
            int sent = send(sock, data.data() + sentTotal,
                            static_cast<int>(data.size() - sentTotal), 0);
            if (sent <= 0) return false;
            sentTotal += static_cast<size_t>(sent);
        }
        return true;
    }

    std::mutex cfgMutex_;
    AppConfig config_;
    InputInjector& injector_;
    std::string stateDir_;
    FileTransferClient fileTransfer_;

    std::atomic<bool> running_{false};
    std::atomic<bool> tcpConnected_{false};
    bool wsaInitialized_ = false;

    std::thread udpThread_;
    std::thread udpInputThread_;
    std::thread tcpThread_;

    std::mutex targetMutex_;
    std::condition_variable targetCv_;
    std::string pendingMacIP_;
    std::string connectedIP_;
    std::string rememberedMacIP_;
    std::string lastBoundLocalIP_;
    bool hasPendingTarget_ = false;
    bool statusControlling_ = false;
    bool statusEdgeEnabled_ = false;
    bool statusFileSessionActive_ = false;
    ScreenEdge statusReturnEdge_ = ScreenEdge::None;
    double statusEdgeMinPos_ = 0.0;
    double statusEdgeMaxPos_ = 1.0;

    std::mutex sockMutex_;
    SOCKET activeTcpSock_ = INVALID_SOCKET;
};

} // namespace dh

#endif // _WIN32
