#include "decoder.hpp"
#include "util.hpp"

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavutil/hwcontext.h>
#include <libavutil/imgutils.h>
}

namespace md {

static constexpr size_t maxQueue = 8;  // 130 ms at 60 fps; normally 0 or 1.

#if defined(__APPLE__)
static constexpr AVHWDeviceType hwType = AV_HWDEVICE_TYPE_VIDEOTOOLBOX;
static constexpr AVPixelFormat hwFormat = AV_PIX_FMT_VIDEOTOOLBOX;
#elif defined(_WIN32)
static constexpr AVHWDeviceType hwType = AV_HWDEVICE_TYPE_D3D11VA;
static constexpr AVPixelFormat hwFormat = AV_PIX_FMT_D3D11;
#else
static constexpr AVHWDeviceType hwType = AV_HWDEVICE_TYPE_VAAPI;
static constexpr AVPixelFormat hwFormat = AV_PIX_FMT_VAAPI;
#endif

static AVPixelFormat chooseFormat(AVCodecContext *c, const AVPixelFormat *offered) {
    if (c->hw_device_ctx)
        for (auto *f = offered; *f != AV_PIX_FMT_NONE; ++f) if (*f == hwFormat) return *f;
    for (auto *f = offered; *f != AV_PIX_FMT_NONE; ++f)
        if (*f == AV_PIX_FMT_YUV420P || *f == AV_PIX_FMT_YUVJ420P) return *f;
    return AV_PIX_FMT_NONE;
}

Decoder::Decoder(bool allowHardware) : allowHardware_(allowHardware), thread_([this] { run(); }) {}

Decoder::~Decoder() {
    { std::lock_guard lock(mutex_); stop_ = true; }
    wake_.notify_all();
    thread_.join();
}

std::string Decoder::name() const { std::lock_guard lock(mutex_); return name_; }

void Decoder::push(VideoFrame &&frame) {
    bool behind = false;
    {
        std::lock_guard lock(mutex_);
        if (queue_.size() >= maxQueue) {
            // Too slow to keep up. Skip ahead to a new keyframe instead of growing the delay.
            queue_.clear();
            flush_ = behind = true;
        } else {
            queue_.push_back(std::move(frame));
        }
    }
    if (behind) { log("decoder", "too far behind, skipping to a new keyframe"); if (onKeyframeNeeded) onKeyframeNeeded(); }
    wake_.notify_one();
}

bool Decoder::open(bool hardware) {
    close();
    const AVCodec *codec = avcodec_find_decoder(AV_CODEC_ID_H264);
    if (!codec) { log("decoder", "this FFmpeg build has no H.264 decoder"); return false; }
    if (hardware && av_hwdevice_ctx_create(&device_, hwType, nullptr, nullptr, 0) < 0) {
        log("decoder", "no hardware decoder (%s)", av_hwdevice_get_type_name(hwType));
        return false;
    }
    context_ = avcodec_alloc_context3(codec);
    context_->get_format = chooseFormat;
    context_->flags |= AV_CODEC_FLAG_LOW_DELAY;
    // Frame threading would add one frame of delay per thread; slice threading adds none.
    context_->thread_type = FF_THREAD_SLICE;
    context_->thread_count = hardware ? 1 : int(std::min(8u, std::max(1u, std::thread::hardware_concurrency())));
    if (hardware) context_->hw_device_ctx = av_buffer_ref(device_);
    if (avcodec_open2(context_, codec, nullptr) < 0) { close(); return false; }
    std::lock_guard lock(mutex_);
    name_ = hardware ? av_hwdevice_get_type_name(hwType) : "software";
    log("decoder", "using %s decoding", name_.c_str());
    return true;
}

void Decoder::close() {
    avcodec_free_context(&context_);
    av_buffer_unref(&device_);
}

bool Decoder::decode(const VideoFrame &f) {
    const int64_t start = nowMicros();
    AVPacket *packet = av_packet_alloc();
    if (av_new_packet(packet, int(f.data.size())) < 0) { av_packet_free(&packet); return false; }
    std::copy(f.data.begin(), f.data.end(), packet->data);
    packet->pts = f.rtp;
    int status = avcodec_send_packet(context_, packet);
    av_packet_free(&packet);
    if (status < 0) return false;
    while (true) {
        std::shared_ptr<AVFrame> frame(av_frame_alloc(), [](AVFrame *p) { av_frame_free(&p); });
        status = avcodec_receive_frame(context_, frame.get());
        if (status == AVERROR(EAGAIN) || status == AVERROR_EOF) return true;
        if (status < 0) return false;
        // A frame the decoder had to invent because a reference is missing.
        if (frame->flags & AV_FRAME_FLAG_CORRUPT || frame->decode_error_flags) return false;
        const int64_t pts = frame->pts;
        if (frame->format == hwFormat) {
            std::shared_ptr<AVFrame> copy(av_frame_alloc(), [](AVFrame *p) { av_frame_free(&p); });
            if (av_hwframe_transfer_data(copy.get(), frame.get(), 0) < 0) return false;
            frame = copy;
        }
        Picture p;
        p.nv12 = frame->format == AV_PIX_FMT_NV12;
        if (!p.nv12 && frame->format != AV_PIX_FMT_YUV420P && frame->format != AV_PIX_FMT_YUVJ420P) return false;
        p.width = frame->width; p.height = frame->height;
        p.frame = std::move(frame);
        p.rtp = uint32_t(pts); p.arrived = f.arrived; p.decodeStart = start; p.decoded = nowMicros();
        if (onPicture) onPicture(std::move(p));
    }
}

void Decoder::run() {
    av_log_set_level(debugLogging() ? AV_LOG_WARNING : AV_LOG_QUIET);
    bool hardware = allowHardware_;
    if (!(hardware && open(true))) { hardware = false; open(false); }
    int failures = 0;
    while (true) {
        VideoFrame f;
        {
            std::unique_lock lock(mutex_);
            wake_.wait(lock, [this] { return stop_ || !queue_.empty() || flush_; });
            if (stop_) break;
            if (flush_) { flush_ = false; if (context_) avcodec_flush_buffers(context_); }
            if (queue_.empty()) continue;
            f = std::move(queue_.front());
            queue_.pop_front();
        }
        if (!context_) continue;
        if (decode(f)) { failures = 0; continue; }
        log("decoder", "could not decode a frame");
        if (hardware && ++failures >= 3) { log("decoder", "switching to software decoding"); hardware = false; open(false); failures = 0; }
        else avcodec_flush_buffers(context_);
        { std::lock_guard lock(mutex_); queue_.clear(); }
        if (onKeyframeNeeded) onKeyframeNeeded();
    }
    close();
}

} // namespace md
