#!/bin/bash
# Runs the static checks, compiles the iPhone app, then runs the package and Mac tests.
#
# usage: scripts/check-browser.sh [suite or suite/test]…
#        scripts/check-browser.sh --package [name to match]…
#   With no names it runs everything. Names pick suites or tests of BrowserMacTests and run only
#   those; --package runs only the package's tests. For example:
#     scripts/check-browser.sh SidebarGlassTests PasswordsWindowTests/testLocks
#     scripts/check-browser.sh --package TitleCountTests
set -euo pipefail
source "$(dirname "$0")/local-checks.sh"
run_alone "$0" "$@"
cd "$(dirname "$0")/.."
export ORIV_BACKGROUND_UI="${ORIV_BACKGROUND_UI:-1}"
# xcodebuild strips TEST_RUNNER_ when forwarding variables to the test host.
export TEST_RUNNER_CI="${CI:-false}"
export TEST_RUNNER_GITHUB_ACTIONS="${GITHUB_ACTIONS:-false}"
if [[ "${1:-}" == --package ]]; then
  shift
  filters=()
  for name in "$@"; do filters+=(--filter "$name"); done
  exec swift test --package-path Packages/BrowserKit ${filters[@]+"${filters[@]}"}
fi
selection=()
for suite in "$@"; do selection+=("-only-testing:BrowserMacTests/$suite"); done
if [[ $# == 0 ]]; then
  python3 scripts/check-public-safety.py
  python3 scripts/check-browser-scope.py
  python3 scripts/check-password-fields.py
  python3 scripts/check-background-ui.py
  python3 scripts/check-contrast.py
  python3 scripts/check-design-tokens.py
  python3 scripts/check-project-version.py
  python3 scripts/check-privacy-manifest.py
fi
# Test builds have their own folders, shared by every script that tests or captures. Never use a plain
# `build` there: it lays out the packages differently, and the next test build can pick up its old modules.
action=test
[[ "${CI:-false}" == true ]] || action=test-without-building
mkdir -p build
quality_output=$(mktemp -d "$PWD/build/browser-quality.XXXXXX")
{ sw_vers; xcodebuild -version; } | tee "$quality_output/toolchain.log"
source scripts/browser-fixtures.sh
trap stop_browser_fixtures EXIT

if [[ $# == 0 ]]; then
  # Compile the iPhone app without booting a simulator or requiring signing. CI also compiles for
  # Intel Macs' simulators. Elsewhere this is the build check-iphone.sh tests, tests included.
  if [[ "${CI:-false}" == true ]]; then iphone=(-derivedDataPath build/mobile build)
  else iphone=(-derivedDataPath build/tests-iphone ARCHS=arm64 build-for-testing); fi
  xcodebuild -project PersonalBrowser.xcodeproj -scheme OrivMobile \
    -configuration Debug -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
    CODE_SIGNING_ALLOWED=NO "${iphone[@]}" \
    2>&1 | tee "$quality_output/mobile.log"
  swift test --package-path Packages/BrowserKit 2>&1 | tee "$quality_output/shared.log"
fi
# Compile the Mac app before the wait, so the wait comes right before the tests.
if [[ "${CI:-false}" != true ]]; then
  xcodebuild -project PersonalBrowser.xcodeproj -scheme PersonalBrowser \
    -configuration Debug -destination 'platform=macOS' \
    -derivedDataPath build/tests-mac build-for-testing 2>&1 | tee "$quality_output/build.log"
  wait_for_quiet_mac 2>&1 | tee "$quality_output/cores.log"
fi
start_browser_fixtures "$quality_output"
xcodebuild -project PersonalBrowser.xcodeproj -scheme PersonalBrowser \
  -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath build/tests-mac \
  -resultBundlePath "$quality_output/BrowserTests.xcresult" ${selection[@]+"${selection[@]}"} "$action" \
  2>&1 | tee "$quality_output/native.log"
[[ ! -s "$quality_output/cores.log" ]] || cat "$quality_output/cores.log"
if [[ $# -gt 0 ]]; then
  printf 'Mac test artifacts: %s\n' "$quality_output"
  exit
fi
codesign --verify --deep --strict build/tests-mac/Build/Products/Debug/Oriv-Dev.app
codesign -d --entitlements :- build/tests-mac/Build/Products/Debug/Oriv-Dev.app > "$quality_output/entitlements.plist" 2>/dev/null
python3 - "$quality_output/entitlements.plist" <<'PY'
import plistlib
import sys
with open(sys.argv[1], 'rb') as source:
    entitlements = plistlib.load(source)
for required in ('com.apple.security.app-sandbox', 'com.apple.security.network.client',
                 'com.apple.security.files.user-selected.read-write', 'com.apple.security.print'):
    if entitlements.get(required) is not True:
        raise SystemExit(f'Missing required browser entitlement: {required}')
for key in entitlements:
    if 'icloud' in key or 'application-groups' in key or key in ('com.apple.security.network.server', 'com.apple.security.personal-information.calendars'):
        raise SystemExit(f'Retired capability remains in built app: {key}')
PY
git diff --check
printf 'Browser check artifacts: %s\n' "$quality_output"
echo 'Review skipped media tests and complete the manual release checklist before distribution.'
