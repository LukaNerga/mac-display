#pragma once
#include <cstddef>
#include <cstdint>
#include <functional>
#include <map>
#include <vector>

namespace md {

struct VideoFrame {
    std::vector<uint8_t> data;  // One H.264 access unit with start codes
    uint32_t rtp = 0;
    int64_t arrived = 0;        // When its last packet arrived (local microseconds)
};

/// Turns RTP packets (RFC 6184) into complete H.264 frames in order.
/// Missing packets are requested again; if they do not come in time, everything up to the
/// next keyframe is skipped, because H.264 frames cannot be decoded with a hole before them.
class FrameAssembler {
public:
    std::function<void(VideoFrame &&)> onFrame;
    std::function<void(const std::vector<uint16_t> &)> onNack;
    std::function<void()> onKeyframeNeeded;

    void push(const uint8_t *packet, size_t size, int64_t now);
    /// Call every few milliseconds: repeats requests and gives up on lost packets.
    void tick(int64_t now);
    void setRtt(int64_t micros) { rtt_ = micros; }
    /// Drop everything until the next keyframe (also used after a decoder error).
    void resync(int64_t now);

    uint64_t received = 0, recovered = 0, lost = 0;

private:
    struct Packet { std::vector<uint8_t> payload; uint32_t rtp; bool marker; int64_t arrived; };
    struct Missing { int64_t since, lastAsked; int asked; };

    void drain(int64_t now);
    void append(const Packet &p);
    void ask(int64_t now);
    static bool startsKeyframe(const Packet &p);

    std::map<int64_t, Packet> waiting_;
    std::map<int64_t, Missing> missing_;
    int64_t next_ = -1, highest_ = -1;
    int64_t rtt_ = 5000, lastKeyframeRequest_ = -1'000'000;
    bool needKeyframe_ = true, broken_ = false;
    VideoFrame frame_;
};

} // namespace md
