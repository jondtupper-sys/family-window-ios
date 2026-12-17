#!/usr/bin/env bash
# Builds Family Window (both targets) on Jon's Mac, driven from this Linux box over SSH.
# Mirrors ../lcars-ios/scripts/mac-build.sh's approach and signing fallback.
#
#   scripts/mac-build.sh sim                 simulator build only (no signing needed)
#   scripts/mac-build.sh device               device build, signed if possible
#
# If a signed device build fails specifically on codesign/keychain
# (errSecInternalComponent — an SSH session has no unlocked login keychain
# signing-identity ACL), this falls back to one unsigned, unprovisioned
# build purely to confirm the Swift itself compiles for a device target,
# and says plainly that Jon needs to press Run in Xcode once.
set -euo pipefail

MODE="${1:-sim}"
MAC_HOST="jons-mac-ts"
MAC_DIR="family-window-ios"
BUNDLE_ID="uk.co.tuppernet.familywindow"
DEVICE_UDID="00008160-001654E93CA00036" # Tuppers iPhone — same device as lcars-ios

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_LOG="$(mktemp -t family-window-ios-build.XXXXXX)"

echo "==> Syncing $REPO_DIR to $MAC_HOST:~/$MAC_DIR"
rsync -a \
  --exclude='.git' \
  --exclude='*.xcodeproj' \
  --exclude='build/' \
  --exclude='DerivedData/' \
  "$REPO_DIR/" "$MAC_HOST:$MAC_DIR/"

echo "==> Regenerating Xcode project from project.yml"
ssh "$MAC_HOST" "cd $MAC_DIR && ~/.local/xcodegen/bin/xcodegen generate --spec project.yml"

if [[ "$MODE" == "sim" ]]; then
  echo "==> Building for iOS Simulator (log: $BUILD_LOG)"
  ssh "$MAC_HOST" "cd $MAC_DIR && xcodebuild -project FamilyWindow.xcodeproj -scheme FamilyWindow -configuration Debug -destination 'generic/platform=iOS Simulator' build" 2>&1 | tee "$BUILD_LOG"
  echo "==> Simulator build OK."
  exit 0
fi

echo "==> Building for device $DEVICE_UDID (log: $BUILD_LOG)"
if ssh "$MAC_HOST" "cd $MAC_DIR && xcodebuild -project FamilyWindow.xcodeproj -scheme FamilyWindow -configuration Debug -destination 'id=$DEVICE_UDID' -allowProvisioningUpdates build" 2>&1 | tee "$BUILD_LOG"; then
  echo "==> Signed device build OK."
else
  if grep -qE 'errSecInternalComponent|Code ?Sign(ing)? error|requires a development team' "$BUILD_LOG"; then
    echo "==> Signed build failed on codesign/keychain, not on the code itself."
    echo "==> Falling back to one unsigned build to confirm the Swift compiles:"
    ssh "$MAC_HOST" "cd $MAC_DIR && xcodebuild -project FamilyWindow.xcodeproj -scheme FamilyWindow -configuration Debug -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build" 2>&1 | tee "${BUILD_LOG}.unsigned"
    echo "==> Unsigned build clean. Jon needs to open FamilyWindow.xcodeproj and press Run"
    echo "    once (Product > Run on Tuppers iPhone) to grant the keychain's signing"
    echo "    identity 'Always Allow' for codesign over SSH afterwards."
    exit 0
  fi
  echo "==> Build failed for a reason other than codesign/keychain — see $BUILD_LOG" >&2
  exit 1
fi
