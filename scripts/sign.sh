#!/bin/bash
# Signs every binary in the app from the inside out, then the app.
#   SIGN_IDENTITY="-" (default): ad-hoc, for local builds and releases without a Developer ID.
#   SIGN_IDENTITY="Developer ID Application: …": hardened runtime + timestamp, ready to notarize.
set -euo pipefail
cd "$(dirname "$0")/.."
APP=${1:?usage: sign.sh path/to/VYRO.app}
IDENTITY=${SIGN_IDENTITY:--}
options=(--force --sign "$IDENTITY")
if [[ "$IDENTITY" != "-" ]]; then options+=(--options runtime --timestamp); fi

# Libraries and extension modules first, then the Python executables.
while IFS= read -r -d '' file; do
  if file -b "$file" | grep -q 'Mach-O'; then
    case "$file" in
      */python/bin/*) ;;
      *) out=$(codesign "${options[@]}" "$file" 2>&1) || { echo "$out" >&2; exit 1; } ;;
    esac
  fi
done < <(find "$APP/Contents/Resources" -type f -print0)
for python in "$APP"/Contents/Resources/python/bin/python3*; do
  [[ -L "$python" ]] || codesign "${options[@]}" --entitlements Resources/Helper.entitlements "$python"
done
codesign "${options[@]}" --entitlements Resources/VYRO.entitlements "$APP"
codesign --verify --strict --deep "$APP"
echo "Signed $APP ($IDENTITY)"
