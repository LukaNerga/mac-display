#include "discovery.hpp"
#include "util.hpp"

#ifdef _WIN32
#include <winsock2.h>
#include <iphlpapi.h>
#include <ws2tcpip.h>
#else
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netdb.h>
#include <poll.h>
#endif
#include <mdns.h>

#include <algorithm>
#include <cstring>

namespace md {

static const char service[] = "_macdisplay._tcp.local.";

static std::vector<sockaddr_in> localAddresses() {
    std::vector<sockaddr_in> out;
#ifdef _WIN32
    ULONG size = 32768;
    std::vector<char> buffer(size);
    auto *list = reinterpret_cast<IP_ADAPTER_ADDRESSES *>(buffer.data());
    if (GetAdaptersAddresses(AF_INET, GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_DNS_SERVER, nullptr, list, &size) != NO_ERROR) return out;
    for (auto *a = list; a; a = a->Next)
        if (a->OperStatus == IfOperStatusUp)
            for (auto *u = a->FirstUnicastAddress; u; u = u->Next) out.push_back(*reinterpret_cast<sockaddr_in *>(u->Address.lpSockaddr));
#else
    ifaddrs *list = nullptr;
    if (getifaddrs(&list) != 0) return out;
    for (auto *i = list; i; i = i->ifa_next)
        if (i->ifa_addr && i->ifa_addr->sa_family == AF_INET && (i->ifa_flags & IFF_UP) && (i->ifa_flags & IFF_MULTICAST))
            out.push_back(*reinterpret_cast<sockaddr_in *>(i->ifa_addr));
    freeifaddrs(list);
#endif
    return out;
}

struct Answer { FoundHost host; std::string instance; bool complete = false; };

/// One response packet carries PTR, SRV and TXT together.
static int onRecord(int, const sockaddr *from, size_t, mdns_entry_type_t, uint16_t, uint16_t type, uint16_t, uint32_t ttl,
                    const void *data, size_t size, size_t nameOffset, size_t, size_t offset, size_t length, void *user) {
    auto &answer = *static_cast<Answer *>(user);
    char buffer[256];
    if (from->sa_family == AF_INET) {
        char ip[INET_ADDRSTRLEN];
        // The address that answered is, by definition, reachable on this link.
        inet_ntop(AF_INET, &reinterpret_cast<const sockaddr_in *>(from)->sin_addr, ip, sizeof ip);
        answer.host.address = ip;
    }
    if (type == MDNS_RECORDTYPE_PTR && ttl > 0) {
        size_t at = nameOffset;
        const mdns_string_t owner = mdns_string_extract(data, size, &at, buffer, sizeof buffer);
        if (std::string(owner.str, owner.length) != service) return 0;
        const mdns_string_t name = mdns_record_parse_ptr(data, size, offset, length, buffer, sizeof buffer);
        answer.instance = std::string(name.str, name.length);
        const auto end = answer.instance.find(std::string(".") + service);
        answer.host.name = answer.instance.substr(0, end);
        answer.complete = true;
    } else if (type == MDNS_RECORDTYPE_TXT) {
        mdns_record_txt_t txt[16];
        const size_t n = mdns_record_parse_txt(data, size, offset, length, txt, 16);
        for (size_t i = 0; i < n; ++i) {
            const std::string key(txt[i].key.str, txt[i].key.length), value(txt[i].value.str, txt[i].value.length);
            const int number = std::atoi(value.c_str());
            if (key == "id") answer.host.id = value;
            else if (key == "sig" && number > 0 && number < 65536) answer.host.signalPort = number;
            else if (key == "w") answer.host.width = number;
            else if (key == "h") answer.host.height = number;
            else if (key == "fps") answer.host.fps = number;
        }
    }
    return 0;
}

Discovery::Discovery() : thread_([this] { run(); }) {}
Discovery::~Discovery() { stop_ = true; thread_.join(); }

std::vector<FoundHost> Discovery::hosts() const {
    std::lock_guard lock(mutex_);
    std::vector<FoundHost> out;
    for (auto &[id, h] : hosts_) out.push_back(h);
    std::sort(out.begin(), out.end(), [](auto &a, auto &b) { return a.name < b.name; });
    return out;
}

void Discovery::run() {
#ifdef _WIN32
    WSADATA data;
    WSAStartup(MAKEWORD(2, 2), &data);
#endif
    std::vector<char> buffer(4096);
    while (!stop_) {
        // Interfaces come and go (cable plugged in, Wi-Fi changed), so open fresh sockets each round.
        std::vector<int> sockets;
        for (auto a : localAddresses()) {
            a.sin_port = 0;
            const int s = mdns_socket_open_ipv4(&a);
            if (s < 0) continue;
            if (mdns_query_send(s, MDNS_RECORDTYPE_PTR, service, sizeof service - 1, buffer.data(), buffer.size(), 0) == 0) sockets.push_back(s);
            else mdns_socket_close(s);
        }
        const int64_t until = nowMicros() + 2'000'000;
        while (!stop_ && nowMicros() < until) {
            fd_set set;
            FD_ZERO(&set);
            int top = 0;
            for (int s : sockets) { FD_SET(s, &set); top = std::max(top, s + 1); }
            timeval wait{0, 100'000};
            if (sockets.empty()) { std::this_thread::sleep_for(std::chrono::milliseconds(100)); continue; }
            if (select(top, &set, nullptr, nullptr, &wait) <= 0) continue;
            for (int s : sockets) {
                if (!FD_ISSET(s, &set)) continue;
                Answer answer;
                mdns_query_recv(s, buffer.data(), buffer.size(), onRecord, &answer, 0);
                if (!answer.complete || answer.host.address.empty()) continue;
                answer.host.seen = nowMicros();
                const std::string key = answer.host.id.empty() ? answer.instance : answer.host.id;
                std::lock_guard lock(mutex_);
                auto known = hosts_.find(key);
                // With several routes, keep the wired link-local or first-seen address stable while it still answers.
                if (known != hosts_.end() && known->second.address != answer.host.address && answer.host.seen - known->second.seen < 5'000'000) continue;
                if (known == hosts_.end()) log("discovery", "found %s at %s", answer.host.name.c_str(), answer.host.address.c_str());
                hosts_[key] = answer.host;
            }
        }
        for (int s : sockets) mdns_socket_close(s);
        std::lock_guard lock(mutex_);
        for (auto it = hosts_.begin(); it != hosts_.end();) {
            if (nowMicros() - it->second.seen > 8'000'000) { log("discovery", "lost %s", it->second.name.c_str()); it = hosts_.erase(it); }
            else ++it;
        }
    }
}

} // namespace md
