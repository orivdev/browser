#!/bin/bash
# The shipping Release configuration (no ORIV_BENCH) under its own name and container, for
# browserbench's equivalence check (docs/benchmarking.md, validation step 5).
set -euo pipefail
cd "$(dirname "$0")/../.."
app="$PWD/build/bench/release-derived/Build/Products/Release/Oriv-Release.app"
mkdir -p build/bench
xcodebuild -project PersonalBrowser.xcodeproj -scheme PersonalBrowser \
  -configuration Release -destination 'platform=macOS' -derivedDataPath build/bench/release-derived \
  ORIV_APP_NAME=Oriv-Release PRODUCT_BUNDLE_IDENTIFIER=local.personalbrowser.release \
  ENABLE_HARDENED_RUNTIME=NO build \
  > build/bench/release-build.log 2>&1 || { tail -80 build/bench/release-build.log >&2; exit 1; }
[[ $(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist") == local.personalbrowser.release ]]
codesign --verify --deep --strict "$app"
# Check benchmark-specific markers. Shipping Oriv also uses _webProcessIdentifier for Pulse.
if grep -rqa -e 'ORIV_BENCH_' -e 'BenchmarkTabMap' -e 'benchWebPid' "$app/Contents/MacOS" "$app/Contents/Frameworks" 2>/dev/null; then
  echo "bench-only symbols found in the Release build" >&2
  exit 1
fi
printf '%s\n' "$app"
