// Unit tests for the receiver core. No framework: prints and returns non-zero on failure.
#include "assembler.hpp"
#include "pairing.hpp"
#include "store.hpp"

#include <algorithm>
#include <cstdio>
#include <filesystem>
#include <random>

static int failures = 0;
#define CHECK(x) do { if (!(x)) { std::printf("FAIL %s:%d  %s\n", __FILE__, __LINE__, #x); ++failures; } } while (0)

using Bytes = std::vector<uint8_t>;

static Bytes rtp(uint16_t seq, uint32_t ts, bool marker, Bytes payload) {
    Bytes p{0x80, uint8_t(102 | (marker ? 0x80 : 0)), uint8_t(seq >> 8), uint8_t(seq), uint8_t(ts >> 24), uint8_t(ts >> 16), uint8_t(ts >> 8), uint8_t(ts), 0, 0, 0, 1};
    p.insert(p.end(), payload.begin(), payload.end());
    return p;
}

/// A frame of `pieces` FU-A packets; keyframes start with an SPS packet.
static std::vector<Bytes> frame(uint16_t &seq, uint32_t ts, bool key, int pieces) {
    std::vector<Bytes> out;
    if (key) out.push_back(rtp(seq++, ts, false, {0x67, 1, 2, 3}));
    const uint8_t type = key ? 5 : 1;
    for (int i = 0; i < pieces; ++i)
        out.push_back(rtp(seq++, ts, i == pieces - 1, {uint8_t(0x60 | 28), uint8_t(type | (i == 0 ? 0x80 : 0) | (i == pieces - 1 ? 0x40 : 0)), uint8_t(i), 0xEE}));
    return out;
}

static void assemblerTests() {
    auto feed = [](md::FrameAssembler &a, const std::vector<Bytes> &ps, int64_t t) { for (auto &p : ps) a.push(p.data(), p.size(), t); };
    {   // In order, across sequence number wrap-around.
        md::FrameAssembler a; std::vector<md::VideoFrame> got; int nacks = 0;
        a.onFrame = [&](md::VideoFrame &&f) { got.push_back(std::move(f)); };
        a.onNack = [&](auto &) { ++nacks; };
        uint16_t seq = 65530;
        for (uint32_t i = 0; i < 10; ++i) feed(a, frame(seq, i * 1500, i == 0, 3), i);
        CHECK(got.size() == 10); CHECK(nacks == 0);
        const Bytes expected{0, 0, 0, 1, 0x67, 1, 2, 3, 0, 0, 0, 1, 0x65, 0, 0xEE, 1, 0xEE, 2, 0xEE};
        CHECK(got[0].data == expected); CHECK(got[9].rtp == 13500);
    }
    {   // Reordered and duplicated packets.
        md::FrameAssembler a; int got = 0; a.onFrame = [&](md::VideoFrame &&) { ++got; };
        uint16_t seq = 5; auto k = frame(seq, 0, true, 2), f = frame(seq, 1500, false, 6);
        feed(a, k, 0); std::reverse(f.begin(), f.end()); feed(a, f, 1); feed(a, f, 2);
        CHECK(got == 2); CHECK(a.lost == 0);
    }
    {   // A lost packet is requested, and the frame completes when it arrives.
        md::FrameAssembler a; int got = 0; std::vector<uint16_t> asked;
        a.onFrame = [&](md::VideoFrame &&) { ++got; }; a.onNack = [&](auto &l) { asked = l; };
        uint16_t seq = 5; feed(a, frame(seq, 0, true, 2), 0);
        auto f = frame(seq, 1500, false, 4), g = frame(seq, 3000, false, 2); const Bytes lost = f[1]; f.erase(f.begin() + 1);
        feed(a, f, 10); feed(a, g, 20);
        CHECK(got == 1); CHECK(asked == std::vector<uint16_t>{9});
        asked.clear(); a.tick(1000); CHECK(asked.empty()); a.tick(20'000); CHECK(asked.size() == 1);  // asks again, but not at once
        a.push(lost.data(), lost.size(), 21'000); CHECK(got == 3); CHECK(a.recovered == 1);
    }
    {   // Never recovered: nothing broken is delivered, a keyframe is requested and playback resumes.
        md::FrameAssembler a; std::vector<uint32_t> got; int requests = 0;
        a.onFrame = [&](md::VideoFrame &&f) { got.push_back(f.rtp); }; a.onKeyframeNeeded = [&] { ++requests; };
        uint16_t seq = 5; feed(a, frame(seq, 0, true, 2), 0);
        auto f = frame(seq, 1500, false, 4); f.erase(f.begin() + 1); feed(a, f, 10);
        a.tick(200'000); CHECK(requests >= 1);
        feed(a, frame(seq, 3000, false, 2), 210'000); CHECK(got.size() == 1);
        feed(a, frame(seq, 4500, true, 2), 220'000); feed(a, frame(seq, 6000, false, 2), 230'000);
        CHECK((got == std::vector<uint32_t>{0, 4500, 6000}));
    }
    {   // Garbage must not crash.
        md::FrameAssembler a; std::mt19937 r(1); a.onFrame = [](md::VideoFrame &&) {};
        for (int i = 0; i < 200'000; ++i) { Bytes b(r() % 60); for (auto &x : b) x = uint8_t(r()); if (!b.empty() && i % 2) b[0] = 0x80; a.push(b.data(), b.size(), i * 100); if (i % 50 == 0) a.tick(i * 100); }
    }
    {   // 5% random loss with retransmission: every frame arrives intact and in order.
        md::FrameAssembler a; std::mt19937 r(2); std::vector<uint32_t> got; std::vector<uint16_t> asked; std::map<uint16_t, Bytes> sent;
        a.onFrame = [&](md::VideoFrame &&f) { got.push_back(f.rtp); }; a.onNack = [&](auto &l) { asked.insert(asked.end(), l.begin(), l.end()); };
        uint16_t seq = 60000; int64_t t = 0;
        for (uint32_t i = 0; i < 2000; ++i, t += 16'000) {
            for (auto &p : frame(seq, i, i == 0, 20)) { sent[uint16_t(p[2] << 8 | p[3])] = p; if (i == 0 || r() % 20) a.push(p.data(), p.size(), t); }
            for (int round = 0; round < 3; ++round) { a.tick(t + round * 5000); auto l = std::move(asked); asked = {}; for (auto s : l) if (r() % 20) a.push(sent[s].data(), sent[s].size(), t + round * 5000); }
        }
        a.tick(t);
        CHECK(got.size() >= 1998); CHECK(std::is_sorted(got.begin(), got.end())); CHECK(a.lost == 0);
    }
}

int main() {
    // Same vectors as PairingTests.swift and receiver/web/test.mjs.
    const auto t = md::pairing::transcript("h", "r", "f1", "f2", "n1", "n2");
    CHECK(t == "4ee638709cd56d9d0474d6f3b80aed317312c1b1fc8aac0c58550206ddd1839a");
    CHECK(md::pairing::commitment("00ff", t, "host", 3, 482731) == "547ae202dee9ce75a9a9b072140afd2672a95e9404f3ae0bfbabf15dea338c16");
    CHECK(md::pairing::proof("abcd", t, "receiver") == "4ec604b297fb0b3893438f4cc4ffdfe7ad660267f4e695878d7fe68878e46c8c");
    std::string a = "a=fingerprint:sha-256 AB", b = "a=fingerprint:sha-256 CD";
    for (int i = 0; i < 31; ++i) { a += ":AB"; b += ":CD"; }
    CHECK(md::pairing::fingerprint("v=0\r\n" + a + "\r\n").size() == 64);
    CHECK(md::pairing::fingerprint(a + "\r\n" + b + "\r\n").empty());
    CHECK(md::pairing::fingerprint("v=0\r\n").empty());

    const auto dir = (std::filesystem::temp_directory_path() / ("mdtest-" + md::pairing::randomHex(4))).string();
    { md::Store s(dir); CHECK(s.id.size() == 32); s.setToken("host", "secret"); s.setLastHost("10.0.0.1"); }
    { md::Store s(dir); CHECK(s.token("host") == "secret"); CHECK(s.lastHost == "10.0.0.1"); s.setToken("host", ""); CHECK(s.token("host").empty()); }
#ifndef _WIN32
    CHECK((std::filesystem::status(dir + "/receiver.json").permissions() & std::filesystem::perms(077)) == std::filesystem::perms::none);
#endif
    std::filesystem::remove_all(dir);

    assemblerTests();
    std::printf(failures ? "%d receiver core checks FAILED\n" : "receiver core tests passed\n", failures);
    return failures ? 1 : 0;
}
