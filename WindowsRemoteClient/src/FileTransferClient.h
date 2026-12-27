#pragma once

#if defined(_WIN32)

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>

#include <atomic>
#include <condition_variable>
#include <cstdint>
#include <cstdio>
#include <deque>
#include <filesystem>
#include <functional>
#include <mutex>
#include <optional>
#include <random>
#include <set>
#include <string>
#include <thread>
#include <vector>

#include "ClipboardSync.h"
#include "LanHelper.h"
#include "Logger.h"
#include "Protocol.h"
#include "ToastIPC.h"

namespace dh {

/// Independent streaming File Transfer V1 worker.
/// Uses its own TCP 59620 socket bound to the same physical LAN NIC as the control session,
/// never sharing locks or bulk I/O with the control channel.
class FileTransferClient {
public:
    using DownloadCompleteCallback = std::function<void(const std::string& target, const std::vector<std::wstring>&, DWORD)>;

    explicit FileTransferClient(std::string stateDir)
        : stateDir_(std::move(stateDir)) {}

    ~FileTransferClient() { stop(); }

    FileTransferClient(const FileTransferClient&) = delete;
    FileTransferClient& operator=(const FileTransferClient&) = delete;

    void setDownloadCompleteCallback(DownloadCompleteCallback cb) {
        std::lock_guard<std::mutex> lock(cbMutex_);
        downloadCompleteCb_ = std::move(cb);
    }

    void start() {
        if (running_.exchange(true)) return;
        cleanupStaleStagingDirs();
        worker_ = std::thread([this]() { workerLoop(); });
    }

    void stop() {
        if (!running_.exchange(false)) return;
        clearActiveSession();
        abortActiveSocket();
        {
            std::lock_guard<std::mutex> lock(queueMutex_);
            queue_.clear();
        }
        queueCv_.notify_all();
        if (worker_.joinable()) {
            worker_.join();
        }
    }

    /// Stores active file transfer session credentials strictly in RAM (never logged or saved to disk).
    void setActiveSession(const std::string& macIP,
                          uint16_t tcpPort,
                          const std::string& boundLocalIP,
                          bool preferPhysicalLan,
                          const std::string& token,
                          int version = 2) {
        std::lock_guard<std::mutex> lock(sessionMutex_);
        sessionActive_ = !macIP.empty() && protocol::isValidUuidString(token);
        sessionVersion_ = version;
        sessionMacIP_ = macIP;
        sessionTcpPort_ = tcpPort;
        sessionBoundLocalIP_ = boundLocalIP;
        sessionPreferPhysicalLan_ = preferPhysicalLan;
        sessionToken_ = token;
    }

    /// Clears session token on disconnect (or on release for legacy V1 sessions) without
    /// terminating an already-accepted in-flight transfer.
    void clearActiveSession(bool forceDisconnect = true) {
        std::lock_guard<std::mutex> lock(sessionMutex_);
        if (!forceDisconnect && sessionVersion_ >= 2) {
            return; // V2 shelf-sync token stays valid for the lifetime of the TCP connection
        }
        sessionActive_ = false;
        sessionToken_.clear();
    }

    bool hasActiveSession() const {
        std::lock_guard<std::mutex> lock(sessionMutex_);
        return sessionActive_ && !sessionToken_.empty();
    }

    /// Enqueues an immediate background download for a Mac `fileOffer:` (`target` = "clipboard" or "shelf").
    bool enqueueDownloadOffer(const std::string& offerId,
                              const std::string& target,
                              const std::vector<FileManifestEntry>& files,
                              DWORD clipboardSeqAtOffer) {
        if (!protocol::isValidUuidString(offerId) || !protocol::validateFileManifest(files)) {
            Logger::instance().warn("Rejected invalid fileOffer manifest");
            return false;
        }

        SessionSnapshot snap = snapshotSession();
        if (!snap.valid) {
            return false;
        }

        {
            std::lock_guard<std::mutex> lock(queueMutex_);
            if (seenOffers_.count(offerId) > 0) {
                return false; // Offer download is one-shot
            }
            seenOffers_.insert(offerId);
            if (seenOffers_.size() > 256) {
                seenOffers_.clear();
                seenOffers_.insert(offerId);
            }
            TransferJob job;
            job.kind = TransferJob::Kind::Download;
            job.session = std::move(snap);
            job.batchId = offerId;
            job.target = (target == "shelf") ? "shelf" : "clipboard";
            job.manifest = files;
            job.clipboardSeqAtOffer = clipboardSeqAtOffer;
            queue_.push_back(std::move(job));
        }
        queueCv_.notify_one();
        return true;
    }

    /// Enqueues a Windows -> Mac file upload (`action` = "clipboard" or "shelf").
    bool enqueueUpload(const std::string& action,
                       const std::vector<ValidatedLocalFile>& files) {
        if (files.empty() || files.size() > protocol::kMaxFileTransferCount) return false;
        if (action != "clipboard" && action != "shelf") return false;

        SessionSnapshot snap = snapshotSession();
        if (!snap.valid) {
            return false;
        }

        // Open and verify handles immediately before release can invalidate drag source
        std::vector<OpenUploadFile> opened;
        opened.reserve(files.size());
        std::vector<FileManifestEntry> manifest;
        manifest.reserve(files.size());

        for (const auto& f : files) {
            if (f.isDir) {
                opened.push_back(OpenUploadFile{ INVALID_HANDLE_VALUE, f.relPathUtf8, 0, true });
                manifest.push_back(FileManifestEntry{ f.relPathUtf8, 0, true });
                continue;
            }
            HANDLE h = CreateFileW(
                f.fullPath.c_str(),
                GENERIC_READ,
                FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                nullptr,
                OPEN_EXISTING,
                FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_SEQUENTIAL_SCAN,
                nullptr);
            if (h == INVALID_HANDLE_VALUE) {
                closeUploadHandles(opened);
                return false;
            }
            BY_HANDLE_FILE_INFORMATION info{};
            if (!GetFileInformationByHandle(h, &info) ||
                (info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0 ||
                (info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0 ||
                (info.dwFileAttributes & FILE_ATTRIBUTE_DEVICE) != 0) {
                CloseHandle(h);
                closeUploadHandles(opened);
                return false;
            }
            const uint64_t exactSize =
                (static_cast<uint64_t>(info.nFileSizeHigh) << 32) | static_cast<uint64_t>(info.nFileSizeLow);
            opened.push_back(OpenUploadFile{ h, f.relPathUtf8, exactSize, false });
            manifest.push_back(FileManifestEntry{ f.relPathUtf8, exactSize, false });
        }

        if (!protocol::validateFileManifest(manifest)) {
            closeUploadHandles(opened);
            return false;
        }

        TransferJob job;
        job.kind = TransferJob::Kind::Upload;
        job.session = std::move(snap);
        job.batchId = generateUuidV4();
        job.action = action;
        job.manifest = std::move(manifest);
        job.openFiles = std::move(opened);

        {
            std::lock_guard<std::mutex> lock(queueMutex_);
            queue_.push_back(std::move(job));
        }
        queueCv_.notify_one();
        return true;
    }

    static std::string generateUuidV4() {
        std::random_device rd;
        std::mt19937_64 gen((static_cast<uint64_t>(rd()) << 32) ^ static_cast<uint64_t>(rd()));
        std::uniform_int_distribution<uint64_t> dist;
        uint64_t a = dist(gen);
        uint64_t b = dist(gen);

        // Set version 4 and RFC 4122 variant bits
        a = (a & 0xFFFFFFFFFFFF0FFFULL) | 0x0000000000004000ULL;
        b = (b & 0x3FFFFFFFFFFFFFFFULL) | 0x8000000000000000ULL;

        char buf[37]{};
        std::snprintf(
            buf, sizeof(buf),
            "%08x-%04x-%04x-%04x-%012llx",
            static_cast<unsigned int>((a >> 32) & 0xFFFFFFFFu),
            static_cast<unsigned int>((a >> 16) & 0xFFFFu),
            static_cast<unsigned int>(a & 0xFFFFu),
            static_cast<unsigned int>((b >> 48) & 0xFFFFu),
            static_cast<unsigned long long>(b & 0xFFFFFFFFFFFFULL));
        return std::string(buf);
    }

private:
    static constexpr size_t kChunkBytes = 64 * 1024; // 64 KiB streaming chunks
    static constexpr DWORD kIoTimeoutMs = 20000;     // 20s no-progress I/O timeout

    struct SessionSnapshot {
        bool valid = false;
        std::string macIP;
        uint16_t tcpPort = 59620;
        std::string boundLocalIP;
        bool preferPhysicalLan = true;
        std::string token;
    };

    struct OpenUploadFile {
        HANDLE handle = INVALID_HANDLE_VALUE;
        std::string name;
        uint64_t size = 0;
        bool isDir = false;
    };

    struct TransferJob {
        enum class Kind { Download, Upload };
        Kind kind = Kind::Download;
        SessionSnapshot session;
        std::string batchId;
        std::string target = "clipboard"; // "clipboard" or "shelf"
        std::string action;
        std::vector<FileManifestEntry> manifest;
        std::vector<OpenUploadFile> openFiles;
        DWORD clipboardSeqAtOffer = 0;
    };

    static void closeUploadHandles(std::vector<OpenUploadFile>& files) {
        for (auto& f : files) {
            if (f.handle != INVALID_HANDLE_VALUE) {
                CloseHandle(f.handle);
                f.handle = INVALID_HANDLE_VALUE;
            }
        }
        files.clear();
    }

    SessionSnapshot snapshotSession() const {
        std::lock_guard<std::mutex> lock(sessionMutex_);
        SessionSnapshot snap;
        snap.valid = sessionActive_ && !sessionMacIP_.empty() && !sessionToken_.empty();
        snap.macIP = sessionMacIP_;
        snap.tcpPort = sessionTcpPort_;
        snap.boundLocalIP = sessionBoundLocalIP_;
        snap.preferPhysicalLan = sessionPreferPhysicalLan_;
        snap.token = sessionToken_;
        return snap;
    }

    std::filesystem::path receivedRootDir(const std::string& target = "clipboard") const {
        const std::string sub = (target == "shelf") ? "ShelfFiles" : "ReceivedFiles";
        if (stateDir_.empty()) return std::filesystem::path(sub);
        return std::filesystem::path(stateDir_) / sub;
    }

    void cleanupStaleStagingDirs() {
        auto cleanOne = [](const std::filesystem::path& root) {
            std::error_code ec;
            if (!std::filesystem::exists(root, ec)) return;
            for (const auto& entry : std::filesystem::directory_iterator(root, ec)) {
                if (!entry.is_directory()) continue;
                std::string name = entry.path().filename().string();
                if (name.rfind(".staging-", 0) == 0) {
                    std::filesystem::remove_all(entry.path(), ec);
                }
            }
        };
        cleanOne(receivedRootDir("clipboard"));
        cleanOne(receivedRootDir("shelf"));
    }

    void workerLoop() {
        while (running_.load(std::memory_order_relaxed)) {
            TransferJob job;
            bool hasJob = false;
            {
                std::unique_lock<std::mutex> lock(queueMutex_);
                queueCv_.wait_for(lock, std::chrono::milliseconds(500), [this]() {
                    return !running_.load(std::memory_order_relaxed) || !queue_.empty();
                });
                if (!running_.load(std::memory_order_relaxed)) {
                    for (auto& pending : queue_) {
                        closeUploadHandles(pending.openFiles);
                    }
                    queue_.clear();
                    break;
                }
                if (!queue_.empty()) {
                    job = std::move(queue_.front());
                    queue_.pop_front();
                    hasJob = true;
                }
            }

            if (!hasJob) continue;

            if (job.kind == TransferJob::Kind::Download) {
                executeDownload(job);
            } else {
                executeUpload(job);
                closeUploadHandles(job.openFiles);
            }
        }
    }

    SOCKET openDataSocket(const SessionSnapshot& sess) {
        SOCKET sock = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
        if (sock == INVALID_SOCKET) return INVALID_SOCKET;

        // Bind to the same physical LAN NIC / local IP as the active control session
        if (sess.preferPhysicalLan) {
            std::string localIP = sess.boundLocalIP;
            uint32_t ifIndex = 0;
            if (auto nic = LanHelper::findPhysicalInterfaceForTarget(sess.macIP)) {
                if (localIP.empty()) localIP = nic->ipString;
                ifIndex = nic->interfaceIndex;
            }
            if (ifIndex != 0) {
                DWORD ifIndexNet = htonl(ifIndex);
                setsockopt(sock, IPPROTO_IP, IP_UNICAST_IF,
                           reinterpret_cast<const char*>(&ifIndexNet), sizeof(ifIndexNet));
            }
            if (!localIP.empty()) {
                sockaddr_in localAddr{};
                localAddr.sin_family = AF_INET;
                localAddr.sin_port = 0;
                if (inet_pton(AF_INET, localIP.c_str(), &localAddr.sin_addr) == 1) {
                    bind(sock, reinterpret_cast<sockaddr*>(&localAddr), sizeof(localAddr));
                }
            }
        }

        BOOL noDelay = TRUE;
        setsockopt(sock, IPPROTO_TCP, TCP_NODELAY, reinterpret_cast<const char*>(&noDelay), sizeof(noDelay));

        DWORD ioTimeout = kIoTimeoutMs;
        setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, reinterpret_cast<const char*>(&ioTimeout), sizeof(ioTimeout));
        setsockopt(sock, SOL_SOCKET, SO_SNDTIMEO, reinterpret_cast<const char*>(&ioTimeout), sizeof(ioTimeout));

        sockaddr_in serverAddr{};
        serverAddr.sin_family = AF_INET;
        serverAddr.sin_port = htons(sess.tcpPort);
        if (inet_pton(AF_INET, sess.macIP.c_str(), &serverAddr.sin_addr) != 1) {
            closesocket(sock);
            return INVALID_SOCKET;
        }

        if (connect(sock, reinterpret_cast<sockaddr*>(&serverAddr), sizeof(serverAddr)) == SOCKET_ERROR) {
            closesocket(sock);
            return INVALID_SOCKET;
        }

        {
            std::lock_guard<std::mutex> lock(activeSockMutex_);
            activeSock_ = sock;
        }
        return sock;
    }

    void closeDataSocket(SOCKET sock) {
        {
            std::lock_guard<std::mutex> lock(activeSockMutex_);
            if (activeSock_ == sock) activeSock_ = INVALID_SOCKET;
        }
        if (sock != INVALID_SOCKET) {
            shutdown(sock, SD_BOTH);
            closesocket(sock);
        }
    }

    void abortActiveSocket() {
        std::lock_guard<std::mutex> lock(activeSockMutex_);
        if (activeSock_ != INVALID_SOCKET) {
            shutdown(activeSock_, SD_BOTH);
        }
    }

    static bool sendAll(SOCKET sock, const uint8_t* data, size_t len) {
        size_t sentTotal = 0;
        while (sentTotal < len) {
            int chunk = static_cast<int>(std::min<size_t>(len - sentTotal, 65536));
            int n = send(sock, reinterpret_cast<const char*>(data + sentTotal), chunk, 0);
            if (n <= 0) return false;
            sentTotal += static_cast<size_t>(n);
        }
        return true;
    }

    /// Reads one newline-terminated header line using a small buffered reader so any bytes
    /// already read past '\n' are preserved for subsequent exact binary streaming.
    struct BufferedReader {
        SOCKET sock = INVALID_SOCKET;
        std::vector<uint8_t> buf;
        size_t pos = 0;
        size_t len = 0;

        explicit BufferedReader(SOCKET s) : sock(s), buf(kChunkBytes) {}

        bool readLine(std::string& outLine, size_t maxBytes = protocol::kMaxFileChannelHeaderBytes) {
            outLine.clear();
            while (true) {
                while (pos < len) {
                    uint8_t c = buf[pos++];
                    if (c == '\n') {
                        while (!outLine.empty() && outLine.back() == '\r') outLine.pop_back();
                        return true;
                    }
                    if (outLine.size() >= maxBytes) return false;
                    outLine.push_back(static_cast<char>(c));
                }
                int n = recv(sock, reinterpret_cast<char*>(buf.data()), static_cast<int>(buf.size()), 0);
                if (n <= 0) return false;
                pos = 0;
                len = static_cast<size_t>(n);
            }
        }

        bool streamExactToFile(HANDLE hFile, uint64_t exactBytes) {
            uint64_t remaining = exactBytes;
            while (remaining > 0) {
                if (pos == len) {
                    int n = recv(sock, reinterpret_cast<char*>(buf.data()), static_cast<int>(buf.size()), 0);
                    if (n <= 0) return false;
                    pos = 0;
                    len = static_cast<size_t>(n);
                }
                const size_t avail = len - pos;
                const size_t take = static_cast<size_t>(std::min<uint64_t>(remaining, static_cast<uint64_t>(avail)));
                size_t writtenTotal = 0;
                while (writtenTotal < take) {
                    DWORD written = 0;
                    if (!WriteFile(hFile, buf.data() + pos + writtenTotal,
                                   static_cast<DWORD>(take - writtenTotal), &written, nullptr) || written == 0) {
                        return false;
                    }
                    writtenTotal += written;
                }
                pos += take;
                remaining -= take;
            }
            return true;
        }
    };

    static std::filesystem::path joinRelativePosixPath(const std::filesystem::path& base, const std::string& relPosix) {
        std::filesystem::path out = base;
        size_t start = 0;
        while (start < relPosix.size()) {
            size_t slash = relPosix.find('/', start);
            std::string seg = (slash == std::string::npos)
                ? relPosix.substr(start)
                : relPosix.substr(start, slash - start);
            out /= utf8ToWide(seg);
            if (slash == std::string::npos) break;
            start = slash + 1;
        }
        return out;
    }

    static std::vector<std::string> uniqueTopLevelRoots(const std::vector<FileManifestEntry>& files) {
        std::vector<std::string> roots;
        std::set<std::string> seenLower;
        for (const auto& entry : files) {
            std::string root = protocol::topLevelSegmentOf(entry.name);
            if (seenLower.insert(protocol::toAsciiLower(root)).second) {
                roots.push_back(std::move(root));
            }
        }
        return roots;
    }

    static std::string describeFileSummary(const std::vector<FileManifestEntry>& files) {
        auto roots = uniqueTopLevelRoots(files);
        if (roots.empty()) return "";
        if (roots.size() == 1) return roots[0];
        return roots[0] + " 等 " + std::to_string(roots.size()) + " 個項目";
    }

    void executeDownload(const TransferJob& job) {
        const std::string header = protocol::makeFileChannelDownloadHeader(job.session.token, job.batchId);
        if (header.size() > protocol::kMaxFileChannelHeaderBytes) return;

        SOCKET sock = openDataSocket(job.session);
        if (sock == INVALID_SOCKET) {
            Logger::instance().warn("File download: failed to open data socket to Mac");
            ToastIPC::publishToast(stateDir_, ToastTone::Warning, "檔案接收失敗", "無法建立檔案傳輸連線", 3500);
            return;
        }

        const auto root = receivedRootDir(job.target);
        const auto stagingDir = root / (".staging-" + job.batchId);
        const auto finalDir = root / job.batchId;
        std::error_code ec;
        std::filesystem::create_directories(stagingDir, ec);

        auto failAndCleanup = [&](const std::string& reason) {
            closeDataSocket(sock);
            std::filesystem::remove_all(stagingDir, ec);
            Logger::instance().warn("File download failed (" + job.batchId + "): " + reason);
            ToastIPC::publishToast(stateDir_, ToastTone::Warning, "檔案接收失敗", reason, 3800);
        };

        if (!sendAll(sock, reinterpret_cast<const uint8_t*>(header.data()), header.size())) {
            failAndCleanup("傳送下載請求失敗");
            return;
        }

        BufferedReader reader(sock);
        std::string readyLine;
        if (!reader.readLine(readyLine)) {
            failAndCleanup("Mac 未回應 fileReady");
            return;
        }
        auto readyResp = protocol::parseFileChannelResponse(readyLine);
        if (readyResp.kind != FileChannelResponseKind::FileReady) {
            failAndCleanup(readyResp.errorMessage.empty() ? "Mac 拒絕檔案下載" : readyResp.errorMessage);
            return;
        }

        ToastIPC::publishToast(stateDir_, ToastTone::Info,
                               "正在接收檔案 (" + std::to_string(job.manifest.size()) + ")",
                               describeFileSummary(job.manifest), 3500);

        std::vector<std::wstring> finalPaths;
        std::set<std::string> seenRootLower;

        for (const auto& entry : job.manifest) {
            if (!protocol::isValidTransferRelativePath(entry.name)) {
                failAndCleanup("路徑不合法");
                return;
            }
            std::filesystem::path stagingTarget = joinRelativePosixPath(stagingDir, entry.name);
            if (entry.isDir) {
                std::filesystem::create_directories(stagingTarget, ec);
                if (ec) {
                    failAndCleanup("無法建立資料夾");
                    return;
                }
            } else {
                std::filesystem::create_directories(stagingTarget.parent_path(), ec);
                HANDLE hOut = CreateFileW(
                    stagingTarget.wstring().c_str(),
                    GENERIC_WRITE,
                    0,
                    nullptr,
                    CREATE_NEW,
                    FILE_ATTRIBUTE_NORMAL,
                    nullptr);
                if (hOut == INVALID_HANDLE_VALUE) {
                    failAndCleanup("無法建立暫存檔案");
                    return;
                }
                bool streamed = reader.streamExactToFile(hOut, entry.size);
                CloseHandle(hOut);
                if (!streamed) {
                    failAndCleanup("串流接收中斷");
                    return;
                }
            }

            std::string rootSeg = protocol::topLevelSegmentOf(entry.name);
            if (seenRootLower.insert(protocol::toAsciiLower(rootSeg)).second) {
                finalPaths.push_back((finalDir / utf8ToWide(rootSeg)).wstring());
            }
        }

        std::string doneLine;
        if (!reader.readLine(doneLine)) {
            failAndCleanup("缺少 fileDone 確認");
            return;
        }
        auto doneResp = protocol::parseFileChannelResponse(doneLine);
        if (doneResp.kind != FileChannelResponseKind::FileDone) {
            failAndCleanup(doneResp.errorMessage.empty() ? "檔案完整性確認失敗" : doneResp.errorMessage);
            return;
        }

        closeDataSocket(sock);

        // Atomic promotion from isolated staging folder to final ReceivedFiles/<offerUUID>/
        if (!MoveFileExW(stagingDir.wstring().c_str(), finalDir.wstring().c_str(), MOVEFILE_WRITE_THROUGH)) {
            std::filesystem::remove_all(stagingDir, ec);
            Logger::instance().warn("File download failed to promote staging directory");
            ToastIPC::publishToast(stateDir_, ToastTone::Warning, "檔案接收失敗", "無法移動至完成資料夾", 3800);
            return;
        }

        Logger::instance().info("Received " + std::to_string(finalPaths.size()) +
                                " file(s) from Mac (batch=" + job.batchId + ")");

        DownloadCompleteCallback cb;
        {
            std::lock_guard<std::mutex> lock(cbMutex_);
            cb = downloadCompleteCb_;
        }
        if (cb) {
            cb(job.target, finalPaths, job.clipboardSeqAtOffer);
        } else {
            ToastIPC::publishToast(stateDir_, ToastTone::Success,
                                   "已接收 " + std::to_string(finalPaths.size()) + " 個檔案",
                                   describeFileSummary(job.manifest), 3800);
        }
    }

    void executeUpload(const TransferJob& job) {
        const std::string header = protocol::makeFileChannelUploadHeader(
            job.session.token, job.batchId, job.action, job.manifest);
        if (header.size() > protocol::kMaxFileChannelHeaderBytes) {
            Logger::instance().warn("File upload header exceeds 64 KiB");
            return;
        }

        SOCKET sock = openDataSocket(job.session);
        if (sock == INVALID_SOCKET) {
            Logger::instance().warn("File upload: failed to open data socket to Mac");
            ToastIPC::publishToast(stateDir_, ToastTone::Warning, "檔案傳輸失敗", "無法連線至 Mac", 3500);
            return;
        }

        auto fail = [&](const std::string& reason) {
            closeDataSocket(sock);
            Logger::instance().warn("File upload failed (" + job.batchId + "): " + reason);
            ToastIPC::publishToast(stateDir_, ToastTone::Warning, "檔案傳輸失敗", reason, 3800);
        };

        if (!sendAll(sock, reinterpret_cast<const uint8_t*>(header.data()), header.size())) {
            fail("傳送檔案清單失敗");
            return;
        }

        // Wait for Mac's fileReady BEFORE sending any binary bytes!
        BufferedReader reader(sock);
        std::string readyLine;
        if (!reader.readLine(readyLine)) {
            fail("Mac 未回應 fileReady");
            return;
        }
        auto readyResp = protocol::parseFileChannelResponse(readyLine);
        if (readyResp.kind != FileChannelResponseKind::FileReady) {
            fail(readyResp.errorMessage.empty() ? "Mac 拒絕接收檔案" : readyResp.errorMessage);
            return;
        }

        ToastIPC::publishToast(stateDir_, ToastTone::Info,
                               "正在傳輸檔案至 Mac (" + std::to_string(job.openFiles.size()) + ")",
                               describeFileSummary(job.manifest), 3500);

        std::vector<uint8_t> chunkBuf(kChunkBytes);
        for (const auto& f : job.openFiles) {
            if (f.isDir || f.size == 0) continue;
            uint64_t remaining = f.size;
            while (remaining > 0) {
                const DWORD toRead = static_cast<DWORD>(std::min<uint64_t>(remaining, chunkBuf.size()));
                DWORD bytesRead = 0;
                if (!ReadFile(f.handle, chunkBuf.data(), toRead, &bytesRead, nullptr) || bytesRead == 0) {
                    fail("讀取本機檔案失敗");
                    return;
                }
                if (!sendAll(sock, chunkBuf.data(), static_cast<size_t>(bytesRead))) {
                    fail("傳輸過程連線中斷");
                    return;
                }
                remaining -= bytesRead;
            }
        }

        std::string doneLine;
        if (!reader.readLine(doneLine)) {
            fail("缺少 Mac fileDone 確認");
            return;
        }
        auto doneResp = protocol::parseFileChannelResponse(doneLine);
        if (doneResp.kind != FileChannelResponseKind::FileDone) {
            fail(doneResp.errorMessage.empty() ? "Mac 儲存檔案失敗" : doneResp.errorMessage);
            return;
        }

        closeDataSocket(sock);
        const size_t rootCount = uniqueTopLevelRoots(job.manifest).size();
        Logger::instance().info("Uploaded " + std::to_string(rootCount) +
                                " item(s) to Mac (action=" + job.action + ", batch=" + job.batchId + ")");
        ToastIPC::publishToast(stateDir_, ToastTone::Success,
                               (job.action == "shelf")
                                   ? ("已同步 " + std::to_string(rootCount) + " 個項目至 Mac 動態島")
                                   : ("已傳輸 " + std::to_string(rootCount) + " 個項目至 Mac"),
                               describeFileSummary(job.manifest), 3800);
    }

    std::string stateDir_;
    std::atomic<bool> running_{false};
    std::thread worker_;

    mutable std::mutex sessionMutex_;
    bool sessionActive_ = false;
    int sessionVersion_ = 2;
    std::string sessionMacIP_;
    uint16_t sessionTcpPort_ = 59620;
    std::string sessionBoundLocalIP_;
    bool sessionPreferPhysicalLan_ = true;
    std::string sessionToken_;

    std::mutex queueMutex_;
    std::condition_variable queueCv_;
    std::deque<TransferJob> queue_;
    std::set<std::string> seenOffers_;

    std::mutex activeSockMutex_;
    SOCKET activeSock_ = INVALID_SOCKET;

    std::mutex cbMutex_;
    DownloadCompleteCallback downloadCompleteCb_;
};

} // namespace dh

#endif // _WIN32
