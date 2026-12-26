#pragma once

#if defined(_WIN32)

#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#include <windows.h>

#include <algorithm>
#include <cctype>
#include <cstdint>
#include <optional>
#include <string>
#include <vector>

#include "DesktopHelper.h"

namespace dh {

struct PhysicalLanInterface {
    std::string adapterName;
    std::string ipString;
    uint32_t ipHostOrder = 0;
    uint32_t maskHostOrder = 0;
    uint32_t interfaceIndex = 0;
    bool isWifi = false;
};

class LanHelper {
public:
    /// Enumerates active physical Ethernet/Wi-Fi IPv4 interfaces, filtering out VPN/tunnel/VM adapters.
    static std::vector<PhysicalLanInterface> enumeratePhysicalLanInterfaces() {
        std::vector<PhysicalLanInterface> result;

        ULONG bufLen = 16 * 1024;
        std::vector<uint8_t> buffer(bufLen);
        ULONG flags = GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER;

        ULONG ret = GetAdaptersAddresses(AF_INET, flags, nullptr,
                                         reinterpret_cast<PIP_ADAPTER_ADDRESSES>(buffer.data()), &bufLen);
        if (ret == ERROR_BUFFER_OVERFLOW) {
            buffer.resize(bufLen);
            ret = GetAdaptersAddresses(AF_INET, flags, nullptr,
                                       reinterpret_cast<PIP_ADAPTER_ADDRESSES>(buffer.data()), &bufLen);
        }
        if (ret != NO_ERROR) {
            return result;
        }

        for (auto* adapter = reinterpret_cast<PIP_ADAPTER_ADDRESSES>(buffer.data());
             adapter != nullptr;
             adapter = adapter->Next) {
            if (adapter->OperStatus != IfOperStatusUp) continue;
            if (adapter->TunnelType != TUNNEL_TYPE_NONE) continue;
            if (adapter->IfType != IF_TYPE_ETHERNET_CSMACD && adapter->IfType != IF_TYPE_IEEE80211) {
                continue;
            }

            std::string desc = adapter->Description ? wideToUtf8(adapter->Description) : "";
            std::string friendly = adapter->FriendlyName ? wideToUtf8(adapter->FriendlyName) : "";
            if (isVirtualOrVpnAdapter(desc) || isVirtualOrVpnAdapter(friendly)) {
                continue;
            }

            for (auto* unicast = adapter->FirstUnicastAddress; unicast != nullptr; unicast = unicast->Next) {
                if (!unicast->Address.lpSockaddr || unicast->Address.lpSockaddr->sa_family != AF_INET) {
                    continue;
                }
                auto* sin = reinterpret_cast<sockaddr_in*>(unicast->Address.lpSockaddr);
                uint32_t ipHost = ntohl(sin->sin_addr.s_addr);

                // Skip loopback (127.0.0.0/8) and link-local APIPA (169.254.0.0/16)
                if ((ipHost >> 24) == 127 || (ipHost >> 16) == 0xA9FE) {
                    continue;
                }

                uint8_t prefixLen = unicast->OnLinkPrefixLength;
                uint32_t maskHost = (prefixLen == 0) ? 0u : (prefixLen >= 32 ? 0xFFFFFFFFu : (~0u << (32 - prefixLen)));

                char ipBuf[INET_ADDRSTRLEN]{};
                if (!inet_ntop(AF_INET, &sin->sin_addr, ipBuf, sizeof(ipBuf))) continue;

                PhysicalLanInterface info;
                info.adapterName = !friendly.empty() ? friendly : desc;
                info.ipString = ipBuf;
                info.ipHostOrder = ipHost;
                info.maskHostOrder = maskHost;
                info.interfaceIndex = adapter->IfIndex;
                info.isWifi = (adapter->IfType == IF_TYPE_IEEE80211);
                result.push_back(std::move(info));
            }
        }
        return result;
    }

    /// Finds the physical LAN interface that shares a subnet with `targetIPv4` (if any).
    /// Binding an outbound socket to this local IP ensures traffic goes directly through the
    /// local router instead of entering a VPN tunnel.
    static std::optional<PhysicalLanInterface> findPhysicalInterfaceForTarget(const std::string& targetIPv4) {
        in_addr targetAddr{};
        if (inet_pton(AF_INET, targetIPv4.c_str(), &targetAddr) != 1) {
            return std::nullopt;
        }
        const uint32_t targetHost = ntohl(targetAddr.s_addr);
        auto interfaces = enumeratePhysicalLanInterfaces();

        // First pass: exact subnet match on a physical LAN adapter
        for (const auto& iface : interfaces) {
            if (iface.maskHostOrder != 0 &&
                (iface.ipHostOrder & iface.maskHostOrder) == (targetHost & iface.maskHostOrder)) {
                return iface;
            }
        }

        // Second pass: if target is RFC1918 private LAN (192.168/16, 10/8, 172.16/12) and we have a physical NIC
        if (isPrivateLanIPv4(targetHost) && !interfaces.empty()) {
            return interfaces.front();
        }
        return std::nullopt;
    }

    /// Resolves a hostname (e.g. "MacBook.local") or IPv4 string to an IPv4 address string.
    static std::optional<std::string> resolveIPv4(const std::string& host) {
        if (host.empty()) return std::nullopt;

        in_addr direct{};
        if (inet_pton(AF_INET, host.c_str(), &direct) == 1) {
            return host;
        }

        addrinfo hints{};
        hints.ai_family = AF_INET;
        hints.ai_socktype = SOCK_STREAM;
        addrinfo* res = nullptr;
        if (getaddrinfo(host.c_str(), nullptr, &hints, &res) != 0 || !res) {
            return std::nullopt;
        }

        std::optional<std::string> bestLan;
        std::optional<std::string> firstAny;
        for (auto* p = res; p != nullptr; p = p->ai_next) {
            if (p->ai_family != AF_INET || !p->ai_addr) continue;
            auto* sin = reinterpret_cast<sockaddr_in*>(p->ai_addr);
            char ipBuf[INET_ADDRSTRLEN]{};
            if (!inet_ntop(AF_INET, &sin->sin_addr, ipBuf, sizeof(ipBuf))) continue;
            std::string ipStr(ipBuf);
            if (!firstAny.has_value()) firstAny = ipStr;
            if (isPrivateLanIPv4(ntohl(sin->sin_addr.s_addr))) {
                bestLan = ipStr;
                break;
            }
        }
        freeaddrinfo(res);
        return bestLan.has_value() ? bestLan : firstAny;
    }

    static bool isPrivateLanIPv4(uint32_t ipHost) {
        const uint32_t a = (ipHost >> 24) & 0xFF;
        const uint32_t b = (ipHost >> 16) & 0xFF;
        if (a == 10) return true;
        if (a == 192 && b == 168) return true;
        if (a == 172 && b >= 16 && b <= 31) return true;
        return false;
    }

    static std::string formatLocalLanSummary() {
        auto list = enumeratePhysicalLanInterfaces();
        if (list.empty()) return "未偵測到實體區網介面";
        std::string out;
        for (size_t i = 0; i < list.size(); ++i) {
            if (i > 0) out += ", ";
            out += list[i].ipString + " (" + list[i].adapterName + ")";
        }
        return out;
    }

private:
    static bool isVirtualOrVpnAdapter(const std::string& rawName) {
        std::string lower = rawName;
        std::transform(lower.begin(), lower.end(), lower.begin(),
                       [](unsigned char c) { return static_cast<char>(std::tolower(c)); });

        static constexpr const char* kBlockedKeywords[] = {
            "vpn", "wintun", "wireguard", "tap-windows", "tap-nord", "openvpn",
            "nordlynx", "surfshark", "expressvpn", "protonvpn", "mullvad",
            "clash", "mihomo", "sing-box", "v2ray", "tailscale", "zerotier",
            "hamachi", "radmin", "vmware", "virtualbox", "hyper-v", "vethernet",
            "virtual ethernet", "virtual adapter", "virtual miniport", "wan miniport",
            "loopback", "bluetooth", "wsl", "docker", "tunnel", "fortinet", "forti",
            "cisco", "anyconnect", "globalprotect", "pango", "pulse secure", "ivanti",
            "juniper", "softether", "ssl", "l2tp", "ikev2", "sstp", "cloudflare warp",
            "npcap", "km-test"
        };
        for (const char* kw : kBlockedKeywords) {
            if (lower.find(kw) != std::string::npos) {
                return true;
            }
        }
        return false;
    }
};

} // namespace dh

#endif // _WIN32
