#pragma once
#include <string>

namespace md {

/// This receiver's identity, paired hosts and last address, readable only by the current user.
/// Linux: ~/.config/macdisplay  macOS: ~/Library/Application Support/MacDisplayReceiver  Windows: %APPDATA%\MacDisplay
class Store {
public:
    explicit Store(std::string directory = "");
    std::string id;
    std::string lastHost;
    std::string token(const std::string &hostID) const;
    void setToken(const std::string &hostID, const std::string &token);  // empty removes it
    void setLastHost(const std::string &address);

private:
    void save();
    std::string file_;
    std::string tokens_;  // JSON object
};

} // namespace md
