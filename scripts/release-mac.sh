#!/bin/bash
# Builds the notarized Developer ID public beta with the release script from the OrivKit version
# pinned in project.yml, using the settings in Config/release.env. See docs/releasing.md.
#
#   ORIV_DEVELOPMENT_TEAM=<team> scripts/release-mac.sh [--verify-only | --publish]
set -euo pipefail
source "$(dirname "$0")/local-checks.sh"
run_alone "$0" "$@"
cd "$(dirname "$0")/.."
derived=build/release/DerivedData
xcodebuild -resolvePackageDependencies -project PersonalBrowser.xcodeproj -scheme OrivReleaseMac \
  -derivedDataPath "$derived" > /dev/null
bash "$derived/SourcePackages/checkouts/kit/tools/release-mac.sh" Config/release.env "$@"
# Once it's published, the archive with its dSYMs, the DMG and the logs in build/release/<version>
# are all that's needed. A failed, unpublished or --verify-only run keeps everything.
if [[ "${2:-}" == "" && "${1:-}" == --publish ]]; then remove_build_files "$derived"; fi
