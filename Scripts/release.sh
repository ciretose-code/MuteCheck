#!/bin/bash
# Scripts/release.sh — Archive, notarize, staple, package DMG, and publish to GitHub.
#
# One-time credential setup (stores in your keychain, never needs repeating):
#   xcrun notarytool store-credentials "eyeballs-notary" \
#     --key ~/Code/.private_keys/AuthKey_<KEY_ID>.p8 \
#     --key-id <KEY_ID> \
#     --issuer <ISSUER_ID>
#
# (Reuses the same "eyeballs-notary" keychain profile as the Eyeballs project --
# notarization credentials are tied to the Apple Developer team, not to a
# specific app, so one profile works for any app signed under that team.)
#
# Usage:
#   ./Scripts/release.sh
#
set -euo pipefail

# ── Config ─────────────────────────────────────────────────────────────────────
SCHEME="MicCheck"
PROJECT="MicCheck.xcodeproj"
EXPORT_OPTIONS="Scripts/ExportOptions.plist"
NOTARY_PROFILE="eyeballs-notary"   # keychain profile name from store-credentials
APP_NAME="MicCheck"

# ── Derived values ─────────────────────────────────────────────────────────────
ARCHIVE_PATH="build/${SCHEME}.xcarchive"
EXPORT_PATH="build/export"

PBXPROJ="${PROJECT}/project.pbxproj"

# ── 0. Preflight ───────────────────────────────────────────────────────────────
# The release is tagged on a commit, so it has to match what is on the remote.
if [ -n "$(git status --porcelain)" ]; then
  echo "error: uncommitted changes; commit or stash them first" >&2
  exit 1
fi
git fetch --quiet
if [ "$(git rev-parse HEAD)" != "$(git rev-parse '@{u}')" ]; then
  echo "error: branch is not in sync with its upstream; push or pull first" >&2
  exit 1
fi
gh auth status > /dev/null

# Nothing from an earlier run may be picked up by this one.
rm -rf "$ARCHIVE_PATH" "$EXPORT_PATH"
mkdir -p build

# ── 1. Increment build number ──────────────────────────────────────────────────
# Edited directly: `agvtool` would overwrite the $(CURRENT_PROJECT_VERSION)
# reference in Info.plist with a literal number.
SETTINGS=$(xcodebuild -project "$PROJECT" -scheme "$SCHEME" -showBuildSettings 2>/dev/null)
VERSION=$(echo "$SETTINGS" | awk '$1 == "MARKETING_VERSION" {print $3}')
PREVIOUS_BUILD=$(echo "$SETTINGS" | awk '$1 == "CURRENT_PROJECT_VERSION" {print $3}')
BUILD=$((PREVIOUS_BUILD + 1))
TAG="v${VERSION}.${BUILD}"
DMG_NAME="${APP_NAME}-${VERSION}.${BUILD}"
DMG_PATH="build/${DMG_NAME}.dmg"
echo "▶ ${APP_NAME} ${VERSION} (build ${BUILD}) → ${TAG}"

# Undo the bump if anything fails before it is committed.
trap 'git checkout --quiet -- "$PBXPROJ"' EXIT
sed -i '' "s/CURRENT_PROJECT_VERSION = ${PREVIOUS_BUILD};/CURRENT_PROJECT_VERSION = ${BUILD};/" "$PBXPROJ"

# ── 2. Archive ─────────────────────────────────────────────────────────────────
echo "▶ Archiving..."
xcodebuild archive \
  -project "$PROJECT" \
  -scheme "$SCHEME" \
  -configuration Release \
  -archivePath "$ARCHIVE_PATH" \
  -destination "generic/platform=macOS" \
  -allowProvisioningUpdates \
  -quiet

# ── 3. Export (Developer ID signed) ───────────────────────────────────────────
echo "▶ Exporting..."
xcodebuild -exportArchive \
  -archivePath "$ARCHIVE_PATH" \
  -exportPath "$EXPORT_PATH" \
  -exportOptionsPlist "$EXPORT_OPTIONS" \
  -allowProvisioningUpdates

# Locate the exported .app
APP_PATH=$(find "$EXPORT_PATH" -maxdepth 1 -name "*.app" | head -1)
if [ -z "$APP_PATH" ]; then
  echo "error: no .app found in ${EXPORT_PATH}" >&2
  exit 1
fi
echo "▶ Found app: ${APP_PATH}"

# ── 4. Create DMG (plain layout: app + Applications alias, no custom background) ──
echo "▶ Creating DMG..."

STAGING_DIR="build/dmg-staging"
rm -rf "$STAGING_DIR"
mkdir -p "$STAGING_DIR"
cp -r "$APP_PATH" "$STAGING_DIR/"
ln -s /Applications "$STAGING_DIR/Applications"

hdiutil create \
  -volname "${APP_NAME} ${VERSION}" \
  -srcfolder "$STAGING_DIR" \
  -fs HFS+ \
  -format UDZO \
  -imagekey zlib-level=9 \
  -ov \
  "$DMG_PATH"

rm -rf "$STAGING_DIR"

# ── 5. Notarize DMG ────────────────────────────────────────────────────────────
echo "▶ Notarizing (this takes a few minutes)..."
xcrun notarytool submit "$DMG_PATH" \
  --keychain-profile "$NOTARY_PROFILE" \
  --wait

# ── 6. Staple ─────────────────────────────────────────────────────────────────
echo "▶ Stapling..."
xcrun stapler staple "$DMG_PATH"

# ── 7. Verify ─────────────────────────────────────────────────────────────────
echo "▶ Verifying staple..."
xcrun stapler validate "$DMG_PATH"

# ── 8. Commit and push the build number ────────────────────────────────────────
echo "▶ Committing build number ${BUILD}..."
git add "$PBXPROJ"
git commit -m "Release ${TAG} (build ${BUILD})"
trap - EXIT
git push

# ── 9. Publish GitHub release, tagged on that commit ───────────────────────────
echo "▶ Publishing GitHub release ${TAG}..."
gh release create "$TAG" \
  "$DMG_PATH" \
  --target "$(git rev-parse HEAD)" \
  --title "${APP_NAME} ${TAG}" \
  --generate-notes

echo ""
echo "✅ Released: ${TAG}"
echo "   DMG: ${DMG_PATH}"
