#!/bin/bash
# Photographs Oriv's iPhone screens for the App Store page.
#
# usage: ORIV_IOS_SIMULATOR_ID=<simulator> scripts/capture-store-screens.sh <empty folder>
#
# The screens are the real app with made-up sites (Apps/iOS/StoreScenes.swift). Start it once for each
# simulator size rather than from one script, so other heavy jobs get a turn in between.
set -euo pipefail
source "$(dirname "$0")/local-checks.sh"
run_alone "$0" "$@"
cd "$(dirname "$0")/.."
: "${ORIV_IOS_SIMULATOR_ID:?Set ORIV_IOS_SIMULATOR_ID to an iPhone simulator}"
: "${1:?Give a new or empty folder}"
mkdir -p "$1"; output=$(cd "$1" && pwd)
[[ -z $(ls -A "$output") ]] || { echo "Choose a new or empty folder." >&2; exit 2; }
work=$(mktemp -d)
trap 'xcrun simctl shutdown "$ORIV_IOS_SIMULATOR_ID" 2>/dev/null || true; rm -rf "$work"' EXIT
xcrun simctl bootstatus "$ORIV_IOS_SIMULATOR_ID" -b >/dev/null
# Widgets, wallpapers and photo analysis keep several cores busy. This counts from the next start.
for job in chronod PosterBoard photoanalysisd; do
  xcrun simctl spawn "$ORIV_IOS_SIMULATOR_ID" launchctl disable "user/foreground/com.apple.$job"
done
xcrun simctl status_bar "$ORIV_IOS_SIMULATOR_ID" override --time 9:41 --batteryState discharging --batteryLevel 100 --wifiBars 3 --cellularBars 4
xcodebuild -project PersonalBrowser.xcodeproj -scheme OrivStoreScreens -configuration Debug \
  -destination "platform=iOS Simulator,id=$ORIV_IOS_SIMULATOR_ID" \
  -derivedDataPath "${ORIV_IOS_DERIVED_DATA:-build/store-screens}" CODE_SIGNING_ALLOWED=NO \
  -collect-test-diagnostics never -resultBundlePath "$work/Store.xcresult" test > "$output/capture.log" 2>&1 \
  || { grep -E "error:|failed" "$output/capture.log" | head -20 >&2; exit 1; }
xcrun xcresulttool export attachments --path "$work/Store.xcresult" --output-path "$work/shots" >/dev/null
python3 - "$work/shots" "$output" <<'PY'
import json, os, shutil, sys
source, output = sys.argv[1:]
for test in json.load(open(os.path.join(source, 'manifest.json'))):
    for item in test['attachments']:
        name = item['suggestedHumanReadableName'].split('_')[0]
        if name[:1].isdigit():
            shutil.copy(os.path.join(source, item['exportedFileName']), os.path.join(output, name + '.png'))
PY
# App Store Connect refuses pictures with transparency.
for shot in "$output"/*.png; do sips -s format jpeg -s formatOptions 100 "$shot" --out "${shot%.png}.jpg" >/dev/null; done
ls "$output"
