#!/bin/bash
# Checks which files the release scripts delete, in a throwaway folder with stand-ins for Apple's
# tools and the shared release script. Nothing is built, signed, uploaded or published.
set -euo pipefail
repo="$(cd "$(dirname "$0")/.." && pwd)"
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
export HOME="$work/home" ORIV_HEAVY_JOB="$work/job" ORIV_DEVELOPMENT_TEAM=TEAM ORIV_ASC_ISSUER_ID=issuer ORIV_ASC_KEY_ID=KEY CI=false
mkdir -p "$HOME/.appstoreconnect/private_keys"; touch "$HOME/.appstoreconnect/private_keys/AuthKey_KEY.p8"
failures=0
expect() { # expect <exists|gone> <path> <what>
  local is=gone; [[ ! -e "$2" ]] || is=exists
  if [[ "$is" == "$1" ]]; then echo "ok   $3"; else echo "FAIL $3: $2 $is"; failures=$((failures + 1)); fi
}
start() {
  rm -rf "$work/app"; mkdir -p "$work/app"; cd "$work/app"
  cp -R "$repo/scripts" .; printf 'MARKETING_VERSION: 1.2.3\nCURRENT_PROJECT_VERSION: '"'"'9'"'"'\n' > project.yml
}

# Stand-ins. Bash passes exported functions on to the scripts, ahead of the real tools.
git() { :; }
codesign() { echo x; }
strings() { :; }
plutil() {
  case "$*" in
    *CFBundleIdentifier*) echo com.santhoshbalaji.oriv.ios ;;
    *CFBundleVersion*) echo 9 ;;
    *UIDeviceFamily*) echo '[1]' ;;
    *web-browser*) echo true ;;
    *UsageDescription*) return 1 ;;
  esac
}
xcodebuild() {
  local args="$*" kit=build/release/DerivedData/SourcePackages/checkouts/kit/tools archive
  if [[ "$args" == *-resolvePackageDependencies* ]]; then
    mkdir -p "$kit" build/release/1.2.3/App.xcarchive/dSYMs
    touch build/release/1.2.3/{Oriv.dmg,Oriv.dmg.sha256,archive.log}
    # Reads itself to the end, as bash does, and still needs DerivedData while it runs.
    echo '[[ -d build/release/DerivedData ]] && exit "${KIT_EXIT:-0}"' > "$kit/release-mac.sh"
  elif [[ "$args" == *-exportArchive* ]]; then
    [[ "${UPLOAD:-ok}" == ok ]] || return 1
    echo "${UPLOAD_SAYS:-EXPORT SUCCEEDED}"
  else
    archive=build/release-iphone/1.2.3-9/Oriv.xcarchive
    mkdir -p build/iPhoneReleaseDerivedData "$archive"/{dSYMs,Products/Applications/Oriv.app/PlugIns/OrivAutoFill.appex}
    touch "$archive"/Products/Applications/Oriv.app/{,PlugIns/OrivAutoFill.appex/}PrivacyInfo.xcprivacy
  fi
}
export -f git codesign strings plutil xcodebuild

mac=build/release/DerivedData kept=build/release/1.2.3
start; bash scripts/release-mac.sh --publish > /dev/null
expect gone $mac "Mac: published, build files deleted"
for file in App.xcarchive/dSYMs Oriv.dmg Oriv.dmg.sha256 archive.log; do expect exists "$kept/$file" "Mac: keeps $file"; done
start; status=0; KIT_EXIT=7 bash scripts/release-mac.sh --publish > /dev/null || status=$?
expect exists $mac "Mac: failed release keeps everything"
[[ $status == 7 ]] || { echo "FAIL Mac: exit status $status instead of 7"; failures=$((failures + 1)); }
start; bash scripts/release-mac.sh --verify-only > /dev/null; expect exists $mac "Mac: --verify-only keeps everything"
start; bash scripts/release-mac.sh > /dev/null; expect exists $mac "Mac: unpublished DMG keeps everything"

phone=build/iPhoneReleaseDerivedData archive=build/release-iphone/1.2.3-9
start; bash scripts/release-iphone.sh > /dev/null
expect gone $phone "iPhone: uploaded, build files deleted"
for file in Oriv.xcarchive/dSYMs Oriv.xcarchive/Products/Applications/Oriv.app archive.log upload.log; do expect exists "$archive/$file" "iPhone: keeps $file"; done
start; UPLOAD=fails bash scripts/release-iphone.sh > /dev/null 2>&1 && { echo "FAIL iPhone: a failed upload passed"; failures=$((failures + 1)); }
expect exists $phone "iPhone: failed upload keeps everything"
start; UPLOAD_SAYS="No result" bash scripts/release-iphone.sh > /dev/null 2>&1 && { echo "FAIL iPhone: an unconfirmed upload passed"; failures=$((failures + 1)); }
expect exists $phone "iPhone: unconfirmed upload keeps everything"

start; source scripts/local-checks.sh
mkdir -p elsewhere/DerivedData build/other; ln -s ../elsewhere build/release
remove_build_files build/release/DerivedData 2> /dev/null; expect exists elsewhere/DerivedData "Never deletes through a link"
remove_build_files build/other 2> /dev/null; expect exists build/other "Never deletes another folder"

[[ $failures == 0 ]] && echo "Release cleanup: PASS" || { echo "Release cleanup: $failures failed"; exit 1; }
