#!/usr/bin/env bash
set -euo pipefail

APP_NAME="Orbit"
VERSION="${VERSION:-0.1.0}"
UNIVERSAL="${UNIVERSAL:-false}"
DIST_DIR="dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
ICONSET_DIR=".build/AppIcon.iconset"
SRC_ICON_DIR="Sources/Orbit/Resources/Assets.xcassets/AppIcon.appiconset"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: Orbit must be built on macOS." >&2
  exit 1
fi

echo "Building ${APP_NAME} v${VERSION} (universal=${UNIVERSAL})..."
if [[ "${UNIVERSAL}" == "true" ]]; then
  swift build -c release --arch arm64 --arch x86_64
  BINARY_PATH=".build/apple/Products/Release/${APP_NAME}"
else
  swift build -c release
  BINARY_PATH=".build/release/${APP_NAME}"
fi

rm -rf "${DIST_DIR}" "${ICONSET_DIR}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources" "${ICONSET_DIR}"

cp "${BINARY_PATH}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp Resources/Info.plist "${APP_BUNDLE}/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "${APP_BUNDLE}/Contents/Info.plist"

# Build .icns from generated macOS iconset PNGs
cp "${SRC_ICON_DIR}/icon_16x16.png" "${ICONSET_DIR}/icon_16x16.png"
cp "${SRC_ICON_DIR}/icon_16x16@2x.png" "${ICONSET_DIR}/icon_16x16@2x.png"
cp "${SRC_ICON_DIR}/icon_32x32.png" "${ICONSET_DIR}/icon_32x32.png"
cp "${SRC_ICON_DIR}/icon_32x32@2x.png" "${ICONSET_DIR}/icon_32x32@2x.png"
cp "${SRC_ICON_DIR}/icon_128x128.png" "${ICONSET_DIR}/icon_128x128.png"
cp "${SRC_ICON_DIR}/icon_128x128@2x.png" "${ICONSET_DIR}/icon_128x128@2x.png"
cp "${SRC_ICON_DIR}/icon_256x256.png" "${ICONSET_DIR}/icon_256x256.png"
cp "${SRC_ICON_DIR}/icon_256x256@2x.png" "${ICONSET_DIR}/icon_256x256@2x.png"
cp "${SRC_ICON_DIR}/icon_512x512.png" "${ICONSET_DIR}/icon_512x512.png"
cp "${SRC_ICON_DIR}/icon_512x512@2x.png" "${ICONSET_DIR}/icon_512x512@2x.png"
iconutil --convert icns "${ICONSET_DIR}" --output "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"

# Sign (Developer ID if supplied, otherwise ad-hoc so local/Homebrew installs run cleanly)
SIGN_ID="${CODESIGN_IDENTITY:--}"
codesign --force --deep --options runtime --sign "${SIGN_ID}" "${APP_BUNDLE}" 2>/dev/null \
  || codesign --force --deep --sign "${SIGN_ID}" "${APP_BUNDLE}"
codesign --verify --deep --strict "${APP_BUNDLE}"

ARCHIVE_NAME="${APP_NAME}-${VERSION}-macos.zip"
ditto -c -k --keepParent "${APP_BUNDLE}" "${DIST_DIR}/${ARCHIVE_NAME}"
shasum -a 256 "${DIST_DIR}/${ARCHIVE_NAME}" | tee "${DIST_DIR}/${ARCHIVE_NAME}.sha256"

echo "Built ${DIST_DIR}/${ARCHIVE_NAME}"
