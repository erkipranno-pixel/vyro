#!/bin/bash
# Builds dist/VYRO.app for one architecture, with its own Python and pinned packages.
#   ARCH=arm64|x86_64 (default: this Mac)   VERSION (default: VERSION file)
#   BUNDLE_ID (default: io.github.erkipranno-pixel.vyro)      SIGN_IDENTITY (default: ad-hoc)
set -euo pipefail
cd "$(dirname "$0")/.."
ARCH=${ARCH:-$(uname -m)}
VERSION=${VERSION:-$(cat VERSION)}
BUILD_NUMBER=${BUILD_NUMBER:-1}
BUNDLE_ID=${BUNDLE_ID:-io.github.erkipranno-pixel.vyro}
APP=dist/VYRO.app
RES="$APP/Contents/Resources"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$RES/helper"

echo "• Compiling the app ($ARCH)"
swiftc -O -swift-version 6 -default-isolation MainActor -target "$ARCH-apple-macosx14.0" \
  App/*.swift -o "$APP/Contents/MacOS/VYRO"
sed -e "s/__BUNDLE_ID__/$BUNDLE_ID/" -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD_NUMBER/" \
  Resources/Info.plist > "$APP/Contents/Info.plist"
plutil -lint -s "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$RES/"
cp LICENSE THIRD_PARTY_NOTICES.md "$RES/"

echo "• Adding Python"
tar -xzf "$(scripts/fetch-python.sh "$ARCH")" -C "$RES"
PY="$RES/python/bin/python3"
"$PY" -I -m pip install --quiet --disable-pip-version-check --no-cache-dir \
  --require-hashes --only-binary :all: --no-deps -r requirements.lock
cp Helper/vyro_helper.py "$RES/helper/"

mkdir -p "$RES/android"
cp "$(scripts/fetch-scrcpy.sh)" "$RES/android/scrcpy-server"
cp Resources/licenses/scrcpy.txt "$RES/android/LICENSE.txt"

echo "• Trimming"
LIB="$RES/python/lib/python3.12"
rm -rf "$LIB"/{ensurepip,idlelib,tkinter,turtledemo,turtle.py,test,lib2to3,pydoc_data} \
  "$LIB"/site-packages/{pip,pip-*.dist-info} \
  "$RES"/python/{include,share} "$RES"/python/lib/{itcl*,tcl*,tk*,libtcl*,libtk*,pkgconfig} \
  "$LIB"/lib-dynload/_tkinter*
find "$RES/python/bin" -mindepth 1 ! -name 'python3' ! -name 'python3.12' -delete
find "$RES" -name __pycache__ -type d -prune -exec rm -rf {} +
# Precompiled once here, since the helper runs with -B and never writes bytecode itself.
"$PY" -I -m compileall -q -j0 --invalidation-mode unchecked-hash "$LIB" "$RES/helper" >/dev/null

echo "• Checking the helper imports"
"$PY" -I -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import vyro_helper, pymobiledevice3, psutil' "$RES/helper"
# Fails if leaving packages out broke an import that runs when a module loads.
"$PY" -I -B scripts/unused-packages.py "$APP" --check

echo "• Signing"
scripts/sign.sh "$APP"
du -sh "$APP"
