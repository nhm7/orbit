#!/usr/bin/env bash
set -euo pipefail

APP_NAME="Orbit"
VERSION="${VERSION:-0.1.0}"
DIST_DIR="dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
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
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "${APP_BUNDLE}/Contents/Info.plist"

# Build .icns from macOS iconset PNGs
for png in "${SRC_ICON_DIR}"/icon_*.png; do
  cp "${png}" "${ICONSET_DIR}/$(basename "${png}")"
done
iconutil --convert icns "${ICONSET_DIR}" --output "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"

# Sign (Developer ID if supplied, otherwise ad-hoc)
SIGN_ID="${CODESIGN_IDENTITY:--}"
codesign --force --deep --options runtime --sign "${SIGN_ID}" "${APP_BUNDLE}" 2>/dev/null \
  || codesign --force --deep --sign "${SIGN_ID}" "${APP_BUNDLE}"
codesign --verify --deep --strict "${APP_BUNDLE}"

ARCHIVE_NAME="${APP_NAME}-${VERSION}-arm64-macos.zip"
ditto -c -k --keepParent "${APP_BUNDLE}" "${DIST_DIR}/${ARCHIVE_NAME}"
shasum -a 256 "${DIST_DIR}/${ARCHIVE_NAME}" | tee "${DIST_DIR}/${ARCHIVE_NAME}.sha256"

echo "Built ${DIST_DIR}/${ARCHIVE_NAME}"
