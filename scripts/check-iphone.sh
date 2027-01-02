#!/bin/bash
# Runs the iPhone tests on a simulator.
#
# usage: scripts/check-iphone.sh [suite or suite/test]…
#   With no names it runs the whole list below. Names pick suites or tests of OrivMobileTests,
#   for example: scripts/check-iphone.sh MobilePasswordsTests DataNavigationTests/testOne
#
# Outside CI it builds first, then starts one simulator kept for these tests ("Oriv local tests"),
# clears the app from it, and shuts it down afterwards. CI makes a new simulator for each run.
#   ORIV_IOS_SIMULATOR_ID   use this simulator instead. The app is cleared from it too, but not its
#                           keychain, and it's shut down only if this script started it
#   ORIV_IOS_DERIVED_DATA   use this build folder. Keep it for test builds only
set -euo pipefail
source "$(dirname "$0")/local-checks.sh"
run_alone "$0" "$@"
cd "$(dirname "$0")/.."
export ORIV_BACKGROUND_UI=1
export TEST_RUNNER_CI="${CI:-false}"
export TEST_RUNNER_GITHUB_ACTIONS="${GITHUB_ACTIONS:-false}"
# xcodebuild strips the prefix when forwarding this value to the test host.
export TEST_RUNNER_ORIV_CI_TIMEOUT_SCALE="${ORIV_CI_TIMEOUT_SCALE:-1}"

mkdir -p build
output=$(mktemp -d "$PWD/build/iphone-quality.XXXXXX")
simulator="${ORIV_IOS_SIMULATOR_ID:-}"
derived="${ORIV_IOS_DERIVED_DATA:-build/tests-iphone}"
local_name='Oriv local tests'
owns_simulator=0
started_simulator=0
source scripts/browser-fixtures.sh
# Removes the app with its data and permissions. The simulator's keychain outlives the app, so it's
# reset too, but only on the simulator kept for these tests.
clear_app() {
  xcrun simctl uninstall "$simulator" "$app_id"
  xcrun simctl privacy "$simulator" reset all "$app_id"
  if [[ -z "${ORIV_IOS_SIMULATOR_ID:-}" ]]; then xcrun simctl keychain "$simulator" reset; fi
}
cleanup() {
  stop_browser_fixtures
  if [[ "$owns_simulator" == 1 ]]; then
    xcrun simctl shutdown "$simulator" >/dev/null 2>&1 || true
    xcrun simctl delete "$simulator"
  elif [[ "$started_simulator" == 1 ]]; then
    clear_app >/dev/null 2>&1 || true
    xcrun simctl shutdown "$simulator" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

{ sw_vers; xcodebuild -version; } | tee "$output/toolchain.log"
# Browser integration, model tests and functional UIKit cases that do not
# require frame-timing or gesture/rendering acceptance.
suites=(
  AppLinkTests
  BrowserEngineeringTests
  BrowserExperienceTests
  ContinuityIntegrationTests
  DataNavigationTests
  PrivacyIntegrationTests
  SiteIconAndSuggestionTests
  WebPlatformTests
  DeveloperToolsIntegrationTests
  MobileAppearanceTests
  MobileCloseTests
  MobileDesignTests
  MobileEarlierTabsTests
  MobilePageToolsTests
  MobileSuggestionTests
  MobileGridCardTests
  MobileLeavingTests
  MobileLinkQuestionTests
  MobileDownloadRecoveryTests
  MobilePasswordsTests
  TabGestureTests
  MobileGestureIntegrationTests/testNativeRefreshEndsOnFinishFailureCancelAndShortPagesBounce
  MobileGestureIntegrationTests/testRefreshInsetsRemainStableDuringSwiftUIUpdates
  MobileGestureIntegrationTests/testImageTransferUsesWebKitAndReturnsOriginalPNGBytes
  MobileGestureIntegrationTests/testGridAccessibilityMoveActionChangesOrderWithinItsSection
  MobileGestureIntegrationTests/testPrivateLinksStayInProfileAndCanMoveAsRegularOrPrivateTabs
  MobileGestureIntegrationTests/testNativeFindSessionPrefillsAndEndsWhenTabChanges
  MobileGestureIntegrationTests/testImageContextTrackingAndOwnedLinkMenuHasApprovedCommands
  MobileGestureIntegrationTests/testEditedSeveralPrivateAndBulkClosesAskAndRegularTabsAreRecoverable
  MobileGestureIntegrationTests/testInactiveProfileSuppressesExternalPromptAndDownload
  MobileGestureIntegrationTests/testArchivingInactiveProfileRefusesUnfinishedWorkAndReleasesController
  MobileGestureIntegrationTests/testSwitchTrimsInactiveProfileToSelectedPage
  MobileGestureIntegrationTests/testSwitchTrimsPagesThatWereBusyAtFirst
  MobileGestureIntegrationTests/testPrivateLinkUsesProfilePreferencesAndCanDeleteInactiveProfile
  MobileGestureIntegrationTests/testDeleteProfileConfirmationCapture
)
if [[ "${ORIV_GRID_TIMING_ONLY:-0}" == 1 ]]; then
  suites=(GridMorphTests/testMeasureThirtyTabsWithPrivateSelection GridMorphTests/testPrivateGridOpeningMatrix)
fi
if [[ $# -gt 0 ]]; then suites=("$@"); fi
selection=()
for suite in "${suites[@]}"; do selection+=("-only-testing:OrivMobileTests/$suite"); done
build=(-project PersonalBrowser.xcodeproj -scheme OrivMobile -configuration Debug
  -derivedDataPath "$derived" CODE_SIGNING_ALLOWED=NO)

runtime() {
  xcrun simctl list -j runtimes available | python3 -c '
import json, sys
runtimes = [r for r in json.load(sys.stdin)["runtimes"]
            if r["isAvailable"] and r["identifier"].startswith("com.apple.CoreSimulator.SimRuntime.iOS-")
            and int(r["version"].split(".")[0]) >= 26
            # Skip runtimes made for one device model, which reject the iPhone 17.
            and any(d["identifier"] == "com.apple.CoreSimulator.SimDeviceType.iPhone-17"
                    for d in r.get("supportedDeviceTypes", []))]
if not runtimes:
    sys.exit("No installed iOS Simulator runtime supports the iPhone 17")
print(max(runtimes, key=lambda r: tuple(map(int, r["version"].split("."))))["identifier"])
'
}
# The simulator kept for local runs, on the newest runtime. Prints nothing if there is none yet.
kept_simulator() {
  xcrun simctl list -j devices available | python3 -c '
import json, sys
name, runtime = sys.argv[1:]
print(next((d["udid"] for d in json.load(sys.stdin)["devices"].get(runtime, []) if d["name"] == name), ""))
' "$local_name" "$1"
}
new_simulator() { xcrun simctl create "$1" com.apple.CoreSimulator.SimDeviceType.iPhone-17 "$2"; }
# After every start a simulator spends minutes drawing widgets and wallpapers and looking through
# photos, which keeps several cores busy during the tests. Oriv uses none of these, so they stay off
# in the simulator kept for local runs. The setting lives in that simulator and counts from its next start.
turn_off_decoration() {
  local job
  for job in chronod PosterBoard photoanalysisd; do
    xcrun simctl spawn "$1" launchctl disable "user/foreground/com.apple.$job"
  done
}

if [[ "${CI:-false}" == true ]]; then
  action=test
  if [[ -z "$simulator" ]]; then
    newest=$(runtime)
    simulator=$(new_simulator 'Oriv CI iPhone' "$newest")
    owns_simulator=1
    printf 'iPhone 17 runtime %s\n' "$newest" | tee -a "$output/toolchain.log"
  fi
  xcrun simctl bootstatus "$simulator" -b 2>&1 | tee "$output/boot.log"
else
  # Compile before the simulator starts, so the two never compete.
  action=test-without-building
  xcodebuild "${build[@]}" -destination 'generic/platform=iOS Simulator' ARCHS=arm64 \
    build-for-testing 2>&1 | tee "$output/build.log"
  app=("$derived"/Build/Products/Debug-iphonesimulator/Oriv-Mobile-Dev.app)
  app_id=$(plutil -extract CFBundleIdentifier raw "$app/Info.plist")
  if [[ -z "$simulator" ]]; then
    newest=$(runtime)
    simulator=$(kept_simulator "$newest")
    if [[ -z "$simulator" ]]; then
      echo "Making the \"$local_name\" simulator. Setting it up can take 15 minutes, once. Later runs reuse it."
      simulator=$(new_simulator "$local_name" "$newest")
      xcrun simctl bootstatus "$simulator" -b > "$output/first-boot.log" 2>&1
      turn_off_decoration "$simulator"
      xcrun simctl shutdown "$simulator"
      # Once only: let the rest of its setup finish, instead of testing alongside it.
      export ORIV_QUIET_WAIT="${ORIV_QUIET_WAIT:-900}"
    fi
    printf 'iPhone 17 runtime %s\n' "$newest" | tee -a "$output/toolchain.log"
  fi
  [[ "$(xcrun simctl list devices booted)" == *"$simulator"* ]] || started_simulator=1
  xcrun simctl bootstatus "$simulator" -b 2>&1 | tee "$output/boot.log"
  clear_app
  wait_for_quiet_mac 2>&1 | tee "$output/cores.log"
fi
start_browser_fixtures "$output"

xcodebuild "${build[@]}" -destination "platform=iOS Simulator,id=$simulator" \
  -parallel-testing-enabled NO -collect-test-diagnostics never -test-timeouts-enabled YES \
  -default-test-execution-time-allowance 120 -maximum-test-execution-time-allowance 180 \
  -resultBundlePath "$output/OrivMobileTests.xcresult" "${selection[@]}" "$action" 2>&1 | tee "$output/native.log"
[[ ! -s "$output/cores.log" ]] || cat "$output/cores.log"
printf 'iPhone test artifacts: %s\n' "$output"
