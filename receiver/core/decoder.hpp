#pragma once
#include "assembler.hpp"
#include <condition_variable>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <string>
#include <thread>

struct AVFrame;
struct AVCodecContext;
struct AVBufferRef;
struct AVPacket;

namespace md {

/// A decoded picture in system memory: NV12 or planar YUV 4:2:0, BT.709 limited range.
struct Picture {
    std::shared_ptr<AVFrame> frame;
    int width = 0, height = 0;
    bool nv12 = false;
    uint32_t rtp = 0;
    int64_t arrived = 0, decodeStart = 0, decoded = 0;
};

/// Decodes on its own thread with the platform's hardware decoder when there is one:
/// VAAPI on Linux, VideoToolbox on macOS, D3D11VA on Windows. Falls back to software.
class Decoder {
public:
    std::function<void(Picture &&)> onPicture;
    std::function<void()> onKeyframeNeeded;

    explicit Decoder(bool allowHardware);
    ~Decoder();
    void push(VideoFrame &&frame);
    std::string name() const;

private:
    void run();
    bool open(bool hardware);
    void close();
    bool decode(const VideoFrame &f);

    bool allowHardware_;
    mutable std::mutex mutex_;
    std::condition_variable wake_;
    std::deque<VideoFrame> queue_;
    bool stop_ = false, flush_ = false;
    std::string name_ = "starting";
    AVCodecContext *context_ = nullptr;
    AVBufferRef *device_ = nullptr;
    std::thread thread_;
};

} // namespace md
