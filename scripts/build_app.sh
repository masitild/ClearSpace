#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION_FILE="${PROJECT_DIR}/VERSION"
if [[ -f "${VERSION_FILE}" ]]; then
  DEFAULT_VERSION="$(tr -d '[:space:]' < "${VERSION_FILE}")"
else
  DEFAULT_VERSION="0.4.2"
fi
APP_VERSION="${APP_VERSION:-${DEFAULT_VERSION}}"
APP_BUILD="${APP_BUILD:-5}"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:--}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
NOTARY_KEYCHAIN="${NOTARY_KEYCHAIN:-}"

SCRATCH_PATH="${SCRATCH_PATH:-/tmp/clearspace-release-build}"
BUILD_DIR="${PROJECT_DIR}/build"
FINAL_APP_DIR="${BUILD_DIR}/ClearSpace.app"
FINAL_MCP_BIN="${BUILD_DIR}/ClearSpaceMCP"
PREVIEW_PNG="${PROJECT_DIR}/docs/assets/app-icon.png"

mkdir -p /tmp/clang-mc /tmp/swift-mc /tmp/swift-home "${SCRATCH_PATH}" "${BUILD_DIR}"

# Stage & sign in /tmp first so iCloud FileProvider (when project lives under ~/Documents)
# cannot attach com.apple.FinderInfo mid-codesign.
STAGE_DIR="$(mktemp -d "${SCRATCH_PATH}/stage.XXXXXX")"
APP_DIR="${STAGE_DIR}/ClearSpace.app"
STAGE_MCP_BIN="${STAGE_DIR}/ClearSpaceMCP"
CONTENTS_DIR="${APP_DIR}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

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

cp -f "${MCP_BINARY}" "${STAGE_MCP_BIN}"
chmod +x "${STAGE_MCP_BIN}"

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

# Strip any Finder metadata xattrs prior to signing.
xattr -dr com.apple.FinderInfo "${APP_DIR}" 2>/dev/null || true
xattr -d com.apple.FinderInfo "${STAGE_MCP_BIN}" 2>/dev/null || true

submit_and_verify_notary() {
  local archive_path="$1"
  local submit_args=(submit "${archive_path}" --keychain-profile "${NOTARY_PROFILE}" --wait --output-format json)
  if [[ -n "${NOTARY_KEYCHAIN}" ]]; then
    submit_args+=(--keychain "${NOTARY_KEYCHAIN}")
  fi
  local json_out
  json_out="$(xcrun notarytool "${submit_args[@]}")"
  echo "${json_out}"
  local status submission_id
  status="$(printf '%s' "${json_out}" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("status",""))')"
  submission_id="$(printf '%s' "${json_out}" | python3 -c 'import json,sys; print(json.load(sys.stdin).get("id",""))')"
  if [[ "${status}" != "Accepted" ]]; then
    echo "ERROR: Notarization failed for ${archive_path} (status='${status}', id='${submission_id}')" >&2
    if [[ -n "${submission_id}" ]]; then
      local log_args=(log "${submission_id}" --keychain-profile "${NOTARY_PROFILE}")
      if [[ -n "${NOTARY_KEYCHAIN}" ]]; then
        log_args+=(--keychain "${NOTARY_KEYCHAIN}")
      fi
      xcrun notarytool "${log_args[@]}" >&2 || true
    fi
    exit 1
  fi
}

# Sign both ClearSpace.app and ClearSpaceMCP so Info.plist and binary integrity are bound.
# Defaults to ad-hoc signing (`-`); set CODESIGN_IDENTITY to a Developer ID Application cert for distribution.
if [[ "${CODESIGN_IDENTITY}" == "-" ]]; then
  codesign --force --deep --sign - "${APP_DIR}"
  codesign --force --sign - "${STAGE_MCP_BIN}"
else
  codesign --force --deep --options runtime --timestamp --sign "${CODESIGN_IDENTITY}" "${APP_DIR}"
  codesign --force --options runtime --timestamp --sign "${CODESIGN_IDENTITY}" "${STAGE_MCP_BIN}"
  if [[ -n "${NOTARY_PROFILE}" ]]; then
    NOTARY_APP_ZIP="/tmp/clearspace-app-notarize-${APP_VERSION}.zip"
    NOTARY_MCP_ZIP="/tmp/clearspace-mcp-notarize-${APP_VERSION}.zip"
    ditto -c -k --keepParent "${APP_DIR}" "${NOTARY_APP_ZIP}"
    ditto -c -k --keepParent "${STAGE_MCP_BIN}" "${NOTARY_MCP_ZIP}"
    submit_and_verify_notary "${NOTARY_APP_ZIP}"
    submit_and_verify_notary "${NOTARY_MCP_ZIP}"
    xcrun stapler staple "${APP_DIR}"
  fi
fi

# Install signed artifacts into build/ using /usr/bin/install so Apple Silicon always gets fresh
# Mach-O inodes (overwriting an existing signed binary in-place triggers kernel CS vnode SIGKILL),
# then clear any FinderInfo added by FileProvider.
mkdir -p "${FINAL_APP_DIR}/Contents/MacOS" "${FINAL_APP_DIR}/Contents/Resources" "${FINAL_APP_DIR}/Contents/_CodeSignature"
/usr/bin/install -m 755 "${APP_DIR}/Contents/MacOS/ClearSpaceApp" "${FINAL_APP_DIR}/Contents/MacOS/ClearSpaceApp"
/usr/bin/install -m 644 "${APP_DIR}/Contents/Resources/AppIcon.icns" "${FINAL_APP_DIR}/Contents/Resources/AppIcon.icns"
/usr/bin/install -m 644 "${APP_DIR}/Contents/Info.plist" "${FINAL_APP_DIR}/Contents/Info.plist"
/usr/bin/install -m 644 "${APP_DIR}/Contents/_CodeSignature/CodeResources" "${FINAL_APP_DIR}/Contents/_CodeSignature/CodeResources"
if [[ -f "${APP_DIR}/Contents/CodeResources" ]]; then
  /usr/bin/install -m 644 "${APP_DIR}/Contents/CodeResources" "${FINAL_APP_DIR}/Contents/CodeResources"
fi
/usr/bin/install -m 755 "${STAGE_MCP_BIN}" "${FINAL_MCP_BIN}"
xattr -dr com.apple.FinderInfo "${FINAL_APP_DIR}" 2>/dev/null || true
xattr -d com.apple.FinderInfo "${FINAL_MCP_BIN}" 2>/dev/null || true

echo "Packaged ${FINAL_APP_DIR} v${APP_VERSION} (with AppIcon.icns)"
echo "Packaged ${FINAL_MCP_BIN}"
