#!/bin/bash
# Builds dist/macdisplay-receiver_*.deb in Docker. Usage: build-linux-receiver.sh [arm64] [amd64]  (default: amd64)
# On Linux without Docker, see "Build" in README.md.
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/fetch-deps.sh
for ARCH in "${@:-amd64}"; do
  docker build -q --platform "linux/$ARCH" -t "macdisplay-build:$ARCH" receiver/packaging/linux
  docker run --rm --platform "linux/$ARCH" -v "$PWD:/work" "macdisplay-build:$ARCH" bash /work/receiver/packaging/linux/package.sh
done
