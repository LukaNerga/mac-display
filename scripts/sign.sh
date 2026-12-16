#!/bin/bash
# Signs an app. Without SIGN_ID it uses a self-signed certificate kept in .signing/ (its own keychain).
# A stable certificate matters: macOS ties the Screen Recording permission to it, so an ad-hoc
# signature would lose the permission on every rebuild.
set -euo pipefail
APP=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
cd "$(dirname "$0")/.."
if [ -n "${SIGN_ID:-}" ]; then exec codesign --force --options runtime --sign "$SIGN_ID" "$APP"; fi
K="$PWD/.signing/macdisplay.keychain-db"; NAME="MacDisplay Local Signing"
if [ ! -f "$K" ]; then
  mkdir -p .signing; chmod 700 .signing
  PASS=$(openssl rand -hex 16); (umask 077; echo "$PASS" > .signing/password)
  T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
  openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj "/CN=$NAME" -keyout "$T/k.pem" -out "$T/c.pem" \
    -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=critical,codeSigning" 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey "$T/k.pem" -in "$T/c.pem" -out "$T/i.p12" -passout "pass:$PASS"
  security create-keychain -p "$PASS" "$K"
  security set-keychain-settings "$K"
  security import "$T/i.p12" -k "$K" -P "$PASS" -T /usr/bin/codesign > /dev/null
  security set-key-partition-list -S apple-tool:,apple: -s -k "$PASS" "$K" > /dev/null
fi
security unlock-keychain -p "$(cat .signing/password)" "$K"
HASH=$(security find-identity -p codesigning "$K" | awk '/MacDisplay Local Signing/{print $2; exit}')
# codesign only finds identities in the search list, so add ours for a moment and restore the list after.
OLD=(); while IFS= read -r l; do OLD+=("$(echo "$l" | sed 's/^ *"//; s/"$//')"); done < <(security list-keychains -d user)
trap 'security list-keychains -d user -s "${OLD[@]}"' EXIT
security list-keychains -d user -s "${OLD[@]}" "$K"
codesign --force --timestamp=none --sign "$HASH" --keychain "$K" "$APP"
codesign --verify --strict "$APP"
