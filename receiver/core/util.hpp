#pragma once
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <mutex>
#include <string>

namespace md {

/// Local monotonic time in microseconds.
inline int64_t nowMicros() {
    return std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
}

template <class... A> void log(const char *area, const char *format, A... args) {
    static std::mutex m;
    static const int64_t start = nowMicros();
    std::lock_guard lock(m);
    std::fprintf(stderr, "%8.3f [%s] ", (nowMicros() - start) / 1e6, area);
    if constexpr (sizeof...(args) == 0) std::fputs(format, stderr); else std::fprintf(stderr, format, args...);
    std::fputc('\n', stderr);
}
inline bool debugLogging() { static const bool on = std::getenv("MACDISPLAY_DEBUG") != nullptr; return on; }

/// Average over a reporting interval.
struct Meter {
    double sum = 0, peak = 0; int count = 0;
    void add(double v) { sum += v; peak = count ? (v > peak ? v : peak) : v; ++count; }
    double avg() const { return count ? sum / count : 0; }
};

} // namespace md
