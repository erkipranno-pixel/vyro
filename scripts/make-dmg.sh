#!/bin/bash
# Packs dist/VYRO.app into dist/VYRO-<version>-<arch>.dmg, signs it, and notarizes it when
# notary credentials are set (NOTARY_APPLE_ID, NOTARY_TEAM_ID, NOTARY_PASSWORD).
set -euo pipefail
cd "$(dirname "$0")/.."
ARCH=${ARCH:-$(uname -m)}
VERSION=${VERSION:-$(cat VERSION)}
IDENTITY=${SIGN_IDENTITY:--}
DMG="dist/VYRO-$VERSION-$( [[ $ARCH == arm64 ]] && echo apple-silicon || echo intel ).dmg"
stage=$(mktemp -d); trap 'rm -rf "$stage"' EXIT
cp -R dist/VYRO.app "$stage/"
ln -s /Applications "$stage/Applications"
rm -f "$DMG"
hdiutil create -quiet -volname "VYRO" -srcfolder "$stage" -fs APFS -format ULFO "$DMG"
if [[ "$IDENTITY" != "-" ]]; then
  codesign --force --sign "$IDENTITY" --timestamp "$DMG"
  if [[ -n "${NOTARY_APPLE_ID:-}" ]]; then
    xcrun notarytool submit "$DMG" --apple-id "$NOTARY_APPLE_ID" --team-id "$NOTARY_TEAM_ID" \
      --password "$NOTARY_PASSWORD" --wait
    xcrun stapler staple "$DMG"
  fi
fi
(cd dist && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256")
echo "$DMG"
