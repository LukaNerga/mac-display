#pragma once
#include <atomic>
#include <cstdint>
#include <map>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace md {

struct FoundHost {
    std::string id, name, address;
    int signalPort = 47801, width = 0, height = 0, fps = 0;
    int64_t seen = 0;
};

/// Finds hosts with mDNS / DNS-SD (_macdisplay._tcp) on every network interface, including
/// link-local 169.254.x.x addresses on a direct cable.
class Discovery {
public:
    Discovery();
    ~Discovery();
    std::vector<FoundHost> hosts() const;

private:
    void run();
    std::atomic<bool> stop_{false};
    mutable std::mutex mutex_;
    std::map<std::string, FoundHost> hosts_;
    std::thread thread_;
};

} // namespace md
