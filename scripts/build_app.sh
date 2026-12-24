#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRATCH_PATH="${SCRATCH_PATH:-/tmp/clearspace-release-build}"
APP_DIR="${PROJECT_DIR}/build/ClearSpace.app"
CONTENTS_DIR="${APP_DIR}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

mkdir -p /tmp/clang-mc /tmp/swift-mc /tmp/swift-home "${SCRATCH_PATH}"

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

BINARY_PATH="${SCRATCH_PATH}/release/ClearSpaceApp"
if [[ ! -f "${BINARY_PATH}" ]]; then
  echo "ERROR: Expected built binary at ${BINARY_PATH}" >&2
  exit 1
fi

mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"
cp -f "${BINARY_PATH}" "${MACOS_DIR}/ClearSpaceApp"
chmod +x "${MACOS_DIR}/ClearSpaceApp"

cat > "${CONTENTS_DIR}/Info.plist" << 'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>ClearSpaceApp</string>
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
    <string>0.1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

echo "Packaged ${APP_DIR}"
