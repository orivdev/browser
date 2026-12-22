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
exec bash "$derived/SourcePackages/checkouts/kit/tools/release-mac.sh" Config/release.env "$@"
