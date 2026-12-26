#pragma once

#include <chrono>
#include <cstdio>
#include <ctime>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <mutex>
#include <string>

namespace dh {

class Logger {
public:
    static Logger& instance() {
        static Logger logger;
        return logger;
    }

    void configure(const std::string& logFilePath, bool mirrorToStdout) {
        std::lock_guard<std::mutex> lock(mutex_);
        logFilePath_ = logFilePath;
        mirrorToStdout_ = mirrorToStdout;
        if (!logFilePath_.empty()) {
            std::error_code ec;
            auto parent = std::filesystem::path(logFilePath_).parent_path();
            if (!parent.empty()) {
                std::filesystem::create_directories(parent, ec);
            }
            openLogFileLocked();
        }
    }

    void info(const std::string& msg) { write("INFO", msg); }
    void warn(const std::string& msg) { write("WARN", msg); }
    void error(const std::string& msg) { write("ERROR", msg); }

private:
    static constexpr std::uintmax_t kMaxLogBytes = 2 * 1024 * 1024; // 2 MB cap

    Logger() = default;

    void openLogFileLocked() {
        if (file_.is_open()) file_.close();
        file_.open(logFilePath_, std::ios::out | std::ios::app);
    }

    void rotateIfNeededLocked() {
        if (logFilePath_.empty()) return;
        std::error_code ec;
        auto sz = std::filesystem::file_size(logFilePath_, ec);
        if (!ec && sz >= kMaxLogBytes) {
            if (file_.is_open()) file_.close();
            std::string backup = logFilePath_ + ".old";
            std::filesystem::remove(backup, ec);
            std::filesystem::rename(logFilePath_, backup, ec);
            openLogFileLocked();
        }
    }

    static std::string currentTimestamp() {
        auto now = std::chrono::system_clock::now();
        std::time_t tt = std::chrono::system_clock::to_time_t(now);
        std::tm tmBuf{};
#if defined(_WIN32)
        localtime_s(&tmBuf, &tt);
#else
        localtime_r(&tt, &tmBuf);
#endif
        char buf[32]{};
        std::snprintf(buf, sizeof(buf), "%04d-%02d-%02d %02d:%02d:%02d",
                      tmBuf.tm_year + 1900, tmBuf.tm_mon + 1, tmBuf.tm_mday,
                      tmBuf.tm_hour, tmBuf.tm_min, tmBuf.tm_sec);
        return std::string(buf);
    }

    void write(const char* level, const std::string& msg) {
        std::lock_guard<std::mutex> lock(mutex_);
        const std::string line = "[" + currentTimestamp() + "] [" + level + "] " + msg + "\n";
        if (mirrorToStdout_) {
            std::cout << line << std::flush;
        }
        if (!logFilePath_.empty()) {
            rotateIfNeededLocked();
            if (!file_.is_open()) openLogFileLocked();
            if (file_.is_open()) {
                file_ << line;
                file_.flush();
            }
        }
    }

    std::mutex mutex_;
    std::string logFilePath_;
    std::ofstream file_;
    bool mirrorToStdout_ = false;
};

} // namespace dh
