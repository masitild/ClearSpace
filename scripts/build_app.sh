#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION_FILE="${PROJECT_DIR}/VERSION"
if [[ -f "${VERSION_FILE}" ]]; then
  DEFAULT_VERSION="$(tr -d '[:space:]' < "${VERSION_FILE}")"
else
  DEFAULT_VERSION="0.4.1"
fi
APP_VERSION="${APP_VERSION:-${DEFAULT_VERSION}}"
APP_BUILD="${APP_BUILD:-4}"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"

SCRATCH_PATH="${SCRATCH_PATH:-/tmp/clearspace-release-build}"
BUILD_DIR="${PROJECT_DIR}/build"
APP_DIR="${BUILD_DIR}/ClearSpace.app"
CONTENTS_DIR="${APP_DIR}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"
PREVIEW_PNG="${PROJECT_DIR}/docs/assets/app-icon.png"

mkdir -p /tmp/clang-mc /tmp/swift-mc /tmp/swift-home "${SCRATCH_PATH}" "${BUILD_DIR}"

CLANG_MODULE_CACHE_PATH=/tmp/clang-mc \
HOME=/tmp/swift-home \
swift build \
  --disable-sandbox \
  --configuration release \
  --package-path "${PROJECT_DIR}" \
  --scratch-path "${SCRATCH_PATH}" \
  --product ClearSpaceApp \
  -Xswiftc -module-cache-path \
  -Xswiftc /tmp/swift-mc

CLANG_MODULE_CACHE_PATH=/tmp/clang-mc \
HOME=/tmp/swift-home \
swift build \
  --disable-sandbox \
  --configuration release \
  --package-path "${PROJECT_DIR}" \
  --scratch-path "${SCRATCH_PATH}" \
  --product ClearSpaceMCP \
  -Xswiftc -module-cache-path \
  -Xswiftc /tmp/swift-mc

APP_BINARY="${SCRATCH_PATH}/release/ClearSpaceApp"
MCP_BINARY="${SCRATCH_PATH}/release/ClearSpaceMCP"

if [[ ! -f "${APP_BINARY}" ]]; then
  echo "ERROR: Expected built binary at ${APP_BINARY}" >&2
  exit 1
fi
if [[ ! -f "${MCP_BINARY}" ]]; then
  echo "ERROR: Expected built binary at ${MCP_BINARY}" >&2
  exit 1
fi

mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"
cp -f "${APP_BINARY}" "${MACOS_DIR}/ClearSpaceApp"
chmod +x "${MACOS_DIR}/ClearSpaceApp"

cp -f "${MCP_BINARY}" "${BUILD_DIR}/ClearSpaceMCP"
chmod +x "${BUILD_DIR}/ClearSpaceMCP"

# Generate custom macOS squircle AppIcon.icns directly using built-in AppKit (zero external deps).
if [[ "${1:-}" == "--update-preview" || ! -f "${PREVIEW_PNG}" ]]; then
  CLANG_MODULE_CACHE_PATH=/tmp/clang-mc \
  HOME=/tmp/swift-home \
  swift -module-cache-path /tmp/swift-mc "${PROJECT_DIR}/scripts/generate_icon.swift" "${RESOURCES_DIR}/AppIcon.icns" "${PREVIEW_PNG}"
else
  CLANG_MODULE_CACHE_PATH=/tmp/clang-mc \
  HOME=/tmp/swift-home \
  swift -module-cache-path /tmp/swift-mc "${PROJECT_DIR}/scripts/generate_icon.swift" "${RESOURCES_DIR}/AppIcon.icns"
fi

cat > "${CONTENTS_DIR}/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>ClearSpaceApp</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.clearspace.inspector</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>ClearSpace</string>
    <key>CFBundleDisplayName</key>
    <string>ClearSpace</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${APP_BUILD}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

# Strip Finder metadata xattrs that cause codesign to reject bundles synced/indexed under ~/Documents.
xattr -dr com.apple.FinderInfo "${APP_DIR}" 2>/dev/null || true

# Sign the bundle so Info.plist (CFBundleIdentifier) is bound into the signature.
# Defaults to ad-hoc signing (`-`); set CODESIGN_IDENTITY to a Developer ID Application cert for distribution.
if [[ "${CODESIGN_IDENTITY}" == "-" ]]; then
  codesign --force --deep --sign - "${APP_DIR}"
else
  codesign --force --deep --options runtime --timestamp --sign "${CODESIGN_IDENTITY}" "${APP_DIR}"
  if [[ -n "${NOTARY_PROFILE}" ]]; then
    NOTARY_ZIP="/tmp/clearspace-notarize-${APP_VERSION}.zip"
    ditto -c -k --keepParent "${APP_DIR}" "${NOTARY_ZIP}"
    xcrun notarytool submit "${NOTARY_ZIP}" --keychain-profile "${NOTARY_PROFILE}" --wait
    xcrun stapler staple "${APP_DIR}"
  fi
fi

# Prompt Finder to refresh the bundle icon cache.
touch "${APP_DIR}"

echo "Packaged ${APP_DIR} v${APP_VERSION} (with AppIcon.icns)"
echo "Packaged ${BUILD_DIR}/ClearSpaceMCP"
