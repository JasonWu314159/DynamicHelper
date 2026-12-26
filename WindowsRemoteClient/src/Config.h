#pragma once

#include <cstdint>
#include <fstream>
#include <sstream>
#include <string>

#include "Protocol.h"

namespace dh {

struct AppConfig {
    uint16_t udpDiscoveryPort = 53863;
    uint16_t tcpControlPort = 59620;
    uint16_t udpInputPort = 59621;        // High-frequency binary UDP channel for mouse move & smooth scroll
    std::string discoveryToken = "Remote Control is finding other computer";
    std::string deviceName;               // Empty -> use Windows COMPUTERNAME
    std::string macHost;                  // Optional direct Mac LAN IP or .local hostname (bypasses UDP broadcast issues under VPN)
    bool preferPhysicalLan = true;        // Bind LAN connections to physical Wi-Fi/Ethernet NIC to bypass VPN tunnels
    double mouseSensitivity = 1.0;        // Relative movement scale factor
    double scrollSensitivity = 1.0;       // Scroll wheel multiplier
    bool invertScroll = false;            // Flip scroll direction if desired
    bool swapCommandAndControl = false;   // true: Mac Cmd -> Win Ctrl, Mac Ctrl -> Win Key
    bool syncClipboardToWindows = true;   // Apply Mac clipboard on connect (Default desktop only)
    bool syncClipboardToMac = true;       // Push Windows clipboard changes back to Mac (Default desktop only)
    bool enableCtrlAltDelSAS = true;      // Trigger Windows SAS on Ctrl+Alt+Delete when on Winlogon
};

namespace detail {

inline std::string trimWhitespace(const std::string& s) {
    size_t start = 0;
    while (start < s.size() && (s[start] == ' ' || s[start] == '\t' || s[start] == '\r' || s[start] == '\n')) {
        ++start;
    }
    size_t end = s.size();
    while (end > start && (s[end - 1] == ' ' || s[end - 1] == '\t' || s[end - 1] == '\r' || s[end - 1] == '\n')) {
        --end;
    }
    return s.substr(start, end - start);
}

inline bool findJsonKeyValue(const std::string& json, const std::string& key, std::string& rawValueOut) {
    const std::string pattern = "\"" + key + "\"";
    size_t pos = json.find(pattern);
    if (pos == std::string::npos) return false;
    pos = json.find(':', pos + pattern.size());
    if (pos == std::string::npos) return false;
    ++pos;
    while (pos < json.size() && (json[pos] == ' ' || json[pos] == '\t' || json[pos] == '\r' || json[pos] == '\n')) {
        ++pos;
    }
    if (pos >= json.size()) return false;

    if (json[pos] == '"') {
        ++pos;
        std::string out;
        while (pos < json.size()) {
            char c = json[pos++];
            if (c == '\\' && pos < json.size()) {
                char esc = json[pos++];
                switch (esc) {
                    case '"': out.push_back('"'); break;
                    case '\\': out.push_back('\\'); break;
                    case 'n': out.push_back('\n'); break;
                    case 'r': out.push_back('\r'); break;
                    case 't': out.push_back('\t'); break;
                    default: out.push_back(esc); break;
                }
            } else if (c == '"') {
                rawValueOut = out;
                return true;
            } else {
                out.push_back(c);
            }
        }
        return false;
    }

    size_t end = pos;
    while (end < json.size() && json[end] != ',' && json[end] != '}' && json[end] != '\n' && json[end] != '\r') {
        ++end;
    }
    rawValueOut = trimWhitespace(json.substr(pos, end - pos));
    return !rawValueOut.empty();
}

} // namespace detail

inline AppConfig loadConfigFromFile(const std::string& path) {
    AppConfig cfg;
    std::ifstream file(path);
    if (!file.is_open()) {
        return cfg;
    }
    std::ostringstream ss;
    ss << file.rdbuf();
    const std::string json = ss.str();

    std::string val;
    if (detail::findJsonKeyValue(json, "udpDiscoveryPort", val)) {
        try {
            int p = std::stoi(val);
            if (p > 0 && p <= 65535) cfg.udpDiscoveryPort = static_cast<uint16_t>(p);
        } catch (...) {}
    }
    if (detail::findJsonKeyValue(json, "tcpControlPort", val)) {
        try {
            int p = std::stoi(val);
            if (p > 0 && p <= 65535) cfg.tcpControlPort = static_cast<uint16_t>(p);
        } catch (...) {}
    }
    if (detail::findJsonKeyValue(json, "udpInputPort", val)) {
        try {
            int p = std::stoi(val);
            if (p > 0 && p <= 65535) cfg.udpInputPort = static_cast<uint16_t>(p);
        } catch (...) {}
    }
    if (detail::findJsonKeyValue(json, "deviceName", val)) {
        cfg.deviceName = detail::trimWhitespace(val);
    }
    if (detail::findJsonKeyValue(json, "macHost", val)) {
        cfg.macHost = detail::trimWhitespace(val);
    }
    if (detail::findJsonKeyValue(json, "preferPhysicalLan", val)) {
        cfg.preferPhysicalLan = (val == "true");
    }
    if (detail::findJsonKeyValue(json, "mouseSensitivity", val)) {
        try {
            double v = std::stod(val);
            if (v >= 0.1 && v <= 10.0) cfg.mouseSensitivity = v;
        } catch (...) {}
    }
    if (detail::findJsonKeyValue(json, "scrollSensitivity", val)) {
        try {
            double v = std::stod(val);
            if (v >= 0.1 && v <= 10.0) cfg.scrollSensitivity = v;
        } catch (...) {}
    }
    if (detail::findJsonKeyValue(json, "invertScroll", val)) {
        cfg.invertScroll = (val == "true");
    }
    if (detail::findJsonKeyValue(json, "swapCommandAndControl", val)) {
        cfg.swapCommandAndControl = (val == "true");
    }
    if (detail::findJsonKeyValue(json, "syncClipboardToWindows", val)) {
        cfg.syncClipboardToWindows = (val == "true");
    }
    if (detail::findJsonKeyValue(json, "syncClipboardToMac", val)) {
        cfg.syncClipboardToMac = (val == "true");
    }
    if (detail::findJsonKeyValue(json, "enableCtrlAltDelSAS", val)) {
        cfg.enableCtrlAltDelSAS = (val == "true");
    }
    return cfg;
}

inline bool saveConfigToFile(const std::string& path, const AppConfig& cfg) {
    std::ofstream file(path, std::ios::out | std::ios::trunc);
    if (!file.is_open()) return false;
    file << "{\n"
         << "  \"udpDiscoveryPort\": " << cfg.udpDiscoveryPort << ",\n"
         << "  \"tcpControlPort\": " << cfg.tcpControlPort << ",\n"
         << "  \"udpInputPort\": " << cfg.udpInputPort << ",\n"
         << "  \"deviceName\": \"" << protocol::escapeJsonString(cfg.deviceName) << "\",\n"
         << "  \"macHost\": \"" << protocol::escapeJsonString(cfg.macHost) << "\",\n"
         << "  \"preferPhysicalLan\": " << (cfg.preferPhysicalLan ? "true" : "false") << ",\n"
         << "  \"mouseSensitivity\": " << cfg.mouseSensitivity << ",\n"
         << "  \"scrollSensitivity\": " << cfg.scrollSensitivity << ",\n"
         << "  \"invertScroll\": " << (cfg.invertScroll ? "true" : "false") << ",\n"
         << "  \"swapCommandAndControl\": " << (cfg.swapCommandAndControl ? "true" : "false") << ",\n"
         << "  \"syncClipboardToWindows\": " << (cfg.syncClipboardToWindows ? "true" : "false") << ",\n"
         << "  \"syncClipboardToMac\": " << (cfg.syncClipboardToMac ? "true" : "false") << ",\n"
         << "  \"enableCtrlAltDelSAS\": " << (cfg.enableCtrlAltDelSAS ? "true" : "false") << "\n"
         << "}\n";
    return file.good();
}

} // namespace dh
