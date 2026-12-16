#!/bin/bash
# Runs inside the build container: compiles, tests and packages the Linux receiver.
set -euo pipefail
ARCH=$(dpkg --print-architecture)
B=/work/build/receiver-linux-$ARCH
cmake -S /work/receiver -B "$B" -DSTATIC_DEPS=ON > /dev/null
cmake --build "$B" -j"$(nproc)"
"$B/mdcore-tests"
P=$(mktemp -d)
install -Dsm755 "$B/macdisplay-receiver" "$P/usr/bin/macdisplay-receiver"
install -Dm644 /work/receiver/packaging/linux/macdisplay-receiver.desktop "$P/usr/share/applications/macdisplay-receiver.desktop"
install -Dm644 /work/receiver/packaging/macdisplay.svg "$P/usr/share/icons/hicolor/scalable/apps/macdisplay-receiver.svg"
install -Dm644 /work/THIRD_PARTY.md "$P/usr/share/doc/macdisplay-receiver/copyright"
mkdir -p "$P/DEBIAN"
cat > "$P/DEBIAN/control" <<C
Package: macdisplay-receiver
Version: 1.0.0
Architecture: $ARCH
Maintainer: MacDisplay
Depends: libc6 (>= 2.35), libva2, libva-drm2, libdrm2
Recommends: va-driver-all
Suggests: avahi-daemon
Section: net
Priority: optional
Description: Use this computer as an extra monitor for a Mac
 Shows a MacDisplay virtual display over the local network.
C
mkdir -p /work/dist
dpkg-deb --root-owner-group --build "$P" "/work/dist/macdisplay-receiver_1.0.0_$ARCH.deb"
