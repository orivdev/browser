#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."

build="$PWD/build/bench"
app="$build/WKHost.app"
mkdir -p "$build"
staging=$(mktemp -d "$build/wkhost.XXXXXX")
trap 'rm -rf "$staging"' EXIT
bundle="$staging/WKHost.app"
mkdir -p "$bundle/Contents/MacOS"
cp tools/wkhost/Info.plist "$bundle/Contents/Info.plist"
/usr/bin/plutil -lint -s "$bundle/Contents/Info.plist"
xcrun swiftc -swift-version 6 -O -parse-as-library -target "$(uname -m)-apple-macos26.0" \
  tools/wkhost/WKHost.swift -o "$bundle/Contents/MacOS/WKHost"
codesign --force --sign - "$bundle"
codesign --verify --strict "$bundle"
rm -rf "$app"
mv "$bundle" "$app"
printf '%s\n' "$app"
