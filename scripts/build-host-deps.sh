#!/bin/bash
# Builds libdatachannel + OpenSSL into one static library for the macOS host.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT=third_party/build/macos
[ -f $OUT/libmdrtc.a ] && exit 0
./scripts/fetch-deps.sh
OPENSSL=$(brew --prefix openssl@3)
MAP="-ffile-prefix-map=$PWD=."   # keep this computer's folder names out of the binaries
cmake -S third_party/libdatachannel -B $OUT -DCMAKE_C_FLAGS="$MAP" -DCMAKE_CXX_FLAGS="$MAP" -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
  -DNO_EXAMPLES=ON -DNO_TESTS=ON -DOPENSSL_ROOT_DIR="$OPENSSL" -DOPENSSL_USE_STATIC_LIBS=ON
cmake --build $OUT -j "$(sysctl -n hw.ncpu)"
libtool -static -o $OUT/libmdrtc.a $(find $OUT -name '*.a' ! -name libmdrtc.a) \
  "$OPENSSL/lib/libssl.a" "$OPENSSL/lib/libcrypto.a" 2>&1 | grep -v "no symbols" || true
ls -lh $OUT/libmdrtc.a
