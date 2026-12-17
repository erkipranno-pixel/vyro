#!/bin/bash
# Regenerates Resources/AppIcon.icns and the README images from Resources/Brand/*.svg.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
swiftc -O scripts/render-svg.swift -o "$work/render"
mkdir "$work/AppIcon.iconset"
for size in 16 32 128 256 512; do
  "$work/render" Resources/Brand/vyro-icon.svg "$work/AppIcon.iconset/icon_${size}x${size}.png" $size
  "$work/render" Resources/Brand/vyro-icon.svg "$work/AppIcon.iconset/icon_${size}x${size}@2x.png" $((size * 2))
done
iconutil -c icns "$work/AppIcon.iconset" -o Resources/AppIcon.icns
"$work/render" Resources/Brand/vyro-icon.svg docs/images/icon.png 512
echo "Wrote Resources/AppIcon.icns and docs/images/icon.png"
