#!/bin/bash
# Prints the path of scrcpy's verified phone component, downloading it into build/cache if needed.
# It runs on an Android phone and sends its screen. The checksum is pinned, from scrcpy's release.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=5.1  # Must match AndroidSession.serverVersion in App/Android.swift.
SHA256=7adb82c9634e015df3b34d7eef44a2a0fde4cd2a5d302a886e438e47f15c1739
FILE="build/cache/scrcpy-server-v$VERSION"
mkdir -p build/cache
verify() { echo "$SHA256  $1" | shasum -a 256 -c --status; }
if [[ ! -f "$FILE" ]] || ! verify "$FILE"; then
  curl -fsSL --proto '=https' --tlsv1.2 -o "$FILE.part" \
    "https://github.com/Genymobile/scrcpy/releases/download/v$VERSION/scrcpy-server-v$VERSION"
  if ! verify "$FILE.part"; then
    rm -f "$FILE.part"
    echo "Checksum mismatch for scrcpy-server: refusing to use it" >&2
    exit 1
  fi
  mv "$FILE.part" "$FILE"
fi
echo "$FILE"
