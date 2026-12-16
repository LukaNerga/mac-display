#include "assembler.hpp"

#include <algorithm>

namespace md {

static constexpr int64_t giveUpAfter = 120'000;   // Past this, a fresh keyframe is faster.
static constexpr size_t maxWaiting = 4096;
static const uint8_t startCode[4] = {0, 0, 0, 1};

void FrameAssembler::push(const uint8_t *p, size_t size, int64_t now) {
    if (size < 12 || p[0] >> 6 != 2) return;
    size_t header = 12 + size_t(p[0] & 15) * 4;
    if (p[0] & 0x10) {  // header extension
        if (size < header + 4) return;
        header += 4 + (size_t(p[header + 2]) << 8 | p[header + 3]) * 4;
    }
    size_t padding = p[0] & 0x20 ? p[size - 1] : 0;
    if (header + padding > size) return;
    const uint16_t seq16 = uint16_t(p[2] << 8 | p[3]);
    const uint32_t rtp = uint32_t(p[4]) << 24 | uint32_t(p[5]) << 16 | uint32_t(p[6]) << 8 | p[7];

    // Extend the 16-bit sequence number around the highest one seen.
    int64_t seq = highest_ < 0 ? 0x10000 + int64_t(seq16) : highest_ + int16_t(seq16 - uint16_t(highest_));
    if (highest_ < 0) next_ = seq;
    if (std::abs(seq - highest_) > 8192 && highest_ >= 0) {  // The stream restarted.
        waiting_.clear(); missing_.clear();
        needKeyframe_ = true;
        next_ = seq; highest_ = seq - 1;
    }
    if (seq < next_ || waiting_.count(seq)) return;  // late or duplicate
    ++received;
    if (missing_.erase(seq)) ++recovered;
    for (int64_t s = std::max(highest_ + 1, next_); highest_ >= 0 && s < seq; ++s) missing_[s] = {now, 0, 0};
    highest_ = std::max(highest_, seq);

    waiting_[seq] = {{p + header, p + size - padding}, rtp, (p[1] & 0x80) != 0, now};
    drain(now);
    if (waiting_.size() > maxWaiting) resync(now);
    if (!missing_.empty()) ask(now);
}

void FrameAssembler::tick(int64_t now) {
    if (!missing_.empty()) {
        if (now - missing_.begin()->second.since > giveUpAfter) resync(now);
        else ask(now);
    }
    if (needKeyframe_ && received && now - lastKeyframeRequest_ > 250'000) {
        lastKeyframeRequest_ = now;
        if (onKeyframeNeeded) onKeyframeNeeded();
    }
}

void FrameAssembler::ask(int64_t now) {
    std::vector<uint16_t> list;
    for (auto &[seq, m] : missing_) {
        if (m.asked && now - m.lastAsked < std::max<int64_t>(rtt_ * 3 / 2, 8'000)) continue;
        m.lastAsked = now;
        ++m.asked;
        list.push_back(uint16_t(seq));
        if (list.size() >= 256) break;
    }
    if (!list.empty() && onNack) onNack(list);
}

void FrameAssembler::resync(int64_t now) {
    lost += missing_.size();
    missing_.clear();
    needKeyframe_ = true;
    broken_ = false;
    frame_ = {};
    // Keep only a keyframe that has already started arriving, if there is one.
    auto it = waiting_.begin();
    while (it != waiting_.end() && !startsKeyframe(it->second)) ++it;
    waiting_.erase(waiting_.begin(), it);
    next_ = waiting_.empty() ? highest_ + 1 : waiting_.begin()->first;
    for (int64_t s = next_; s < highest_; ++s) if (!waiting_.count(s)) missing_[s] = {now, 0, 0};
    lastKeyframeRequest_ = now - 1'000'000;  // ask immediately
    if (waiting_.empty()) tick(now); else drain(now);
}

bool FrameAssembler::startsKeyframe(const Packet &p) {
    if (p.payload.empty()) return false;
    const int type = p.payload[0] & 31;
    if (type == 7) return true;  // The host puts SPS first in every keyframe.
    return type == 24 && p.payload.size() > 3 && (p.payload[3] & 31) == 7;
}

void FrameAssembler::drain(int64_t now) {
    for (auto it = waiting_.begin(); it != waiting_.end() && it->first == next_; it = waiting_.erase(it), ++next_) {
        const Packet &p = it->second;
        if (needKeyframe_) {
            if (!startsKeyframe(p)) continue;
            needKeyframe_ = false;
            frame_ = {};
        }
        if (!frame_.data.empty() && p.rtp != frame_.rtp) frame_ = {};  // Previous frame never finished.
        frame_.rtp = p.rtp;
        append(p);
        frame_.arrived = std::max(frame_.arrived, p.arrived);
        if (broken_) { broken_ = false; needKeyframe_ = true; frame_ = {}; continue; }
        if (p.marker) {
            VideoFrame done = std::move(frame_);
            frame_ = {};
            if (onFrame && !done.data.empty()) onFrame(std::move(done));
        }
    }
    (void)now;
}

void FrameAssembler::append(const Packet &packet) {
    const auto &p = packet.payload;
    auto &out = frame_.data;
    if (p.empty()) return;
    const int type = p[0] & 31;
    if (type >= 1 && type <= 23) {  // one whole NAL unit
        out.insert(out.end(), startCode, startCode + 4);
        out.insert(out.end(), p.begin(), p.end());
    } else if (type == 24) {        // STAP-A: several small NAL units
        for (size_t i = 1; i + 2 <= p.size();) {
            const size_t n = size_t(p[i]) << 8 | p[i + 1];
            i += 2;
            if (n == 0 || i + n > p.size()) { broken_ = true; return; }
            out.insert(out.end(), startCode, startCode + 4);
            out.insert(out.end(), p.begin() + long(i), p.begin() + long(i + n));
            i += n;
        }
    } else if (type == 28 && p.size() > 2) {  // FU-A: a piece of a large NAL unit
        if (p[1] & 0x80) {
            out.insert(out.end(), startCode, startCode + 4);
            out.push_back(uint8_t((p[0] & 0xE0) | (p[1] & 0x1F)));
        } else if (out.empty()) { broken_ = true; return; }
        out.insert(out.end(), p.begin() + 2, p.end());
    } else {
        broken_ = true;
    }
}

} // namespace md
