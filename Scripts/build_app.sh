#!/usr/bin/env bash
set -euo pipefail

APP_NAME="Orbit"
VERSION="${VERSION:-0.1.0}"
DIST_DIR="dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
DMG_STAGING="${DIST_DIR}/dmg-root"
ICONSET_DIR=".build/AppIcon.iconset"
SRC_ICON_DIR="Sources/Orbit/Resources/Assets.xcassets/AppIcon.appiconset"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: Orbit must be built on macOS." >&2
  exit 1
fi

if [[ "$(uname -m)" != "arm64" ]]; then
  echo "Error: Orbit supports Apple Silicon (arm64) only." >&2
  exit 1
fi

echo "Building ${APP_NAME} v${VERSION} (arm64, macOS 26+)..."
swift build -c release --arch arm64
BINARY_PATH=".build/arm64-apple-macosx/release/${APP_NAME}"
if [[ ! -f "${BINARY_PATH}" ]]; then
  BINARY_PATH=".build/release/${APP_NAME}"
fi

rm -rf "${DIST_DIR}" "${ICONSET_DIR}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources" "${ICONSET_DIR}"

cp "${BINARY_PATH}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp Resources/Info.plist "${APP_BUNDLE}/Contents/Info.plist"
BUILD_NUMBER="${BUILD_NUMBER:-${GITHUB_RUN_NUMBER:-1}}"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "${APP_BUNDLE}/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_NUMBER}" "${APP_BUNDLE}/Contents/Info.plist"

# Build .icns from macOS iconset PNGs
for png in "${SRC_ICON_DIR}"/icon_*.png; do
  cp "${png}" "${ICONSET_DIR}/$(basename "${png}")"
done
iconutil --convert icns "${ICONSET_DIR}" --output "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"

# Sign (Developer ID if supplied, otherwise ad-hoc)
SIGN_ID="${CODESIGN_IDENTITY:--}"
if ! codesign --force --deep --options runtime --sign "${SIGN_ID}" "${APP_BUNDLE}"; then
  echo "Note: hardened runtime signing failed; falling back to standard signing." >&2
  codesign --force --deep --sign "${SIGN_ID}" "${APP_BUNDLE}"
fi
codesign --verify --deep --strict "${APP_BUNDLE}"

# 1. ZIP archive (used by Homebrew Cask)
ARCHIVE_NAME="${APP_NAME}-${VERSION}-arm64-macos.zip"
ditto -c -k --keepParent "${APP_BUNDLE}" "${DIST_DIR}/${ARCHIVE_NAME}"
shasum -a 256 "${DIST_DIR}/${ARCHIVE_NAME}" | tee "${DIST_DIR}/${ARCHIVE_NAME}.sha256"

# 2. DMG drag-to-Applications installer (direct download alternative to Homebrew)
DMG_NAME="${APP_NAME}-${VERSION}-arm64.dmg"
mkdir -p "${DMG_STAGING}"
cp -R "${APP_BUNDLE}" "${DMG_STAGING}/${APP_NAME}.app"
ln -s /Applications "${DMG_STAGING}/Applications"
hdiutil create -volname "${APP_NAME}" -srcfolder "${DMG_STAGING}" -ov -format UDZO "${DIST_DIR}/${DMG_NAME}"
shasum -a 256 "${DIST_DIR}/${DMG_NAME}" | tee "${DIST_DIR}/${DMG_NAME}.sha256"
rm -rf "${DMG_STAGING}"

echo "Built ${DIST_DIR}/${ARCHIVE_NAME} and ${DIST_DIR}/${DMG_NAME}"
