#!/usr/bin/env bash
# Sets the build number (CFBundleVersion, both the app and the Share Extension — App Store Connect
# rejects an upload whose extension's build differs from its app's) for the next TestFlight upload.
#
#   scripts/bump-build.sh            -> CURRENT_PROJECT_VERSION = UTC "YYYYMMDD.HHMM", e.g. 20261223.1405
#   scripts/bump-build.sh 20261224.1 -> exactly that
#
# App Store Connect needs every upload of the same version (MARKETING_VERSION, "1.0") to have a
# HIGHER build number than the last; a UTC date-time always is, with no counter to keep in sync
# between this Linux box and the Mac. Two integers (date, then time without leading zeros) because
# that's the format Apple documents for CFBundleVersion. Then run scripts/mac-build.sh device so the
# Mac's project is regenerated with it, and commit project.yml.
set -euo pipefail
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="${1:-$(date -u +%Y%m%d).$((10#$(date -u +%H%M)))}"
[[ "$BUILD" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || { echo "not a valid build number: $BUILD" >&2; exit 1; }
sed -i.bak -E "s/^(    CURRENT_PROJECT_VERSION: )\"[^\"]*\"/\1\"$BUILD\"/" "$REPO_DIR/project.yml"
rm -f "$REPO_DIR/project.yml.bak"
grep -q "CURRENT_PROJECT_VERSION: \"$BUILD\"" "$REPO_DIR/project.yml" || { echo "couldn't set CURRENT_PROJECT_VERSION in project.yml" >&2; exit 1; }
echo "Build number is now $BUILD (version $(sed -nE 's/^    MARKETING_VERSION: "(.*)"/\1/p' "$REPO_DIR/project.yml"))."
