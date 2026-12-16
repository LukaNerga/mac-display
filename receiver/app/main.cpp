// Mac Display Receiver: one SDL2 window for Linux, Windows and macOS.
#include "../core/barcode.hpp"
#include "../core/client.hpp"
#include "../core/discovery.hpp"
#include "../core/util.hpp"

#include <SDL.h>
#include <algorithm>
#include <atomic>
#include <csignal>
#include <cstring>
#include <imgui.h>
#include <imgui_impl_sdl2.h>
#include <imgui_impl_sdlrenderer2.h>

#ifndef APIENTRY
#define APIENTRY
#endif

extern "C" {
#include <libavutil/frame.h>
}

namespace {

std::atomic<bool> quitRequested{false};

struct Options {
    std::string host, config, screenshot;
    int port = 47800, code = -1;
    double seconds = 0;
    bool fullscreen = false, stats = false, headless = false, list = false, software = false;
    int vsync = -1;  // -1: only where the picture would tear without it
};

const char usage[] =
    "Usage: macdisplay-receiver [options]\n"
    "  --host ADDRESS   connect to this Mac right away\n"
    "  --port N         host port (default 47800)\n"
    "  --code 123456    pairing code, for scripts\n"
    "  --fullscreen     start fullscreen\n"
    "  --stats          show statistics\n"
    "  --software       do not use hardware decoding\n"
    "  --vsync, --no-vsync   override the default (on for X11, where pictures can tear; off elsewhere)\n"
    "  --list           print the Macs found on the network and exit\n"
    "  --headless       no window: receive, decode and print measurements\n"
    "  --seconds N      exit after N seconds\n"
    "  --config DIR     where to keep pairing data\n"
    "  --screenshot F   save the window as BMP before exiting\n";

bool parse(int argc, char **argv, Options &o) {
    for (int i = 1; i < argc; ++i) {
        const std::string a = argv[i];
        auto value = [&]() -> const char * { if (i + 1 >= argc) { std::fprintf(stderr, "%s needs a value\n", a.c_str()); std::exit(2); } return argv[++i]; };
        if (a == "--host") o.host = value();
        else if (a == "--port") o.port = std::atoi(value());
        else if (a == "--code") o.code = std::atoi(value());
        else if (a == "--seconds") o.seconds = std::atof(value());
        else if (a == "--config") o.config = value();
        else if (a == "--screenshot") o.screenshot = value();
        else if (a == "--fullscreen") o.fullscreen = true;
        else if (a == "--stats") o.stats = true;
        else if (a == "--software") o.software = true;
        else if (a == "--no-vsync") o.vsync = 0;
        else if (a == "--vsync") o.vsync = 1;
        else if (a == "--list") o.list = true;
        else if (a == "--headless") o.headless = true;
        else { std::fputs(usage, a == "--help" ? stdout : stderr); std::exit(a == "--help" ? 0 : 2); }
    }
    return true;
}

/// "192.168.1.5" or "192.168.1.5:47900" (the port shown in the Mac's window).
void connectTo(md::Client &client, std::string text, int port) {
    text.erase(std::remove_if(text.begin(), text.end(), [](unsigned char c) { return std::isspace(c); }), text.end());
    if (text.rfind("http://", 0) == 0) text = text.substr(7);
    while (!text.empty() && text.back() == '/') text.pop_back();
    const auto colon = text.find(':');
    if (colon != std::string::npos && text.find(':', colon + 1) == std::string::npos) {
        port = std::atoi(text.c_str() + colon + 1);
        text = text.substr(0, colon);
    }
    if (!text.empty() && port > 0 && port < 65535) client.connect(text, port + 1);
}

/// True latency from the host app drawing a frame to this machine having it, from the test pattern.
struct PatternMeter {
    std::vector<double> delays;
    int unreadable = 0;
    void add(const md::Picture &p, int64_t now, int64_t offset) {
        if (!offset || p.width < 640) return;
        uint32_t drawn;
        if (!md::readBarcode(p.frame->data[0], p.frame->linesize[0], drawn)) { ++unreadable; return; }
        delays.push_back(double(int32_t(uint32_t((now + offset) / 100) - drawn)) / 10);
    }
    void print() {
        if (delays.empty()) { std::printf("pattern: not readable (%d frames)\n", unreadable); return; }
        std::sort(delays.begin(), delays.end());
        auto q = [&](double f) { return delays[size_t(double(delays.size() - 1) * f)]; };
        std::printf("pattern: %zu frames, %d unreadable, draw to receiver median %.1f ms, p95 %.1f ms, max %.1f ms\n", delays.size(), unreadable, q(.5), q(.95), q(1));
    }
};

int runHeadless(md::Client &client, const Options &o) {
    const int64_t end = md::nowMicros() + int64_t((o.seconds > 0 ? o.seconds : 1e9) * 1e6);
    PatternMeter pattern;
    int frames = 0, width = 0, height = 0; int64_t first = 0, last = 0;
    bool codeSent = false;
    md::State state = md::State::Idle;
    while (!quitRequested && md::nowMicros() < end) {
        const auto s = client.status();
        if (s.state != state) { md::log("state", "%d %s", int(s.state), s.message.c_str()); state = s.state; }
        if (s.state == md::State::NeedCode && o.code >= 0 && !codeSent) { codeSent = true; client.submitCode(o.code); }
        if (s.state == md::State::Stopped) break;
        md::Picture p;
        if (!client.takePicture(p)) { SDL_Delay(1); continue; }
        const int64_t now = md::nowMicros();
        client.presented(p, now);
        pattern.add(p, now, client.clockOffset());
        if (!frames++) first = now;
        last = now; width = p.width; height = p.height;
    }
    const auto s = client.status().stats;
    std::printf("received %d frames %dx%d, %.1f fps, %.1f Mbps, loss %.2f%%, recovered packets %llu, %s decoding %.1f ms, capture to decoded %.1f ms, rtt %.2f ms\n", frames, width, height,
                last > first ? (frames - 1) * 1e6 / double(last - first) : 0, s.mbps, s.loss * 100, (unsigned long long)s.recovered, s.decoder.c_str(), s.decode, s.latency, s.rtt);
    pattern.print();
    return frames > 0 ? 0 : 1;
}

class Window {
public:
    Window(md::Client &client, const Options &o) : client_(client), options_(o), showStats_(o.stats) {}

    bool open() {
        SDL_SetHint(SDL_HINT_RENDER_SCALE_QUALITY, "linear");
        SDL_SetHint(SDL_HINT_VIDEO_MINIMIZE_ON_FOCUS_LOSS, "0");  // Stay visible like a real monitor.
#ifdef SDL_HINT_WINDOWS_DPI_AWARENESS
        SDL_SetHint(SDL_HINT_WINDOWS_DPI_AWARENESS, "permonitorv2");
#endif
        if (SDL_Init(SDL_INIT_VIDEO) != 0) { std::fprintf(stderr, "No display available: %s\n", SDL_GetError()); return false; }
        SDL_SetYUVConversionMode(SDL_YUV_CONVERSION_BT709);
        window_ = SDL_CreateWindow("Mac Display Receiver", SDL_WINDOWPOS_CENTERED, SDL_WINDOWPOS_CENTERED, 1280, 720, SDL_WINDOW_RESIZABLE | SDL_WINDOW_ALLOW_HIGHDPI);
        // macOS, Wayland and Windows composite every window, so nothing tears there, and vsync
        // would only queue finished frames: it adds about 20 ms.
        const bool x11 = std::strcmp(SDL_GetCurrentVideoDriver(), "x11") == 0;
        const bool vsync = options_.vsync < 0 ? x11 : options_.vsync == 1;
        if (window_) renderer_ = SDL_CreateRenderer(window_, -1, SDL_RENDERER_ACCELERATED | (vsync ? SDL_RENDERER_PRESENTVSYNC : 0));
        if (window_ && !renderer_) renderer_ = SDL_CreateRenderer(window_, -1, SDL_RENDERER_SOFTWARE);
        if (!renderer_) { std::fprintf(stderr, "Could not open a window: %s\n", SDL_GetError()); return false; }
        SDL_RendererInfo info{};
        SDL_GetRendererInfo(renderer_, &info);
        md::log("window", "video driver %s, renderer %s, vsync %s", SDL_GetCurrentVideoDriver(), info.name, info.flags & SDL_RENDERER_PRESENTVSYNC ? "on" : "off");
        // With vsync, OpenGL drivers queue a frame or two ahead. Waiting for each one keeps the queue empty.
        if (vsync && std::strcmp(info.name, "opengl") == 0) finish_ = reinterpret_cast<void (APIENTRY *)()>(SDL_GL_GetProcAddress("glFinish"));
        ImGui::CreateContext();
        ImGui::GetIO().IniFilename = nullptr;
        ImGui::StyleColorsDark();
        ImGui::GetStyle().WindowRounding = 8; ImGui::GetStyle().FrameRounding = 5; ImGui::GetStyle().FramePadding = {10, 7};
        ImGui_ImplSDL2_InitForSDLRenderer(window_, renderer_);
        ImGui_ImplSDLRenderer2_Init(renderer_);
        wakeEvent_ = SDL_RegisterEvents(1);
        client_.onUpdate = [this] { if (!wakePending_.exchange(true)) { SDL_Event e{}; e.type = wakeEvent_; SDL_PushEvent(&e); } };
        if (options_.fullscreen) setFullscreen(true);
        return true;
    }

    int run() {
        const int64_t end = options_.seconds > 0 ? md::nowMicros() + int64_t(options_.seconds * 1e6) : INT64_MAX;
        while (!quit_ && !quitRequested && md::nowMicros() < end) {
            SDL_Event e;
            // Sleep until a frame or input arrives; the menus also refresh a few times a second.
            if (SDL_WaitEventTimeout(&e, 100)) do handle(e); while (SDL_PollEvent(&e));
            draw();
        }
        const auto s = client_.status().stats;
        std::printf("window: %d frames shown, %.1f fps, latency capture to screen %.1f ms (encode %.1f network %.1f decode %.1f render %.1f), dropped %d, %s\n", shown_, s.fps, s.latency, s.encode, s.network, s.decode, s.render, s.dropped, s.decoder.c_str());
        pattern_.print();
        if (!options_.screenshot.empty()) screenshot();
        return 0;
    }

    ~Window() {
        client_.onUpdate = nullptr;
        if (renderer_) { ImGui_ImplSDLRenderer2_Shutdown(); ImGui_ImplSDL2_Shutdown(); ImGui::DestroyContext(); SDL_DestroyRenderer(renderer_); }
        if (window_) SDL_DestroyWindow(window_);
        SDL_Quit();
    }

private:
    bool streaming() const { return status_.state == md::State::Streaming; }
    bool isFullscreen() const { return SDL_GetWindowFlags(window_) & SDL_WINDOW_FULLSCREEN_DESKTOP; }
    void setFullscreen(bool on) { SDL_SetWindowFullscreen(window_, on ? SDL_WINDOW_FULLSCREEN_DESKTOP : 0); }

    void handle(const SDL_Event &e) {
        if (e.type == wakeEvent_) { wakePending_ = false; return; }
        ImGui_ImplSDL2_ProcessEvent(&e);
        if (e.type == SDL_QUIT) quit_ = true;
        if (e.type == SDL_MOUSEMOTION && (e.motion.xrel || e.motion.yrel)) lastMotion_ = md::nowMicros();
        if (e.type == SDL_MOUSEBUTTONDOWN && e.button.clicks == 2 && streaming() && !ImGui::GetIO().WantCaptureMouse) setFullscreen(!isFullscreen());
        if (e.type != SDL_KEYDOWN || e.key.repeat) return;
        const bool typing = ImGui::GetIO().WantTextInput;
        switch (e.key.keysym.sym) {
        case SDLK_F11: setFullscreen(!isFullscreen()); break;
        case SDLK_ESCAPE: if (isFullscreen()) setFullscreen(false); break;
        case SDLK_f: if (!typing && streaming()) setFullscreen(!isFullscreen()); break;
        case SDLK_s: if (!typing && streaming()) showStats_ = !showStats_; break;
        default: break;
        }
    }

    bool upload(const md::Picture &p) {
        const Uint32 format = p.nv12 ? SDL_PIXELFORMAT_NV12 : SDL_PIXELFORMAT_IYUV;
        if (!texture_ || p.width != textureWidth_ || p.height != textureHeight_ || format != textureFormat_) {
            if (texture_) SDL_DestroyTexture(texture_);
            texture_ = SDL_CreateTexture(renderer_, format, SDL_TEXTUREACCESS_STREAMING, p.width, p.height);
            textureWidth_ = p.width; textureHeight_ = p.height; textureFormat_ = format;
            md::log("window", "picture size %dx%d", p.width, p.height);
            if (!texture_) { md::log("window", "no texture: %s", SDL_GetError()); return false; }
        }
        const AVFrame *f = p.frame.get();
        return (p.nv12 ? SDL_UpdateNVTexture(texture_, nullptr, f->data[0], f->linesize[0], f->data[1], f->linesize[1])
                       : SDL_UpdateYUVTexture(texture_, nullptr, f->data[0], f->linesize[0], f->data[1], f->linesize[1], f->data[2], f->linesize[2])) == 0;
    }

    void draw() {
        status_ = client_.status();
        md::Picture picture;
        const bool fresh = client_.takePicture(picture) && upload(picture);
        const bool idle = md::nowMicros() - lastMotion_ > 2'000'000;
        const bool hideUI = streaming() && (idle || isFullscreen());
        if (streaming()) SDL_DisableScreenSaver(); else SDL_EnableScreenSaver();
        if (!streaming() && texture_) { SDL_DestroyTexture(texture_); texture_ = nullptr; }

        ImGuiIO &io = ImGui::GetIO();
        if (streaming() && idle) io.ConfigFlags |= ImGuiConfigFlags_NoMouseCursorChange, SDL_ShowCursor(SDL_DISABLE);
        else io.ConfigFlags &= ~ImGuiConfigFlags_NoMouseCursorChange, SDL_ShowCursor(SDL_ENABLE);

        int width, height;
        SDL_GetRendererOutputSize(renderer_, &width, &height);
        SDL_SetRenderDrawColor(renderer_, 0, 0, 0, 255);
        SDL_RenderClear(renderer_);
        if (texture_) {
            // Largest size that fits, keeping the shape. Same resolution means exact 1:1 pixels.
            const double scale = std::min(double(width) / textureWidth_, double(height) / textureHeight_);
            const int w = int(textureWidth_ * scale + .5), h = int(textureHeight_ * scale + .5);
            const SDL_Rect where{(width - w) / 2, (height - h) / 2, w, h};
            SDL_RenderCopy(renderer_, texture_, nullptr, &where);
        }
        if (!hideUI || showStats_) {
            ImGui_ImplSDLRenderer2_NewFrame();
            ImGui_ImplSDL2_NewFrame();
            ImGui::NewFrame();
            if (!streaming()) menu(); else if (!hideUI) controls();
            if (streaming() && showStats_) statistics();
            ImGui::Render();
            SDL_RenderSetScale(renderer_, io.DisplayFramebufferScale.x, io.DisplayFramebufferScale.y);
            ImGui_ImplSDLRenderer2_RenderDrawData(ImGui::GetDrawData(), renderer_);
            SDL_RenderSetScale(renderer_, 1, 1);
        }
        SDL_RenderPresent(renderer_);
        if (finish_) finish_();
        if (fresh) {
            const int64_t now = md::nowMicros();
            client_.presented(picture, now);
            pattern_.add(picture, now, client_.clockOffset());
            ++shown_;
        }
    }

    void menu() {
        const ImVec2 size = ImGui::GetIO().DisplaySize;
        ImGui::SetNextWindowPos({size.x / 2, size.y / 2}, ImGuiCond_Always, {.5f, .5f});
        ImGui::SetNextWindowSize({440, 0});
        ImGui::Begin("Mac Display Receiver", nullptr, ImGuiWindowFlags_NoCollapse | ImGuiWindowFlags_NoMove | ImGuiWindowFlags_NoResize | ImGuiWindowFlags_NoSavedSettings);
        const auto state = status_.state;
        if (state == md::State::NeedCode || state == md::State::Pairing) {
            ImGui::TextWrapped("Connect to %s", status_.hostName.c_str());
            if (!status_.message.empty()) ImGui::TextWrapped("%s", status_.message.c_str());
            if (state == md::State::NeedCode) {
                ImGui::TextUnformatted("Pairing code shown on the Mac:");
                if (ImGui::IsWindowAppearing() || !codeFocused_) { ImGui::SetKeyboardFocusHere(); codeFocused_ = true; }
                ImGui::SetNextItemWidth(-1);
                const bool enter = ImGui::InputText("##code", code_, sizeof code_, ImGuiInputTextFlags_CharsDecimal | ImGuiInputTextFlags_EnterReturnsTrue);
                const bool complete = std::strlen(code_) == 6 && std::strspn(code_, "0123456789") == 6;
                ImGui::BeginDisabled(!complete);
                if (ImGui::Button("Pair") || (enter && complete)) { client_.submitCode(std::atoi(code_)); code_[0] = 0; codeFocused_ = false; }
                ImGui::EndDisabled();
                ImGui::SameLine();
            }
            if (ImGui::Button("Cancel")) client_.disconnect();
        } else if (state == md::State::Connecting || state == md::State::Reconnecting) {
            ImGui::TextWrapped("%s", status_.message.c_str());
            if (ImGui::Button("Cancel")) client_.disconnect();
        } else {
            if (!status_.message.empty()) ImGui::TextWrapped("%s", status_.message.c_str());
            ImGui::SeparatorText("Available Macs");
            if (!discovery_) discovery_ = std::make_unique<md::Discovery>();
            const auto hosts = discovery_->hosts();
            if (hosts.empty()) ImGui::TextDisabled("Searching the local network...");
            for (size_t i = 0; i < hosts.size(); ++i) {
                const auto &h = hosts[i];
                ImGui::PushID(int(i));
                if (ImGui::Button("Connect")) client_.connect(h.address, h.signalPort);
                ImGui::SameLine();
                ImGui::Text("%s\n%s   %dx%d / %d FPS", h.name.c_str(), h.address.c_str(), h.width, h.height, h.fps);
                ImGui::PopID();
            }
            ImGui::SeparatorText("Or enter the address shown on the Mac");
            ImGui::SetNextItemWidth(-110);
            const bool enter = ImGui::InputTextWithHint("##address", "192.168.1.31", address_, sizeof address_, ImGuiInputTextFlags_EnterReturnsTrue);
            ImGui::SameLine();
            if (ImGui::Button("Connect") || enter) connectTo(client_, address_, options_.port);
        }
        ImGui::End();
        if (streaming() || state == md::State::Connecting) discovery_.reset();
    }

    void controls() {
        const ImVec2 size = ImGui::GetIO().DisplaySize;
        ImGui::SetNextWindowPos({size.x / 2, size.y - 24}, ImGuiCond_Always, {.5f, 1});
        ImGui::Begin("controls", nullptr, ImGuiWindowFlags_NoDecoration | ImGuiWindowFlags_AlwaysAutoResize | ImGuiWindowFlags_NoSavedSettings);
        ImGui::AlignTextToFramePadding();
        ImGui::Text("%s  %dx%d  %d FPS", status_.hostName.c_str(), status_.width, status_.height, status_.fps);
        ImGui::SameLine();
        if (ImGui::Button("Fullscreen (F11)")) setFullscreen(true);
        ImGui::SameLine();
        if (ImGui::Button("Statistics (S)")) showStats_ = !showStats_;
        ImGui::SameLine();
        if (ImGui::Button("Disconnect")) client_.disconnect();
        ImGui::End();
    }

    void statistics() {
        const auto &s = status_.stats;
        ImGui::SetNextWindowPos({0, 0});
        ImGui::SetNextWindowBgAlpha(.7f);
        ImGui::Begin("statistics", nullptr, ImGuiWindowFlags_NoDecoration | ImGuiWindowFlags_NoInputs | ImGuiWindowFlags_AlwaysAutoResize | ImGuiWindowFlags_NoSavedSettings);
        ImGui::Text("%.0f FPS   %.1f Mbps", s.fps, s.mbps);
        ImGui::Text("Latency   %.1f ms (capture to screen)", s.latency);
        ImGui::Text("Encode    %.1f ms", s.encode);
        ImGui::Text("Network   %.1f ms (round trip %.1f)", s.network, s.rtt);
        ImGui::Text("Decode    %.1f ms (%s)", s.decode, s.decoder.c_str());
        ImGui::Text("Render    %.1f ms", s.render);
        ImGui::Text("Loss      %.2f %%   Dropped %d", s.loss * 100, s.dropped);
        ImGui::End();
    }

    void screenshot() {
        int w, h;
        draw();
        SDL_GetRendererOutputSize(renderer_, &w, &h);
        SDL_Surface *s = SDL_CreateRGBSurfaceWithFormat(0, w, h, 32, SDL_PIXELFORMAT_ARGB8888);
        // The next picture may not have arrived, but the texture still holds the last one.
        if (texture_) { SDL_RenderClear(renderer_); SDL_RenderCopy(renderer_, texture_, nullptr, nullptr); }
        if (s && SDL_RenderReadPixels(renderer_, nullptr, SDL_PIXELFORMAT_ARGB8888, s->pixels, s->pitch) == 0) SDL_SaveBMP(s, options_.screenshot.c_str());
        SDL_FreeSurface(s);
    }

    md::Client &client_;
    const Options options_;
    md::Status status_;
    std::unique_ptr<md::Discovery> discovery_;
    PatternMeter pattern_;
    SDL_Window *window_ = nullptr;
    SDL_Renderer *renderer_ = nullptr;
    SDL_Texture *texture_ = nullptr;
    void (APIENTRY *finish_)() = nullptr;
    int textureWidth_ = 0, textureHeight_ = 0, shown_ = 0;
    Uint32 textureFormat_ = 0, wakeEvent_ = 0;
    std::atomic<bool> wakePending_{false};
    int64_t lastMotion_ = md::nowMicros();
    bool quit_ = false, showStats_ = false, codeFocused_ = false;
    char code_[8] = "", address_[128] = "";
};

} // namespace

int main(int argc, char **argv) {
    Options o;
    parse(argc, argv, o);
    std::signal(SIGINT, [](int) { quitRequested = true; });
    std::signal(SIGTERM, [](int) { quitRequested = true; });

    if (o.list) {
        md::Discovery d;
        SDL_Delay(Uint32((o.seconds > 0 ? o.seconds : 3) * 1000));
        for (auto &h : d.hosts()) std::printf("%s\t%s\tport %d\t%dx%d\t%d FPS\n", h.name.c_str(), h.address.c_str(), h.signalPort - 1, h.width, h.height, h.fps);
        return d.hosts().empty() ? 1 : 0;
    }

    md::Store store(o.config);
    md::Client client(store, !o.software);
    if (!o.host.empty()) connectTo(client, o.host, o.port);
    if (o.headless) return runHeadless(client, o);

    Window window(client, o);
    if (!window.open()) return 1;
    if (o.code >= 0) {
        // For scripts: answer the pairing prompt without typing.
        for (int i = 0; i < 1000 && client.status().state != md::State::NeedCode && client.status().state != md::State::Streaming; ++i) SDL_Delay(10);
        if (client.status().state == md::State::NeedCode) client.submitCode(o.code);
    }
    return window.run();
}
