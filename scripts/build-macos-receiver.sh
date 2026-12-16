#!/bin/bash
# Builds dist/MacDisplayReceiver.app and .dmg with FFmpeg and SDL2 linked statically.
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/fetch-deps.sh
P="$PWD/build/deps-macos"; J=$(sysctl -n hw.ncpu); export MACOSX_DEPLOYMENT_TARGET=26.0
if [ ! -f "$P/lib/libavcodec.a" ]; then
  [ -d third_party/ffmpeg ] || git clone -q --depth 1 -b n7.1.1 https://github.com/FFmpeg/FFmpeg third_party/ffmpeg
  (cd third_party/ffmpeg && ./configure --prefix="$P" --disable-everything --disable-autodetect --disable-programs --disable-doc --disable-avformat \
    --disable-avfilter --disable-avdevice --disable-swscale --disable-swresample --enable-decoder=h264,hevc --enable-videotoolbox \
    --enable-hwaccel=h264_videotoolbox > /dev/null && make -j"$J" > /dev/null 2>&1 && make install > /dev/null)
fi
if [ ! -f "$P/lib/libSDL2.a" ]; then
  [ -d third_party/sdl2 ] || git clone -q --depth 1 -b release-2.32.8 https://github.com/libsdl-org/SDL third_party/sdl2
  cmake -S third_party/sdl2 -B build/sdl2 -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$P" -DSDL_SHARED=OFF -DSDL_STATIC=ON -DCMAKE_C_FLAGS="-ffile-prefix-map=$PWD=." -DCMAKE_OBJC_FLAGS="-ffile-prefix-map=$PWD=." -DSDL_TEST=OFF \
    -DSDL_AUDIO=OFF -DSDL_JOYSTICK=OFF -DSDL_HAPTIC=OFF > /dev/null
  cmake --build build/sdl2 -j"$J" > /dev/null && cmake --install build/sdl2 > /dev/null
fi
PKG_CONFIG_PATH="$P/lib/pkgconfig" cmake -S receiver -B build/receiver-macos -DSTATIC_DEPS=ON -DCMAKE_C_FLAGS="-ffile-prefix-map=$PWD=." -DCMAKE_CXX_FLAGS="-ffile-prefix-map=$PWD=." -DOPENSSL_ROOT_DIR="$(brew --prefix openssl@3)" > /dev/null
cmake --build build/receiver-macos -j"$J" | grep -E "error|Built target (mac|mdc)" || true
build/receiver-macos/mdcore-tests
APP=dist/MacDisplayReceiver.app
rm -rf "$APP"; mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp build/receiver-macos/macdisplay-receiver "$APP/Contents/MacOS/"
strip -S -x "$APP/Contents/MacOS/macdisplay-receiver"
cp receiver/packaging/macos/Info.plist "$APP/Contents/"
cp THIRD_PARTY.md "$APP/Contents/Resources/"
./scripts/make-icon.sh receiver/packaging/macdisplay.svg "$APP/Contents/Resources/AppIcon.icns"
./scripts/sign.sh "$APP"
./scripts/make-dmg.sh "$APP" dist/MacDisplayReceiver.dmg
echo "Built $APP and dist/MacDisplayReceiver.dmg"
