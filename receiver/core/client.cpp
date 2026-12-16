#include "client.hpp"
#include "pairing.hpp"
#include "util.hpp"

#include <algorithm>
#include <nlohmann/json.hpp>
#include <rtc/rtc.hpp>

#ifndef _WIN32
#include <unistd.h>
#endif

using nlohmann::json;

namespace md {

#if defined(_WIN32)
static const char platform[] = "windows";
#elif defined(__APPLE__)
static const char platform[] = "macos";
#else
static const char platform[] = "linux";
#endif

static std::string deviceName() {
#ifdef _WIN32
    const char *n = std::getenv("COMPUTERNAME");
    return n ? n : "Windows PC";
#else
    char n[256] = "";
    gethostname(n, sizeof n - 1);
    return n[0] ? n : "receiver";
#endif
}

/// Feeds RTP packets to the assembler and sends its retransmission and keyframe requests as RTCP.
class Receiver : public rtc::MediaHandler {
public:
    Receiver(std::function<void(VideoFrame &&)> onFrame) {
        assembler_.onFrame = std::move(onFrame);
        assembler_.onNack = [this](const std::vector<uint16_t> &list) {
            auto m = rtc::make_message(rtc::RtcpNack::Size(unsigned(list.size())), rtc::Message::Control);
            auto *nack = reinterpret_cast<rtc::RtcpNack *>(m->data());
            unsigned count = 0; uint16_t pid = 0;
            for (uint16_t seq : list) nack->addMissingPacket(&count, &pid, seq);
            nack->preparePacket(ssrc_, count);
            m->resize(rtc::RtcpNack::Size(count));
            if (send_) send_(m);
        };
        assembler_.onKeyframeNeeded = [this] {
            log("stream", "asking for a keyframe");
            auto m = rtc::make_message(rtc::RtcpPli::Size(), rtc::Message::Control);
            reinterpret_cast<rtc::RtcpPli *>(m->data())->preparePacket(ssrc_);
            if (send_) send_(m);
        };
    }

    void incoming(rtc::message_vector &messages, const rtc::message_callback &send) override {
        const int64_t now = nowMicros();
        std::lock_guard lock(mutex_);
        send_ = send;
        for (auto &m : messages) {
            if (m->type == rtc::Message::Control || m->size() < 12) continue;
            auto *p = reinterpret_cast<const uint8_t *>(m->data());
            ssrc_ = uint32_t(p[8]) << 24 | uint32_t(p[9]) << 16 | uint32_t(p[10]) << 8 | p[11];
            bytes_ += m->size();
            assembler_.push(p, m->size(), now);
        }
        messages.clear();
    }

    void tick(int64_t rtt) { std::lock_guard lock(mutex_); assembler_.setRtt(rtt); assembler_.tick(nowMicros()); }
    void resync() { std::lock_guard lock(mutex_); assembler_.resync(nowMicros()); }
    /// After this no frame reaches the decoder, even if a packet is being handled right now.
    void detach() { std::lock_guard lock(mutex_); assembler_.onFrame = nullptr; }
    struct Counters { uint64_t bytes, received, recovered, lost; };
    Counters counters() { std::lock_guard lock(mutex_); return {bytes_, assembler_.received, assembler_.recovered, assembler_.lost}; }

private:
    std::mutex mutex_;
    FrameAssembler assembler_;
    rtc::message_callback send_;
    uint32_t ssrc_ = 0;
    uint64_t bytes_ = 0;
};

/// Everything that belongs to one connection attempt.
struct Client::Link {
    std::shared_ptr<rtc::WebSocket> ws;
    std::shared_ptr<rtc::PeerConnection> pc;
    std::shared_ptr<rtc::DataChannel> control, timing;
    std::shared_ptr<rtc::Track> track;
    std::shared_ptr<Receiver> receiver;
    std::unique_ptr<Decoder> decoder;
    std::string nonce = pairing::randomHex(16), hostID, hostNonce, hostPrint, transcript, token;
    bool known = false, authenticated = false, started = false, paired = false, controlOpen = false;
    int code = -1, round = -1;
    std::string secret, theirs;
    int64_t opened = nowMicros(), heard = nowMicros(), lastPing = 0, lastReport = 0;
    std::deque<std::pair<int64_t, int64_t>> probes;  // round trip, offset
    int64_t rtt = 5000;
    Receiver::Counters last{};
};

Client::Client(Store &store, bool allowHardware) : store_(store), allowHardware_(allowHardware) {
    rtc::InitLogger(debugLogging() ? rtc::LogLevel::Warning : rtc::LogLevel::None);
    thread_ = std::thread([this] { run(); });
}

Client::~Client() {
    disconnect();
    post([this] { std::lock_guard lock(mutex_); stop_ = true; });
    thread_.join();
}

void Client::post(std::function<void()> task) {
    { std::lock_guard lock(mutex_); tasks_.push_back(std::move(task)); }
    wake_.notify_one();
}

void Client::run() {
    int64_t nextTick = 0;
    while (true) {
        std::function<void()> task;
        {
            std::unique_lock lock(mutex_);
            wake_.wait_for(lock, std::chrono::milliseconds(5), [this] { return !tasks_.empty(); });
            if (stop_) return;
            if (!tasks_.empty()) { task = std::move(tasks_.front()); tasks_.pop_front(); }
        }
        if (task) {
            try { task(); } catch (const std::exception &e) { fail(e.what()); }
        }
        if (nowMicros() >= nextTick) { nextTick = nowMicros() + 5000; tick(); }
    }
}

void Client::set(State s, const std::string &message) {
    { std::lock_guard lock(mutex_); status_.state = s; status_.message = message; }
    if (onUpdate) onUpdate();
}

Status Client::status() const { std::lock_guard lock(mutex_); return status_; }
int64_t Client::clockOffset() const { std::lock_guard lock(mutex_); return offset_; }

bool Client::takePicture(Picture &out) {
    std::lock_guard lock(mutex_);
    if (!hasPicture_) return false;
    out = std::move(picture_);
    picture_ = {};
    hasPicture_ = false;
    return true;
}

// MARK: Commands from the user

void Client::connect(const std::string &address, int port) {
    post([=, this] {
        closeLink();
        address_ = address;
        port_ = port;
        open();
    });
}

void Client::disconnect() {
    post([this] {
        if (link_ && link_->controlOpen) { try { link_->control->send(json{{"t", "bye"}}.dump()); std::this_thread::sleep_for(std::chrono::milliseconds(30)); } catch (...) {} }
        closeLink();
        retryAt_ = 0;
        address_.clear();
        set(State::Idle, "");
    });
}

void Client::submitCode(int code) {
    post([=, this] {
        if (!link_ || link_->transcript.empty() || link_->authenticated) return;
        link_->code = code;
        set(State::Pairing, "Pairing...");
        commit(0);
    });
}

// MARK: Connection

void Client::open() {
    if (address_.empty()) return;
    retryAt_ = 0;
    auto link = link_ = std::make_shared<Link>();
    { std::lock_guard lock(mutex_); status_.address = address_; }
    if (status().state != State::Reconnecting) set(State::Connecting, "Connecting to " + address_ + "...");

    rtc::WebSocket::Configuration config;
    config.connectionTimeout = std::chrono::seconds(5);
    link->ws = std::make_shared<rtc::WebSocket>(config);
    // Callbacks only run while this link is still the current one.
    std::weak_ptr<Link> weak = link;
    auto guarded = [this, weak](std::function<void()> f) { post([this, weak, f = std::move(f)] { auto l = weak.lock(); if (l && l == link_) f(); }); };
    link->ws->onOpen([=, this] { guarded([this] {
        link_->ws->send(json{{"t", "hello"}, {"v", 1}, {"id", store_.id}, {"name", deviceName()}, {"platform", platform}, {"nonce", link_->nonce}, {"profile", "high"}}.dump());
    }); });
    link->ws->onMessage([=, this](auto data) { if (auto *text = std::get_if<std::string>(&data)) guarded([this, t = *text] { onSignal(t); }); });
    auto closed = [=, this] { guarded([this] { if (!link_->authenticated) fail("The Mac is not answering."); }); };
    link->ws->onClosed(closed);
    link->ws->onError([=](std::string) { closed(); });
    const bool v6 = address_.find(':') != std::string::npos;
    link->ws->open("ws://" + (v6 ? "[" + address_ + "]" : address_) + ":" + std::to_string(port_) + "/");
}

void Client::closeLink() {
    if (!link_) return;
    auto link = std::move(link_);
    link_ = nullptr;
    if (link->ws) { link->ws->resetCallbacks(); link->ws->close(); }
    if (link->pc) { link->pc->resetCallbacks(); link->pc->close(); }
    if (link->receiver) link->receiver->detach();
    link->decoder.reset();
    std::lock_guard lock(mutex_);
    picture_ = {};
    hasPicture_ = false;
    offset_ = 0;
    timings_.clear();
    bestNetwork_.clear();
    interval_ = {};
    status_.stats = {};
}

void Client::fail(const std::string &message, bool stop, int retryMs) {
    log("client", "%s", message.c_str());
    closeLink();
    if (stop) { retryAt_ = 0; set(State::Stopped, message); return; }
    retryAt_ = nowMicros() + int64_t(retryMs) * 1000;
    set(State::Reconnecting, message + " Reconnecting...");
}

void Client::onSignal(const std::string &text) {
    const json m = json::parse(text);
    const std::string type = m.value("t", "");
    auto &l = *link_;
    if (type == "hello" && !l.pc) {
        offer(text);
    } else if (type == "ok" && !l.transcript.empty()) {
        // Either side may be an impostor, so the Mac has to prove itself as well.
        const bool genuine = l.token.empty() ? l.paired : pairing::equal(m.value("proof", ""), pairing::proof(l.token, l.transcript, "host"));
        if (!genuine) return fail("This Mac could not prove its identity.", true);
        l.authenticated = true;
        l.heard = nowMicros();
        startIfReady();
    } else if (type == "commit") {
        if (l.code < 0 || m.at("i") != l.round || !l.theirs.empty()) return fail("Pairing failed.");
        l.theirs = m.at("c").get<std::string>();
        l.ws->send(json{{"t", "reveal"}, {"i", l.round}, {"n", l.secret}}.dump());
    } else if (type == "reveal") {
        if (l.code < 0 || m.at("i") != l.round || l.theirs.empty()) return fail("Pairing failed.");
        if (!pairing::equal(l.theirs, pairing::commitment(m.at("n").get<std::string>(), l.transcript, "host", l.round, l.code)))
            return fail("This Mac could not prove its identity.", true);
        if (l.round + 1 < pairing::rounds) commit(l.round + 1); else l.paired = true;
    } else if (type == "error") {
        const std::string code = m.value("code", ""), why = m.value("message", "Refused.");
        if (code == "not-trusted") { store_.setToken(l.hostID, ""); return fail(why, false, 50); }
        if (code == "bad-code") { pairNote_ = why; return fail(why, false, 50); }
        fail(why, code == "version");
    }
}

void Client::offer(const std::string &text) {
    const json m = json::parse(text);
    auto link = link_;
    std::weak_ptr<Link> weak = link;
    auto guarded = [this, weak](std::function<void()> f) { post([this, weak, f = std::move(f)] { auto l = weak.lock(); if (l && l == link_) f(); }); };
    link->hostID = m.at("id").get<std::string>();
    link->hostNonce = m.at("nonce").get<std::string>();
    link->known = m.value("known", false);
    const std::string sdp = m.at("sdp").get<std::string>();
    link->hostPrint = pairing::fingerprint(sdp);
    {
        std::lock_guard lock(mutex_);
        status_.hostName = m.value("name", address_);
        status_.width = m.value("width", 0); status_.height = m.value("height", 0); status_.fps = m.value("fps", 0);
    }

    rtc::Configuration config;  // No STUN or TURN servers: local network only.
    link->pc = std::make_shared<rtc::PeerConnection>(config);
    link->decoder = std::make_unique<Decoder>(allowHardware_);
    link->decoder->onPicture = [this](Picture &&p) {
        {
            std::lock_guard lock(mutex_);
            if (hasPicture_) ++interval_.dropped;  // The window was slower: keep only the newest.
            ++interval_.decoded;
            interval_.decode.add(double(p.decoded - p.decodeStart) / 1000);
            interval_.backlog.add(double(p.decodeStart - p.arrived) / 1000);
            picture_ = std::move(p);
            hasPicture_ = true;
        }
        if (onUpdate) onUpdate();
    };
    link->receiver = std::make_shared<Receiver>([decoder = link->decoder.get()](VideoFrame &&f) { decoder->push(std::move(f)); });
    // Posted, because the decoder thread must not wait for the network thread's lock.
    link->decoder->onKeyframeNeeded = [=, this] { guarded([this] { if (link_->receiver) link_->receiver->resync(); }); };

    link->pc->onTrack([=, this](std::shared_ptr<rtc::Track> track) {
        track->setMediaHandler(link->receiver);
        guarded([=, this] { link_->track = track; });
    });
    link->pc->onDataChannel([=, this](std::shared_ptr<rtc::DataChannel> channel) {
        if (channel->label() == "control") {
            channel->onMessage([=, this](auto data) { if (auto *t = std::get_if<std::string>(&data)) guarded([this, s = *t] { onControl(s); }); });
            channel->onClosed([=, this] { guarded([this] { fail("Connection lost."); }); });
            guarded([=, this] { link_->control = channel; link_->controlOpen = true; startIfReady(); });
        } else {
            channel->onMessage([=, this](auto data) {
                auto *t = std::get_if<std::string>(&data);
                if (!t) return;
                const json f = json::parse(*t, nullptr, false);
                if (!f.is_object()) return;
                std::lock_guard lock(mutex_);
                timings_.push_back({f.value("rtp", 0u), f.value("cap", int64_t(0)), f.value("enc1", int64_t(0))});
                interval_.encode.add(double(f.value("enc1", int64_t(0)) - f.value("enc0", int64_t(0))) / 1000);
                if (timings_.size() > 240) timings_.pop_front();
            });
            guarded([=, this] { link_->timing = channel; });
        }
    });
    link->pc->onStateChange([=, this](rtc::PeerConnection::State s) {
        if (s == rtc::PeerConnection::State::Failed || s == rtc::PeerConnection::State::Disconnected) guarded([this] { fail("Connection lost."); });
    });
    link->pc->onGatheringStateChange([=, this](rtc::PeerConnection::GatheringState s) {
        if (s != rtc::PeerConnection::GatheringState::Complete) return;
        guarded([this] {
            auto &l = *link_;
            if (!l.transcript.empty()) return;
            const std::string answer = std::string(*l.pc->localDescription());
            const std::string mine = pairing::fingerprint(answer);
            if (mine.empty() || l.hostPrint.empty()) return fail("Could not verify the connection.", true);
            l.transcript = pairing::transcript(l.hostID, store_.id, l.hostPrint, mine, l.hostNonce, l.nonce);
            l.ws->send(json{{"t", "answer"}, {"sdp", answer}}.dump());
            l.token = store_.token(l.hostID);
            if (l.known && !l.token.empty()) {
                l.ws->send(json{{"t", "auth"}, {"proof", pairing::proof(l.token, l.transcript, "receiver")}}.dump());
            } else {
                l.token.clear();
                set(State::NeedCode, pairNote_);
                pairNote_.clear();
            }
        });
    });
    link->pc->setRemoteDescription(rtc::Description(sdp, "offer"));
}

void Client::commit(int round) {
    auto &l = *link_;
    l.round = round;
    l.secret = pairing::randomHex(16);
    l.theirs.clear();
    l.ws->send(json{{"t", "commit"}, {"i", round}, {"c", pairing::commitment(l.secret, l.transcript, "receiver", round, l.code)}}.dump());
}

void Client::startIfReady() {
    auto &l = *link_;
    if (l.started || !l.authenticated || !l.controlOpen) return;
    l.started = true;
    l.lastReport = nowMicros();
    l.control->send(json{{"t", "ready"}}.dump());
    store_.setLastHost(address_ + (port_ == 47801 ? "" : ":" + std::to_string(port_ - 1)));
    log("client", "connected to %s at %s", status().hostName.c_str(), address_.c_str());
    set(State::Streaming, "");
}

void Client::onControl(const std::string &text) {
    const json m = json::parse(text);
    const std::string type = m.value("t", "");
    auto &l = *link_;
    const int64_t now = nowMicros();
    l.heard = now;
    if (type == "pong") {
        const int64_t sent = m.at("sent").get<int64_t>(), rtt = now - sent;
        l.rtt = rtt;
        l.probes.emplace_back(rtt, m.at("host").get<int64_t>() - (sent + now) / 2);
        if (l.probes.size() > 60) l.probes.pop_front();
        std::lock_guard lock(mutex_);
        offset_ = std::min_element(l.probes.begin(), l.probes.end())->second;  // fastest trip is the most accurate
        status_.stats.rtt = double(rtt) / 1000;
    } else if (type == "token" && l.paired) {
        store_.setToken(l.hostID, m.at("token").get<std::string>());
    } else if (type == "config") {
        std::lock_guard lock(mutex_);
        status_.width = m.value("width", 0); status_.height = m.value("height", 0); status_.fps = m.value("fps", 0);
    } else if (type == "bye") {
        const std::string why = m.value("reason", "");
        if (why == "not-trusted") store_.setToken(l.hostID, "");
        fail(why == "stopped" ? "The Mac stopped sharing." : why == "replaced" ? "Another receiver took over." : why == "not-trusted" ? "This device was removed on the Mac." : "Disconnected by the Mac.", why != "stopped");
    }
}

// MARK: Timers and statistics

void Client::tick() {
    const int64_t now = nowMicros();
    if (!link_) { if (retryAt_ && now >= retryAt_) open(); return; }
    auto &l = *link_;
    if (l.authenticated && now - l.heard > 4'000'000) return fail("Connection lost.");
    if (l.transcript.empty() && now - l.opened > 8'000'000) return fail("The Mac is not answering.");
    if (l.receiver) l.receiver->tick(l.rtt);
    if (!l.started) return;
    if (now - l.lastPing > (l.probes.size() < 10 ? 50'000 : 500'000)) {
        l.lastPing = now;
        l.control->send(json{{"t", "ping"}, {"sent", now}}.dump());
    }
    if (now - l.lastReport >= 1'000'000) report();
}

void Client::presented(const Picture &p, int64_t when) {
    std::lock_guard lock(mutex_);
    ++interval_.shown;
    interval_.render.add(double(when - p.decoded) / 1000);
    if (!offset_) return;
    auto t = std::find_if(timings_.rbegin(), timings_.rend(), [&](auto &x) { return x.rtp == p.rtp; });
    if (t == timings_.rend()) return;
    interval_.latency.add(double(when + offset_ - t->captured) / 1000);
    const double network = double(p.arrived + offset_ - t->encoded) / 1000;
    interval_.network.add(network);
    interval_.bestNetwork = std::min(interval_.bestNetwork, network);
}

void Client::report() {
    auto &l = *link_;
    const int64_t now = nowMicros();
    const double seconds = double(now - l.lastReport) / 1e6;
    l.lastReport = now;
    const auto c = l.receiver->counters();
    const auto received = c.received - l.last.received, recovered = c.recovered - l.last.recovered, lost = c.lost - l.last.lost;
    Stats s;
    {
        std::lock_guard lock(mutex_);
        auto &i = interval_;
        if (i.network.n) { bestNetwork_.push_back(i.bestNetwork); if (bestNetwork_.size() > 30) bestNetwork_.pop_front(); }
        s.fps = i.decoded / seconds;
        s.mbps = double(c.bytes - l.last.bytes) * 8 / seconds / 1e6;
        s.latency = i.latency.avg(); s.encode = i.encode.avg(); s.network = i.network.avg(); s.decode = i.decode.avg(); s.render = i.render.avg();
        s.backlog = i.backlog.avg();
        s.rtt = double(l.rtt) / 1000;
        // Packets that arrived only after being sent again were lost on the network too.
        s.loss = received + lost ? double(recovered + lost) / double(received + lost) : 0;
        s.queue = i.network.n ? i.network.avg() - *std::min_element(bestNetwork_.begin(), bestNetwork_.end()) : 0;
        s.dropped = i.dropped; s.recovered = c.recovered;
        s.width = status_.width; s.height = status_.height;
        s.decoder = l.decoder->name();
        interval_ = {};
        status_.stats = s;
    }
    l.last = c;
    l.control->send(json{{"t", "stats"}, {"fps", s.fps}, {"latency", s.latency}, {"network", s.network}, {"decode", s.decode}, {"render", s.render},
                         {"rtt", s.rtt}, {"loss", s.loss}, {"queue", s.queue}, {"dropped", s.dropped}, {"backlog", s.backlog}}.dump());
    if (debugLogging())
        log("stats", "%.0f fps %.1f Mbps latency %.1f (encode %.1f network %.1f decode %.1f render %.1f) rtt %.1f ms loss %.2f%% dropped %d %s",
            s.fps, s.mbps, s.latency, s.encode, s.network, s.decode, s.render, s.rtt, s.loss * 100, s.dropped, s.decoder.c_str());
    if (onUpdate) onUpdate();
}

} // namespace md
