#!/bin/bash
# Downloads pinned third-party sources into third_party/ (needs Internet once).
set -euo pipefail
cd "$(dirname "$0")/../third_party"
get() { # dir url ref
  [ -d "$1/.git" ] && return
  echo "Fetching $1 $3"
  git init -q "$1"
  git -C "$1" fetch -q --depth 1 "$2" "$3"
  git -C "$1" -c advice.detachedHead=false checkout -q FETCH_HEAD
  git -C "$1" submodule update -q --init --recursive --depth 1
}
get libdatachannel https://github.com/paullouisageneau/libdatachannel v0.25.0
get mdns https://github.com/mjansson/mdns a569c4759bd47e0f2a7bfc4d4c19620445782806
get imgui https://github.com/ocornut/imgui v1.92.5
