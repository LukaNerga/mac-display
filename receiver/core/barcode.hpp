#pragma once
#include <cstdint>

namespace md {

/// Reads the time barcode drawn by `mdtool serve --pattern` from a decoded picture's brightness plane.
/// Returns true and the draw time in units of 100 microseconds on the host clock (low 32 bits).
inline bool readBarcode(const uint8_t *luma, int stride, uint32_t &time) {
    uint64_t code = 0;
    for (int i = 0; i < 40; ++i) code = code << 1 | (luma[stride * 8 + i * 16 + 8] > 125 ? 1 : 0);
    time = uint32_t(code >> 8);
    return uint8_t(code) == uint8_t(uint8_t(time ^ time >> 8 ^ time >> 16 ^ time >> 24) ^ 0xA5);
}

} // namespace md
