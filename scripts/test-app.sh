#!/bin/bash
# Builds and runs the app's unit tests.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
swiftc -swift-version 6 -default-isolation MainActor -target "$(uname -m)-apple-macosx14.0" \
  Tests/main.swift App/Android.swift App/AndroidSound.swift App/AndroidTools.swift App/AndroidWiFi.swift App/Wireless.swift -o build/app-tests
build/app-tests
