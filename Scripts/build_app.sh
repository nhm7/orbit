#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

APP_NAME="Orbit"
VERSION="${VERSION:-0.1.0}"
DIST_DIR="${ROOT_DIR}/dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
DMG_STAGING="${DIST_DIR}/dmg-root"
ICONSET_DIR="${ROOT_DIR}/.build/AppIcon.iconset"
SRC_ICON_DIR="${ROOT_DIR}/Sources/Orbit/Resources/Assets.xcassets/AppIcon.appiconset"
trap 'rm -rf "${ICONSET_DIR}" "${DMG_STAGING}"' EXIT

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: Orbit must be built on macOS." >&2
  exit 1
fi

if [[ "$(uname -m)" != "arm64" ]]; then
  echo "Error: Orbit supports Apple Silicon (arm64) only." >&2
  exit 1
fi

BUILD_NUMBER="${BUILD_NUMBER:-${GITHUB_RUN_NUMBER:-1}}"
if [[ ! "${VERSION}" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?([+-][0-9A-Za-z.-]+)?$ ]]; then
  echo "Error: invalid VERSION '${VERSION}'" >&2
  exit 1
fi
if [[ ! "${BUILD_NUMBER}" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]]; then
  echo "Error: invalid BUILD_NUMBER '${BUILD_NUMBER}'" >&2
  exit 1
fi

echo "Building ${APP_NAME} v${VERSION} (arm64, macOS 26+)..."
swift build -c release --arch arm64
BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path 2>/dev/null | tail -n 1)"
BINARY_PATH="${BIN_DIR}/${APP_NAME}"
if [[ ! -f "${BINARY_PATH}" ]]; then
  BINARY_PATH=".build/arm64-apple-macosx/release/${APP_NAME}"
fi
if [[ ! -f "${BINARY_PATH}" ]]; then
  BINARY_PATH=".build/release/${APP_NAME}"
fi
if [[ ! -f "${BINARY_PATH}" ]]; then
  echo "Error: built binary not found for ${APP_NAME}" >&2
  exit 1
fi

rm -rf "${DIST_DIR}" "${ICONSET_DIR}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources" "${ICONSET_DIR}"

cp "${BINARY_PATH}" "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}"
cp Resources/Info.plist "${APP_BUNDLE}/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString ${VERSION}" "${APP_BUNDLE}/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion ${BUILD_NUMBER}" "${APP_BUNDLE}/Contents/Info.plist"
plutil -lint "${APP_BUNDLE}/Contents/Info.plist" >/dev/null

ARCHS="$(lipo -archs "${APP_BUNDLE}/Contents/MacOS/${APP_NAME}")"
if [[ "${ARCHS}" != "arm64" ]]; then
  echo "Error: expected arm64-only binary, got '${ARCHS}'" >&2
  exit 1
fi

# Build .icns from macOS iconset PNGs (bash 3.2 safe with set -u)
icon_count=0
for png in "${SRC_ICON_DIR}"/icon_*.png; do
  [[ -f "${png}" ]] || continue
  cp "${png}" "${ICONSET_DIR}/$(basename "${png}")"
  icon_count=$((icon_count + 1))
done
if [[ "${icon_count}" -eq 0 ]]; then
  echo "Error: No icon_*.png files found in ${SRC_ICON_DIR}" >&2
  exit 1
fi
iconutil --convert icns "${ICONSET_DIR}" --output "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"

# Sign (Developer ID if supplied, otherwise ad-hoc)
SIGN_ID="${CODESIGN_IDENTITY:--}"
if [[ "${SIGN_ID}" == "-" ]]; then
  if ! codesign --force --deep --options runtime --sign "-" "${APP_BUNDLE}"; then
    echo "Note: ad-hoc hardened runtime signing failed; falling back to standard ad-hoc signing." >&2
    codesign --force --deep --sign "-" "${APP_BUNDLE}"
  fi
else
  codesign --force --deep --options runtime --timestamp --sign "${SIGN_ID}" "${APP_BUNDLE}"
fi
codesign --verify --deep --strict "${APP_BUNDLE}"

# 1. ZIP archive (used by Homebrew Cask)
ARCHIVE_NAME="${APP_NAME}-${VERSION}-arm64-macos.zip"
ditto -c -k --keepParent "${APP_BUNDLE}" "${DIST_DIR}/${ARCHIVE_NAME}"
unzip -tq "${DIST_DIR}/${ARCHIVE_NAME}" >/dev/null
(cd "${DIST_DIR}" && shasum -a 256 "${ARCHIVE_NAME}" > "${ARCHIVE_NAME}.sha256" && shasum -a 256 -c "${ARCHIVE_NAME}.sha256" >/dev/null)
cat "${DIST_DIR}/${ARCHIVE_NAME}.sha256"

# 2. DMG drag-to-Applications installer (direct download alternative to Homebrew)
DMG_NAME="${APP_NAME}-${VERSION}-arm64.dmg"
mkdir -p "${DMG_STAGING}"
ditto "${APP_BUNDLE}" "${DMG_STAGING}/${APP_NAME}.app"
ln -s /Applications "${DMG_STAGING}/Applications"
hdiutil create -volname "${APP_NAME}" -srcfolder "${DMG_STAGING}" -ov -format UDZO "${DIST_DIR}/${DMG_NAME}"
hdiutil verify "${DIST_DIR}/${DMG_NAME}"
(cd "${DIST_DIR}" && shasum -a 256 "${DMG_NAME}" > "${DMG_NAME}.sha256" && shasum -a 256 -c "${DMG_NAME}.sha256" >/dev/null)
cat "${DIST_DIR}/${DMG_NAME}.sha256"

echo "Built dist/${ARCHIVE_NAME} and dist/${DMG_NAME}"
