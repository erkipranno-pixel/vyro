#!/bin/bash
# Prints the path of a verified python-build-standalone archive for one architecture,
# downloading it into build/cache if needed. The checksums are pinned here, copied from the
# release's SHA256SUMS, so a changed or tampered download is refused.
set -euo pipefail
cd "$(dirname "$0")/.."
ARCH=${1:-$(uname -m)}
VERSION=3.12.16
RELEASE=20261215
case "$ARCH" in
  arm64)  TRIPLE=aarch64-apple-darwin; SHA256=608715a9847420a9928bdf8d2fb8138b85fdd688880a5f957c25513160597255 ;;
  x86_64) TRIPLE=x86_64-apple-darwin;  SHA256=c6383b7e07bfda82bde259e716b1a66b57e794601bc883c4a60a14d5685fa995 ;;
  *) echo "Unknown architecture: $ARCH" >&2; exit 1 ;;
esac
NAME="cpython-${VERSION}+${RELEASE}-${TRIPLE}-install_only_stripped.tar.gz"
FILE="build/cache/$NAME"
mkdir -p build/cache
verify() { echo "$SHA256  $1" | shasum -a 256 -c --status; }
if [[ ! -f "$FILE" ]] || ! verify "$FILE"; then
  curl -fsSL --proto '=https' --tlsv1.2 -o "$FILE.part" \
    "https://github.com/astral-sh/python-build-standalone/releases/download/$RELEASE/${NAME//+/%2B}"
  if ! verify "$FILE.part"; then
    rm -f "$FILE.part"
    echo "Checksum mismatch for $NAME: refusing to use it" >&2
    exit 1
  fi
  mv "$FILE.part" "$FILE"
fi
echo "$FILE"
