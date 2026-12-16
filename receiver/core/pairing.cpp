#include "pairing.hpp"

#include <algorithm>
#include <openssl/crypto.h>
#include <openssl/evp.h>
#include <openssl/hmac.h>
#include <openssl/rand.h>
#include <sstream>
#include <stdexcept>
#include <vector>

namespace md::pairing {

static std::string hex(const unsigned char *p, size_t n) {
    static const char digits[] = "0123456789abcdef";
    std::string s;
    for (size_t i = 0; i < n; ++i) { s += digits[p[i] >> 4]; s += digits[p[i] & 15]; }
    return s;
}

std::string randomHex(int bytes) {
    std::vector<unsigned char> b(bytes);
    if (RAND_bytes(b.data(), bytes) != 1) throw std::runtime_error("no random numbers available");
    return hex(b.data(), b.size());
}

std::string sha256(const std::string &data) {
    unsigned char out[EVP_MAX_MD_SIZE]; unsigned n = 0;
    EVP_Digest(data.data(), data.size(), out, &n, EVP_sha256(), nullptr);
    return hex(out, n);
}

std::string hmac(const std::string &key, const std::string &message) {
    unsigned char out[EVP_MAX_MD_SIZE]; unsigned n = 0;
    HMAC(EVP_sha256(), key.data(), int(key.size()), reinterpret_cast<const unsigned char *>(message.data()), message.size(), out, &n);
    return hex(out, n);
}

std::string fingerprint(const std::string &sdp) {
    const std::string prefix = "a=fingerprint:";
    std::string found, line;
    std::istringstream in(sdp);
    while (std::getline(in, line)) {
        if (line.compare(0, prefix.size(), prefix) != 0) continue;
        std::transform(line.begin(), line.end(), line.begin(), [](unsigned char c) { return char(std::tolower(c)); });
        while (!line.empty() && (line.back() == '\r' || line.back() == ' ')) line.pop_back();
        if (!found.empty() && found != line) return "";
        found = line;
    }
    const std::string kind = prefix + "sha-256 ";
    if (found.compare(0, kind.size(), kind) != 0) return "";
    std::string out;
    for (char c : found.substr(kind.size())) if (c != ':') out += c;
    return out.size() == 64 && out.find_first_not_of("0123456789abcdef") == std::string::npos ? out : "";
}

std::string transcript(const std::string &hostID, const std::string &receiverID, const std::string &hostPrint,
                       const std::string &receiverPrint, const std::string &hostNonce, const std::string &receiverNonce) {
    return sha256("macdisplay/1\n" + hostID + "\n" + receiverID + "\n" + hostPrint + "\n" + receiverPrint + "\n" + hostNonce + "\n" + receiverNonce);
}

std::string commitment(const std::string &nonce, const std::string &script, const std::string &role, int round, int code) {
    return hmac(nonce, script + "|" + role + "|" + std::to_string(round) + "|" + std::to_string((code >> round) & 1));
}

std::string proof(const std::string &token, const std::string &script, const std::string &role) {
    return hmac(token, script + "|" + role + "|proof");
}

bool equal(const std::string &a, const std::string &b) {
    return a.size() == b.size() && CRYPTO_memcmp(a.data(), b.data(), a.size()) == 0;
}

} // namespace md::pairing
