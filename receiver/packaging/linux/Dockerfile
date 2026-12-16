# Build environment for the Linux receiver. Ubuntu 22.04 keeps the glibc requirement low,
# and FFmpeg, SDL2 and OpenSSL are linked statically, so one package runs on 22.04 and later.
FROM ubuntu:22.04
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    build-essential cmake git ca-certificates nasm pkg-config libssl-dev libva-dev libdrm-dev \
    libx11-dev libxext-dev libxrandr-dev libxcursor-dev libxi-dev libxss-dev libxfixes-dev libxkbcommon-dev \
    libwayland-dev wayland-protocols libegl-dev libgl-dev libgles-dev libdecor-0-dev libdbus-1-dev libibus-1.0-dev \
    && rm -rf /var/lib/apt/lists/*
# LGPL build with only what the receiver uses. (HEVC is unused, but H.264 alone does not link in FFmpeg 7.1.)
RUN git clone -q --depth 1 -b n7.1.1 https://github.com/FFmpeg/FFmpeg /src/ffmpeg && cd /src/ffmpeg \
    && ./configure --prefix=/opt/deps --disable-everything --disable-autodetect --disable-programs --disable-doc \
       --disable-avformat --disable-avfilter --disable-avdevice --disable-swscale --disable-swresample --enable-pic \
       --enable-decoder=h264,hevc --enable-vaapi --enable-hwaccel=h264_vaapi \
    && make -j"$(nproc)" && make install && rm -rf /src/ffmpeg
RUN git clone -q --depth 1 -b release-2.32.8 https://github.com/libsdl-org/SDL /src/sdl \
    && cmake -S /src/sdl -B /src/sdl/build -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/opt/deps \
       -DSDL_SHARED=OFF -DSDL_STATIC=ON -DSDL_TEST=OFF -DSDL_AUDIO=OFF -DSDL_JOYSTICK=OFF -DSDL_HAPTIC=OFF \
    && cmake --build /src/sdl/build -j"$(nproc)" && cmake --install /src/sdl/build && rm -rf /src/sdl
ENV PKG_CONFIG_PATH=/opt/deps/lib/pkgconfig:/opt/deps/lib/aarch64-linux-gnu/pkgconfig
