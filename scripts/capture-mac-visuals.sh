#!/bin/zsh
# Renders the real Mac views with synthetic data into PNGs (Debug-only snapshot mode) and
# verifies them against the run's manifest. Uses a separate bundle identity and ephemeral
# BROWSER_TESTING state; never touches installed apps or their data.
#
# usage: scripts/capture-mac-visuals.sh [--glass] [--key] [output-directory]
#   ORIV_BATCH_VISUALS=crash captures the Mac crash notice, sheets and Privacy setting.
#   ORIV_BATCH_VISUALS=assistant captures the assistant and its Settings pane.
#   --glass    capture loaded-page fixtures. Background mode writes labelled page
#              snapshots and opaque layout fallbacks, skipping compositor/glass.
#              Approved foreground mode uses only this app's validated window IDs.
#   --key      request key-window behaviour without app activation in background mode.
#   --active   legacy alias for --key; activation additionally needs ORIV_FOREGROUND_UI=1.
#   ORIV_BACKGROUND_UI=1 is the default. Foreground UI requires orchestrator approval.
#   ORIV_GLASS_SCENE=sidebar captures the fixed-sidebar acceptance matrix.
#   ORIV_GLASS_SCENE=sidebar-color captures Balanced tints and the Settings control.
#   ORIV_GLASS_SCENE=sidebar-chromatic captures the selected row, pins and accessibility fallbacks.
#   ORIV_GLASS_SCENE=sidebar-width captures the expanded sidebar and inventories the File menu.
#   ORIV_GLASS_SCENE=landing captures the oriv.dev product shots: each profile colour and Site Privacy.
#   ORIV_GLASS_SCENE=panel-states captures Undo, downloads, a changed protection, a notice and Increase Contrast.
#   The default PID-validated PNG bridge captures only the app's own window IDs.
#   ORIV_CAPTURE_RENDERER=inprocess opts into ScreenCaptureKit instead.
#   The output directory must not exist or must be empty. Default: build/visual-runs/<timestamp>-mac
set -euo pipefail
source "${0:A:h}/local-checks.sh"
run_alone "${0:A}" "$@"
cd "${0:A:h:h}"
export ORIV_BACKGROUND_UI="${ORIV_BACKGROUND_UI:-1}"
if [[ "$ORIV_BACKGROUND_UI" != 1 && "${ORIV_FOREGROUND_UI:-}" != 1 ]]; then
  echo "Foreground UI requires ORIV_FOREGROUND_UI=1 and orchestrator approval." >&2; exit 2
fi
GLASS=0
if [[ "${1:-}" == "--glass" ]]; then GLASS=1; shift; fi
ACTIVATE=0
if [[ "${1:-}" == "--active" || "${1:-}" == "--key" ]]; then ACTIVATE=1; shift; fi
if [[ "$GLASS" == 1 && "$ORIV_BACKGROUND_UI" != 1 ]]; then
  swift -e 'import CoreGraphics; import Foundation
    let state = CGSessionCopyCurrentDictionary() as? [String: Any]
    if CGDisplayIsAsleep(CGMainDisplayID()) != 0 || state?["CGSSessionScreenIsLocked"] as? Bool == true {
      fputs("Owned-window capture requires an unlocked, awake Mac display.\n", stderr); exit(2)
    }'
fi
STAMP="$(date +%Y%m%d-%H%M%S)"
OUT="${1:-build/visual-runs/$STAMP-mac}"
if [[ -e "$OUT" && -n "$(ls -A "$OUT" 2>/dev/null)" ]]; then
  echo "refusing to write into non-empty $OUT; choose a new directory" >&2; exit 1
fi
RUN_ID="$STAMP-$$-$RANDOM"
DERIVED=build/visual-snapshots-mac
mkdir -p "$DERIVED"
# The same build the Mac tests use, copied under its own name and bundle ID, so captures don't
# compile the app a second time and still never touch another app's data.
BUILD=build/tests-mac
xcodebuild -project PersonalBrowser.xcodeproj -scheme PersonalBrowser -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath "$BUILD" build-for-testing > "$DERIVED.log" 2>&1 \
  || { tail -20 "$DERIVED.log"; echo "build failed" >&2; exit 1; }
APP="$DERIVED/Oriv-Snapshots.app"
rm -rf "$APP"
ditto "$BUILD/Build/Products/Debug/Oriv-Dev.app" "$APP"
# The tests and the AutoFill extension belong to the original app.
rm -rf "$APP/Contents/PlugIns"
mv "$APP/Contents/MacOS/Oriv-Dev" "$APP/Contents/MacOS/Oriv-Snapshots"
for key value in CFBundleIdentifier local.personalbrowser.snapshots CFBundleExecutable Oriv-Snapshots \
  CFBundleName Oriv-Snapshots CFBundleDisplayName Oriv-Snapshots; do
  plutil -replace "$key" -string "$value" "$APP/Contents/Info.plist"
done
# Signed with the app's own permissions, without the extra ones Xcode adds for running tests.
cp Apps/macOS/PersonalBrowser.entitlements "$DERIVED/entitlements.plist"
plutil -insert 'com\.apple\.security\.get-task-allow' -bool true "$DERIVED/entitlements.plist"
codesign --force --sign - --entitlements "$DERIVED/entitlements.plist" "$APP" 2>/dev/null
SRC="$HOME/Library/Containers/local.personalbrowser.snapshots/Data/tmp/OrivVisualSnapshots/$RUN_ID"
cleanup() {
  # A failed capture must not leave this run's isolated app running.
  if [[ "$GLASS" == 1 && -f "$SRC/capture-request.json" ]]; then
    python3 -I - "$SRC/capture-request.json" "$APP" <<'CLEANUP'
import json, os, pathlib, signal, subprocess, sys
try:
    request = json.loads(pathlib.Path(sys.argv[1]).read_text())
    pid = int(request['pid'])
    expected = str(pathlib.Path(sys.argv[2]).resolve() / 'Contents/MacOS/Oriv-Snapshots')
    actual = subprocess.check_output(['/bin/ps', '-p', str(pid), '-o', 'comm='], text=True).strip()
    if actual == expected: os.kill(pid, signal.SIGTERM)
except (OSError, ValueError, KeyError, subprocess.CalledProcessError):
    pass
CLEANUP
  fi
}
trap cleanup EXIT

if [[ "$GLASS" == 1 ]]; then
  launch_args=()
  if [[ "${ORIV_GLASS_SCENE:-}" == p3-rtl ]]; then
    launch_args=(--args -AppleTextDirection YES -NSForceRightToLeftWritingDirection YES)
  fi
  # ORIV_CAPTURE_FRONT=1 launches in front so captured windows look active (product shots).
  open_background=(-g)
  if [[ "${ORIV_CAPTURE_FRONT:-}" == 1 && "${ORIV_FOREGROUND_UI:-}" == 1 ]]; then open_background=(); fi
  /usr/bin/open "${open_background[@]}" -n -W --env ORIV_BACKGROUND_UI="$ORIV_BACKGROUND_UI" --env ORIV_FOREGROUND_UI="${ORIV_FOREGROUND_UI:-}" --env BROWSER_TESTING=1 --env ORIV_VISUAL_SNAPSHOTS=1 \
    --env ORIV_SNAPSHOT_RUN_ID="$RUN_ID" --env ORIV_SNAPSHOT_ACTIVATE="$ACTIVATE" --env ORIV_CAPTURE_RENDERER="${ORIV_CAPTURE_RENDERER:-}" --env ORIV_SIDEBAR_COLLAPSED="${ORIV_SIDEBAR_COLLAPSED:-}" --env ORIV_GLASS_SCENE="${ORIV_GLASS_SCENE:-all}" --env ORIV_LANDING_APPEARANCE="${ORIV_LANDING_APPEARANCE:-}" --env ORIV_CHROME_TIMING="${ORIV_CHROME_TIMING:-}" --env ORIV_FULLSCREEN_EVIDENCE="${ORIV_FULLSCREEN_EVIDENCE:-}" --env ORIV_SCROLL_EVIDENCE="${ORIV_SCROLL_EVIDENCE:-}" --env ORIV_LIVE_SITES="${ORIV_LIVE_SITES:-}" --env ORIV_LIVE_DARK_INDICES="${ORIV_LIVE_DARK_INDICES:-}" --env ORIV_LIVE_SCROLL_INDICES="${ORIV_LIVE_SCROLL_INDICES:-}" \
    "$APP" "${launch_args[@]}" > "$DERIVED.run.log" 2>&1 &
else
  ORIV_BACKGROUND_UI="$ORIV_BACKGROUND_UI" ORIV_FOREGROUND_UI="${ORIV_FOREGROUND_UI:-}" BROWSER_TESTING=1 ORIV_VISUAL_SNAPSHOTS=1 ORIV_SNAPSHOT_RUN_ID="$RUN_ID" ORIV_SNAPSHOT_ACTIVATE="$ACTIVATE" ORIV_BATCH_VISUALS="${ORIV_BATCH_VISUALS:-}" \
    "$APP/Contents/MacOS/Oriv-Snapshots" > "$DERIVED.run.log" 2>&1 &
fi
PID=$!
DEFAULT_TICKS=540
if [[ "$GLASS" == 1 ]]; then DEFAULT_TICKS=900; fi
if [[ "${ORIV_GLASS_SCENE:-}" == design-system ]]; then DEFAULT_TICKS=540; fi
for _ in $(seq 1 "${ORIV_CAPTURE_TICKS:-$DEFAULT_TICKS}"); do
  kill -0 $PID 2>/dev/null || break
  if [[ "$GLASS" == 1 && -f "$SRC/capture-request.json" ]]; then
    python3 -I - "$SRC" "$APP" <<'CAPTURE'
import json, pathlib, subprocess, sys, time
root = pathlib.Path(sys.argv[1]); request = json.loads((root / 'capture-request.json').read_text())
expected = str(pathlib.Path(sys.argv[2]).resolve() / 'Contents/MacOS/Oriv-Snapshots')
actual = subprocess.check_output(['/bin/ps', '-p', str(int(request['pid'])), '-o', 'comm='], text=True).strip()
if actual != expected: raise SystemExit('refusing another process window: ' + actual)
name = request['name']
if not name.startswith('mac-glass-') or not name.replace('-', '').isalnum(): raise SystemExit('invalid capture name')
destination = root / (name + '-live.png')
if not destination.exists() and not (root / 'capture-error.json').exists():
    temporary = root / (name + '-pending.png')
    for attempt in range(15):
        capture = subprocess.run(['/usr/sbin/screencapture', '-x', '-o', '-l' + str(int(request['windowID'])), str(temporary)], capture_output=True)
        if capture.returncode == 0:
            temporary.rename(destination)
            break
        time.sleep(0.2)
    else:
        error = {'name': name, 'reason': 'owned-window capture failed: ' + capture.stderr.decode(errors='replace').strip()}
        (root / 'capture-error.json').write_text(json.dumps(error))
CAPTURE
  fi
  sleep 0.5
done
if kill -0 $PID 2>/dev/null; then kill $PID; echo "snapshot run timed out" >&2; exit 1; fi
STATUS=0; wait $PID || STATUS=$?

[[ -f "$SRC/manifest.json" ]] || { cat "$DERIVED.run.log" >&2; echo "no manifest produced (exit $STATUS)" >&2; exit 1; }
mkdir -p "$OUT"; OUT="$(cd "$OUT" && pwd)"
cp -p "$SRC"/manifest.json "$OUT"/
for snapshot in "$SRC"/*.png(N); do cp -p "$snapshot" "$OUT"/; done
if [[ "$GLASS" == 1 ]]; then
  for evidence in "$SRC"/*-geometry.json(N) "$SRC"/*-timing.json(N) "$SRC"/*-fullscreen.json(N) "$SRC"/*-scroll.json(N); do cp -p "$evidence" "$OUT"/; done
  if [[ "${ORIV_GLASS_SCENE:-}" == sidebar-width ]]; then cp -p "$SRC/file-menu.json" "$OUT/"; fi
fi

python3 -I - "$OUT" "$RUN_ID" "$STATUS" "$GLASS" <<'PY'
import datetime, hashlib, json, os, struct, sys
out, run_id, status = sys.argv[1], sys.argv[2], int(sys.argv[3])
m = json.load(open(os.path.join(out, "manifest.json")))
problems = []
if m["runID"] != run_id: problems.append(f"manifest is from run {m['runID']}, expected {run_id} (stale output)")
if status != 0: problems.append(f"snapshot app exited with status {status}")
problems += [f"scene failed: {f}" for f in m["failures"]]
expected = {
    "mac-01-start", "mac-02-start-empty", "mac-03-private-start", "mac-04-compact-sidebar",
    "mac-12-external-private", "mac-13-external-moved-to-personal",
    "mac-06-loaded-https", "mac-07-loaded-http", "mac-08-suggestions-keyboard", "mac-09-suggestions-similar",
    *["mac-10-library-" + pane for pane in ("bookmarks", "history", "devices")],
    *["mac-11-settings-" + pane for pane in ("general", "profiles", "continuity", "appearance", "privacy", "passwords", "extensions", "assistant", "agents", "about")],
}
if os.environ.get("ORIV_BATCH_VISUALS") == "crash":
    expected = {f"crash-{mode}-{scene}" for mode in ("light", "dark")
                for scene in ("notice", "choose", "report", "complete", "settings")}
if os.environ.get("ORIV_BATCH_VISUALS") == "assistant":
    expected = {f"assistant-{mode}-{scene}" for mode in ("light", "dark")
                for scene in ("menu", "empty", "answering", "long", "failure", "narrow", "settings", "unavailable")}
if os.environ.get("ORIV_BATCH_VISUALS") == "1":
    expected = {"mac-batch-" + part + "-" + mode for part in ("sidebar", "suggestions") for mode in ("light", "dark")}
if sys.argv[4] == "1": expected = {"mac-glass-" + mode for mode in ("light", "light-scrolled", "dark", "dark-scrolled", "theme", "theme-scrolled", "focused", "focused-dark", "focused-completion", "focused-completion-dark", "menu", "private", "reduced", "insecure", "start-light", "start-dark", "start-private", "start-focused", "start-narrow-772", "start-narrow-600", "start-short")}
if sys.argv[4] == "1" and os.environ.get("ORIV_GLASS_SCENE", "all") != "all": expected = {"mac-glass-" + os.environ["ORIV_GLASS_SCENE"]}
if os.environ.get("ORIV_GLASS_SCENE") == "landing":
    suffix = "-light" if os.environ.get("ORIV_LANDING_APPEARANCE") == "light" else ""
    expected = {"mac-glass-landing-" + name + suffix for name in ("personal", "work", "study", "site-privacy")}
if os.environ.get("ORIV_GLASS_SCENE") == "start-page":
    expected = {"mac-glass-" + mode for mode in ("start-light", "start-dark", "start-private", "start-focused", "start-narrow-772", "start-narrow-600", "start-short")}
if os.environ.get("ORIV_GLASS_SCENE") == "page-menu":
    expected = {"mac-glass-" + mode for mode in ("menu", "menu-dark", "menu-private", "menu-narrow")}
if os.environ.get("ORIV_GLASS_SCENE") == "sidebar":
    expected = {"mac-glass-sidebar-" + mode for mode in ("light", "purple", "dark", "collapsed", "fullscreen", "fullscreen-collapsed", "scrolled", "inactive", "minimum", "reduced", "rtl-largest", "covered")}
if os.environ.get("ORIV_GLASS_SCENE") == "private-v3":
    expected = {"mac-glass-private-v3-" + name for name in (
        "window-light", "window-dark", "window-black", "rail",
        "external-dark", "external-reduced", "external-increased",
        "external-narrow", "external-ultranarrow", "external-unknown-source",
        "mixed-light", "mixed-dark",
    )}
if os.environ.get("ORIV_GLASS_SCENE") == "sidebar-v3":
    expected = {f"mac-glass-sidebar-v3-{mode}-{tint}-{layout}"
                for mode in ("light", "dark", "black") for tint in ("graphite", "sky", "rose", "lavender")
                for layout in ("expanded", "rail")}
    expected |= {"mac-glass-sidebar-v3-" + name for name in ("light-graphite-220", "light-graphite-360",
                 "mixed-private", "private-rail", "increased-contrast", "rtl-360",
                 "dark-white-pins-220", "dark-white-pins-256", "dark-white-pins-360", "dark-white-high", "dark-white-solid",
                 "light-audio-states", "dark-audio-states", "light-overflow-sticky", "dark-overflow-sticky")}
    if m.get("backgroundUI", {}).get("enabled", False):
        evidence = {scene["name"] for scene in m.get("evidence", [])}
        missing = {name + "-synthetic-composite" for name in expected} - evidence
        if missing: problems.append(f"missing sidebar v3 evidence: {sorted(missing)}")
if os.environ.get("ORIV_GLASS_SCENE") == "sidebar-pins":
    expected = {f"mac-glass-sidebar-v3-pins-{mode}-{tint}-{width}"
                for mode in ("light", "dark", "black") for tint in ("graphite", "sky", "rose")
                for width in (220, 256, 360)}
    expected |= {f"mac-glass-sidebar-v3-pins-{mode}-{variant}"
                 for mode in ("light", "dark", "black") for variant in ("increased", "reduced", "rtl")}
    expected.add("mac-glass-sidebar-v3-pins-private")
    if m.get("backgroundUI", {}).get("enabled", False):
        evidence = {scene["name"] for scene in m.get("evidence", [])}
        missing = {name + "-synthetic-composite" for name in expected} - evidence
        if missing: problems.append(f"missing pinned tab evidence: {sorted(missing)}")
if os.environ.get("ORIV_GLASS_SCENE") == "sidebar-width":
    expected = {"mac-glass-sidebar-width-" + mode for mode in ("light", "dark", "rtl", "private")}
    if m.get("backgroundUI", {}).get("enabled", False):
        evidence = {scene["name"] for scene in m.get("evidence", [])}
        missing = {name + "-opaque-fallback" for name in expected} - evidence
        if missing: problems.append(f"missing sidebar width evidence: {sorted(missing)}")
if os.environ.get("ORIV_GLASS_SCENE") == "sidebar-b":
    expected = {f"mac-glass-sidebar-b-{count}-{mode}-{width}-{state}" for count in (12, 50, 100) for mode in ("light", "dark") for width in (820, 1280) for state in ("expanded", "rail")}
    expected |= {f"mac-glass-sidebar-b-12-{mode}-1280-{state}-{variant}"
                 for mode in ("light", "dark") for state in ("expanded", "rail")
                 for variant in ("hover", "focus", "reduced", "increased", "motion")}
    expected |= {f"mac-glass-sidebar-b-12-{mode}-1280-rail-{variant}"
                 for mode in ("light", "dark") for variant in ("peek", "search", "tooltip")}
    expected |= {f"mac-glass-sidebar-b-12-{mode}-760-expanded-narrow" for mode in ("light", "dark")}
    expected |= {f"mac-glass-sidebar-b-100-{mode}-1280-{state}-scrolled" for mode in ("light", "dark") for state in ("expanded", "rail")}
    expected |= {"mac-glass-sidebar-b-private-" + state for state in ("expanded", "rail")}
if os.environ.get("ORIV_GLASS_SCENE") == "sidebar-chromatic":
    names = {f"{mode}-{tint}-std" for mode in ("light", "dark")
             for tint in ("graphite", "sky", "rose", "lavender")}
    names |= {f"{mode}-sky-{state}" for mode in ("light", "dark") for state in ("pin", "rt", "ic")}
    names |= {"black-graphite-std", "dark-sky-high", "dark-sky-solid", "dark-rose-private",
              "dark-sky-rail", "dark-rose-rtl"}
    expected = {"mac-glass-sidebar-contrast-chromatic-" + name for name in names}
    if m.get("backgroundUI", {}).get("enabled", False):
        evidence = {scene["name"] for scene in m.get("evidence", [])}
        missing = {name + "-synthetic-composite" for name in expected} - evidence
        if missing: problems.append(f"missing Chromatic Glass evidence: {sorted(missing)}")
if os.environ.get("ORIV_GLASS_SCENE") == "sidebar-color":
    colors = ("graphite", "mulberry", "ocean", "fern", "amber", "slate",
              "rose", "peach", "butter", "mint", "sage", "sky", "lavender")
    sidebars = {f"mac-glass-sidebar-contrast-color-{color}-{mode}-{layout}"
                for color in colors for mode in ("light", "dark") for layout in ("expanded", "rail")}
    settings = {f"mac-glass-sidebar-color-settings-{mode}" for mode in ("light", "dark")}
    expected = sidebars | settings
    if m.get("backgroundUI", {}).get("enabled", False):
        evidence = {scene["name"] for scene in m.get("evidence", [])}
        missing = ({name + "-synthetic-composite" for name in sidebars} |
                   {name + "-opaque-fallback" for name in settings}) - evidence
        if missing: problems.append(f"missing sidebar color evidence: {sorted(missing)}")
if os.environ.get("ORIV_GLASS_SCENE") == "sidebar-opacity":
    expected = {f"mac-glass-sidebar-contrast-opacity-{mode}-{layout}-{level}"
                for mode in ("light", "dark", "t3-code") for layout in ("expanded", "rail")
                for level in ("balanced", "high", "solid")}
    expected.add("mac-glass-sidebar-contrast-opacity-settings")
    if m.get("backgroundUI", {}).get("enabled", False):
        evidence = {scene["name"] for scene in m.get("evidence", [])}
        missing = {name + "-synthetic-composite" for name in expected} - evidence
        if missing: problems.append(f"missing sidebar opacity composites: {sorted(missing)}")
if os.environ.get("ORIV_GLASS_SCENE") == "design-system":
    expected = {f"mac-glass-design-system-{theme}-{state}{suffix}" for theme in ("light", "dark", "black")
                for state in ("standard", "reduced", "increased")
                for suffix in ("", "-controls", "-rows", "-notices", "-states", "-passwords", "-page-bars", "-presentations", "-design-v3")}
    if m.get("backgroundUI", {}).get("enabled", False):
        evidence = {scene["name"] for scene in m.get("evidence", [])}
        missing = {name + "-opaque-fallback" for name in expected} - evidence
        if missing: problems.append(f"missing design system evidence: {sorted(missing)}")
if os.environ.get("ORIV_GLASS_SCENE") == "sidebar-opacity-pastels":
    expected = {f"mac-glass-sidebar-contrast-opacity-{theme}-{tint}-expanded-{level}"
                for theme in ("light", "dark")
                for tint in ("rose", "peach", "butter", "mint", "sage", "sky", "lavender", "profile")
                for level in ("balanced", "high", "solid")}
    if m.get("backgroundUI", {}).get("enabled", False):
        evidence = {scene["name"] for scene in m.get("evidence", [])}
        missing = {name + "-synthetic-composite" for name in expected} - evidence
        if missing: problems.append(f"missing pastel opacity composites: {sorted(missing)}")
if os.environ.get("ORIV_GLASS_SCENE") == "sidebar-contrast":
    expected = {f"mac-glass-sidebar-contrast-{mode}-{page}-{state}-{variant}"
                for mode in ("light", "dark") for page in ("white", "black", "purple")
                for state in ("expanded", "rail", "search") for variant in ("glass-input", "reduced", "increased")}
    if os.environ.get("ORIV_BACKGROUND_UI") == "1" and os.environ.get("ORIV_FOREGROUND_UI") != "1":
        evidence = {scene["name"] for scene in m.get("evidence", [])}
        missing = {name + "-synthetic-composite" for name in expected} - evidence
        if missing: problems.append(f"missing sidebar contrast composites: {sorted(missing)}")
if os.environ.get("ORIV_GLASS_SCENE") == "phase2":
    expected = {f"mac-glass-theme-{appearance}-{surface}" for appearance in ("light", "dark", "t3-code")
                for surface in ("expanded", "rail", "settings", "private")}
    if m.get("backgroundUI", {}).get("enabled", False):
        evidence = {scene["name"] for scene in m.get("evidence", [])}
        missing = {name + "-opaque-fallback" for name in expected} - evidence
        if missing: problems.append(f"missing theme evidence: {sorted(missing)}")
if os.environ.get("ORIV_GLASS_SCENE") == "settings-v3":
    expected = {f"mac-glass-settings-v3-{appearance}-{variant}-{pane}"
                for appearance in ("light", "dark", "black")
                for variant in ("standard", "reduced", "increased")
                for pane in ("general", "profiles", "continuity", "appearance", "privacy", "passwords", "extensions", "assistant", "agents", "about")}
    if m.get("backgroundUI", {}).get("enabled", False):
        evidence = {scene["name"] for scene in m.get("evidence", [])}
        missing = {name + "-opaque-fallback" for name in expected} - evidence
        if missing: problems.append(f"missing Settings evidence: {sorted(missing)}")
if os.environ.get("ORIV_GLASS_SCENE") == "tab-card":
    expected = {f"mac-glass-tab-card-{state}" for state in ("light", "dark", "black-rail", "light-short", "light-rtl")}
    if m.get("backgroundUI", {}).get("enabled", False):
        evidence = {scene["name"] for scene in m.get("evidence", [])}
        missing = {name + "-opaque-fallback" for name in expected} - evidence
        if missing: problems.append(f"missing tab card evidence: {sorted(missing)}")
if os.environ.get("ORIV_GLASS_SCENE") == "settings-search":
    expected = {f"mac-glass-settings-search-{appearance}-{state}"
                for appearance in ("light", "dark", "t3-code") for state in ("results", "empty", "opened")}
    if m.get("backgroundUI", {}).get("enabled", False):
        evidence = {scene["name"] for scene in m.get("evidence", [])}
        missing = {name + "-opaque-fallback" for name in expected} - evidence
        if missing: problems.append(f"missing Settings search evidence: {sorted(missing)}")
if os.environ.get("ORIV_GLASS_SCENE") == "panel-states":
    expected = {f"mac-glass-panel-states-{name}-{surface}" for name in ("light", "dark", "increased", "increased-dark")
                for surface in ("library-undo", "library-history", "library-downloads", "site-privacy-changed", "notice")}
    expected |= {f"mac-glass-panel-states-{name}-{surface}" for name in ("increased", "increased-dark")
                 for surface in ("website-data", "profiles", *["settings-" + pane for pane in
                                 ("general", "profiles", "continuity", "appearance", "privacy", "passwords", "extensions", "assistant", "agents", "about")])}
if os.environ.get("ORIV_GLASS_SCENE") == "settings-audit":
    surfaces = (
        "general", "profiles", "continuity", "appearance", "privacy", "passwords", "extensions", "assistant", "agents", "about",
        "website-data", "clear-browsing-data", "profiles-manager", "delete-profile",
        "acknowledgements", "site-privacy-popover", "password-help-popover", "library-bookmarks",
        "library-history", "library-downloads", "library-devices", "reader", "load-error",
        "start-page", "find-bar-and-browser-actions-trigger", "private-window",
    )
    expected = {f"mac-glass-settings-audit-{appearance}-{surface}"
                for appearance in ("light", "dark", "t3-code") for surface in surfaces}
    if m.get("backgroundUI", {}).get("enabled", False):
        evidence = {scene["name"] for scene in m.get("evidence", [])}
        missing = {name + "-opaque-fallback" for name in expected} - evidence
        if missing: problems.append(f"missing Settings audit evidence: {sorted(missing)}")
if os.environ.get("ORIV_GLASS_SCENE") == "phase2-contrast":
    expected = {f"mac-glass-sidebar-contrast-theme-{appearance}-{surface}-{variant}"
                for appearance in ("light", "dark", "t3-code")
                for surface in ("expanded", "rail")
                for variant in ("balanced", "high", "solid", "reduced", "increased")}
    evidence = {scene["name"] for scene in m.get("evidence", [])}
    if m.get("backgroundUI", {}).get("enabled", False):
        missing = {name + "-synthetic-composite" for name in expected} - evidence
        if missing: problems.append(f"missing theme contrast evidence: {sorted(missing)}")
if os.environ.get("ORIV_GLASS_SCENE") == "p3-rtl":
    expected = {f"mac-glass-rtl-{appearance}-{layout}" for appearance in ("light", "dark")
                for layout in ("expanded", "rail")}
if os.environ.get("ORIV_GLASS_SCENE") == "p3-github":
    expected = {"mac-glass-github-favicon"}
if os.environ.get("ORIV_GLASS_SCENE") == "p2":
    layout = {f"mac-glass-p2-{mode}-{state}" for mode in ("light", "dark")
              for state in ("expanded", "rail", "no-history")} | {"mac-glass-p2-private"}
    contrast = {f"mac-glass-sidebar-contrast-p2-{mode}-{variant}" for mode in ("light", "dark")
                for variant in ("glass-input", "reduced", "increased")}
    expected = layout | contrast
    if m.get("backgroundUI", {}).get("enabled", False):
        evidence = {scene["name"] for scene in m.get("evidence", [])}
        missing = ({name + "-opaque-fallback" for name in layout} |
                   {name + "-synthetic-composite" for name in contrast}) - evidence
        if missing: problems.append(f"missing P2 capture evidence: {sorted(missing)}")
    if not os.path.exists(os.path.join(out, "tab-menu-geometry.json")):
        problems.append("missing native tab menu inventory")
if os.environ.get("ORIV_GLASS_SCENE") == "sidebar-live":
    expected = {"mac-glass-sidebar-live-" + state for state in ("expanded", "rail", "overlay")}
if os.environ.get("ORIV_GLASS_SCENE") == "sidebar-attached":
    expected = {f"mac-glass-sidebar-attached-{mode}-{screen}-{layout}-{state}"
                for mode in ("light", "dark") for screen in ("windowed", "fullscreen")
                for layout in ("expanded", "rail", "overlay")
                for state in (("default",) if screen == "fullscreen" or layout == "overlay"
                              else ("default", "mouse-toggle", "mouse-row", "keyboard", "selected-focused"))}
elif os.environ.get("ORIV_LIVE_SITES"):
    expected = {f"mac-glass-site{i+1}" for i, _ in enumerate(os.environ["ORIV_LIVE_SITES"].split(","))}
if m.get("keyWindowsRequested", m["activated"]) and sys.argv[4] != "1": expected.add("mac-05-start-inactive-window")
if os.environ.get("ORIV_BACKGROUND_UI") == "1" and os.environ.get("ORIV_FOREGROUND_UI") != "1":
    audit = m.get("backgroundUI", {})
    if not audit.get("enabled") or not audit.get("accessory") or audit.get("samples", 0) < 1:
        problems.append("background UI policy/audit missing")
    if audit.get("frontmostViolations", 1) != 0 or audit.get("activationViolations", 1) != 0 or m["activated"]:
        problems.append("test app became active/frontmost during background capture")
    if audit.get("onscreenWindowViolations", 1) != 0 or audit.get("windowFrameSamples", 0) < 1:
        problems.append("test-app window overlapped a display or frame audit missing")
    if any(not window.get("outsideAllScreens", False) for window in m.get("windows", [])):
        problems.append("captured window overlaps a display")
expected -= {reason.split(":", 1)[0] for reason in m.get("skipped", []) if reason.startswith("mac-")}
actual = [scene["name"] for scene in m["scenes"]]
if len(actual) != len(expected) or set(actual) != expected:
    problems.append(f"scene inventory mismatch: missing={sorted(expected - set(actual))}, unexpected={sorted(set(actual) - expected)}; expected {len(expected)}, got {len(actual)}")
started = datetime.datetime.fromisoformat(m["startedAt"].replace("Z", "+00:00")).timestamp()
finished = datetime.datetime.fromisoformat(m["finishedAt"].replace("Z", "+00:00")).timestamp()
if finished < started: problems.append("run finished before it started")
listed = set()
for scene in m["scenes"] + m.get("evidence", []):
    path = os.path.join(out, scene["file"]); listed.add(scene["file"])
    if not os.path.exists(path): problems.append(f"missing {scene['file']}"); continue
    data = open(path, "rb").read()
    if hashlib.sha256(data).hexdigest() != scene["sha256"]: problems.append(f"checksum mismatch {scene['file']}")
    if os.path.getmtime(path) < started: problems.append(f"stale image {scene['file']}")
    if data[:8] != b"\x89PNG\r\n\x1a\n" or tuple(struct.unpack(">II", data[16:24])) != (scene["width"], scene["height"]):
        problems.append(f"invalid PNG dimensions {scene['file']}")
    expected_key = m.get("keyWindowsRequested", m["activated"]) and scene["name"] not in {"mac-05-start-inactive-window", "mac-glass-sidebar-inactive"}
    background = m.get("backgroundUI", {}).get("enabled", False)
    key_mismatch = (scene["keyWindow"] and not expected_key) if background else scene["keyWindow"] != expected_key
    if not scene["file"].endswith("-titlebar.png") and key_mismatch: problems.append(f"window activation mismatch {scene['file']}")
extra = {f for f in os.listdir(out) if f.endswith(".png")} - listed
extra = {f for f in extra if not any(x in f for x in ("-timing-", "-floating.", "-fullscreen.", "-reveal.", "-autohide.", "-returned."))}
extra = {f for f in extra if not (os.environ.get("ORIV_LIVE_SITES") and f.endswith("-strip.png"))}
if extra: problems.append(f"images not in manifest: {sorted(extra)}")
for note in m["limitations"]: print(f"limitation: {note}")
for reason in m.get("skipped", []): print(f"skipped: {reason}")
if problems:
    print("\n".join(problems), file=sys.stderr); sys.exit(1)
print(f"{len(m['scenes'])} compositor scenes, {len(m.get('evidence', []))} evidence images, {len(m.get('skipped', []))} explicit skips verified (run {run_id}, activated={m['activated']})")
PY

{
  echo "{"
  echo "  \"runID\": \"$RUN_ID\","
  echo "  \"gitHead\": \"$(git rev-parse HEAD)\","
  echo "  \"workingTreeDiffSHA256\": \"$( { git diff HEAD; git ls-files --others --exclude-standard -z Apps Packages scripts | xargs -0 shasum -a 256; } | shasum -a 256 | cut -d' ' -f1)\","
  echo "  \"macOS\": \"$(sw_vers -productVersion) ($(sw_vers -buildVersion))\","
  echo "  \"xcode\": \"$(xcodebuild -version | tr '\n' ' ' | sed 's/ *$//')\""
  echo "}"
} > "$OUT/run.json"
echo "$OUT"
