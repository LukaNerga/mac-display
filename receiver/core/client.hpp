#pragma once
#include "assembler.hpp"
#include "decoder.hpp"
#include "store.hpp"

#include <condition_variable>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>

namespace rtc { class WebSocket; class PeerConnection; class DataChannel; class Track; }

namespace md {

enum class State { Idle, Connecting, NeedCode, Pairing, Streaming, Reconnecting, Stopped };

struct Stats {
    double fps = 0, mbps = 0, latency = 0, encode = 0, network = 0, decode = 0, render = 0, rtt = 0, loss = 0, queue = 0, backlog = 0;
    int dropped = 0, width = 0, height = 0;
    uint64_t recovered = 0;
    std::string decoder;
};

struct Status {
    State state = State::Idle;
    std::string message, hostName, address;
    int width = 0, height = 0, fps = 0;
    Stats stats;
};

/// Connects to a host, keeps the connection alive and delivers decoded pictures.
/// Has no user interface and nothing platform-specific. All state lives on one thread;
/// library callbacks post to it.
class Client {
public:
    Client(Store &store, bool allowHardware);
    ~Client();

    void connect(const std::string &address, int signalPort = 47801);
    void disconnect();
    void submitCode(int code);
    Status status() const;

    /// Newest decoded picture, or empty when there is none since the last call.
    /// Called from the decoder thread's perspective as a one-slot mailbox: old pictures are replaced.
    bool takePicture(Picture &out);
    /// Wakes the window when a picture or a status change arrives. Called on internal threads.
    std::function<void()> onUpdate;
    /// The window reports when a picture reached the screen, for the statistics.
    void presented(const Picture &p, int64_t when);
    /// Host clock minus local clock in microseconds; 0 until measured.
    int64_t clockOffset() const;

private:
    struct Link;
    void post(std::function<void()> task);
    void run();
    void tick();
    void open();
    void closeLink();
    void fail(const std::string &message, bool stop = false, int retryMs = 1500);
    void set(State s, const std::string &message);
    void onSignal(const std::string &text);
    void onControl(const std::string &text);
    void offer(const std::string &text);
    void commit(int round);
    void startIfReady();
    void report();

    Store &store_;
    const bool allowHardware_;
    std::string address_;
    int port_ = 47801;
    std::shared_ptr<Link> link_;
    int64_t retryAt_ = 0;
    std::string pairNote_;

    mutable std::mutex mutex_;  // guards everything below
    std::condition_variable wake_;
    std::deque<std::function<void()>> tasks_;
    bool stop_ = false;
    Status status_;
    Picture picture_;
    bool hasPicture_ = false;
    int64_t offset_ = 0;
    struct Interval {
        int shown = 0, decoded = 0, dropped = 0; uint64_t bytes = 0;
        struct { double sum = 0; int n = 0; double avg() const { return n ? sum / n : 0; } void add(double v) { sum += v; ++n; } } latency, network, decode, render, encode, backlog;
        double bestNetwork = 1e18;
    } interval_;
    struct Timing { uint32_t rtp; int64_t captured, encoded; };
    std::deque<Timing> timings_;
    std::deque<double> bestNetwork_;

    std::thread thread_;
};

} // namespace md
