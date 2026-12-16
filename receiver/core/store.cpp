#include "store.hpp"
#include "pairing.hpp"
#include "util.hpp"

#include <filesystem>
#include <fstream>
#include <nlohmann/json.hpp>

namespace fs = std::filesystem;
using nlohmann::json;

namespace md {

static std::string env(const char *name) { const char *v = std::getenv(name); return v ? v : ""; }

static fs::path defaultDirectory() {
#if defined(_WIN32)
    return fs::path(env("APPDATA")) / "MacDisplay";
#elif defined(__APPLE__)
    return fs::path(env("HOME")) / "Library/Application Support/MacDisplayReceiver";
#else
    const std::string xdg = env("XDG_CONFIG_HOME");
    return (xdg.empty() ? fs::path(env("HOME")) / ".config" : fs::path(xdg)) / "macdisplay";
#endif
}

Store::Store(std::string directory) {
    const fs::path dir = directory.empty() ? defaultDirectory() : fs::path(directory);
    std::error_code ec;
    fs::create_directories(dir, ec);
    file_ = (dir / "receiver.json").string();
    json j = json::object();
    if (std::ifstream in(file_); in) j = json::parse(in, nullptr, false);
    if (!j.is_object()) j = json::object();
    auto text = [&](const char *key) { return j.contains(key) && j[key].is_string() ? j[key].get<std::string>() : std::string(); };
    id = text("id");
    lastHost = text("lastHost");
    tokens_ = j.contains("tokens") && j["tokens"].is_object() ? j["tokens"].dump() : "{}";
    if (id.size() != 32) { id = pairing::randomHex(16); save(); }
}

std::string Store::token(const std::string &hostID) const {
    const json j = json::parse(tokens_);
    return j.contains(hostID) && j[hostID].is_string() ? j[hostID].get<std::string>() : "";
}

void Store::setToken(const std::string &hostID, const std::string &token) {
    json j = json::parse(tokens_);
    if (token.empty()) j.erase(hostID); else j[hostID] = token;
    tokens_ = j.dump();
    save();
}

void Store::setLastHost(const std::string &address) { if (address != lastHost) { lastHost = address; save(); } }

void Store::save() {
    const std::string temporary = file_ + ".new";
    std::error_code ec;
    {
        std::ofstream out(temporary, std::ios::trunc);
        fs::permissions(temporary, fs::perms::owner_read | fs::perms::owner_write, ec);  // before the secrets go in
        out << json{{"id", id}, {"lastHost", lastHost}, {"tokens", json::parse(tokens_)}}.dump(2) << '\n';
        if (!out) { log("store", "could not write %s", temporary.c_str()); return; }
    }
    fs::rename(temporary, file_, ec);
    if (ec) log("store", "could not save %s", file_.c_str());
}

} // namespace md
