#pragma once
#include <string>

/// Pairing math shared with the host (Pairing.swift) and the browser (pairing.js). See docs/security.md.
namespace md::pairing {
constexpr int rounds = 20;
std::string randomHex(int bytes);
std::string sha256(const std::string &data);
std::string hmac(const std::string &key, const std::string &message);
/// Empty when the description has no SHA-256 fingerprint or several different ones.
std::string fingerprint(const std::string &sdp);
std::string transcript(const std::string &hostID, const std::string &receiverID, const std::string &hostPrint,
                       const std::string &receiverPrint, const std::string &hostNonce, const std::string &receiverNonce);
std::string commitment(const std::string &nonce, const std::string &transcript, const std::string &role, int round, int code);
std::string proof(const std::string &token, const std::string &transcript, const std::string &role);
bool equal(const std::string &a, const std::string &b);
} // namespace md::pairing
