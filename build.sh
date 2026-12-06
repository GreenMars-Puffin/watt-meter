#!/usr/bin/env bash
# Builds WattMeter.app. With no options it installs to ~/Applications with an
# ad-hoc signature, which is all a locally built copy needs.
#
#   INSTALL_DIR=/path   where to put WattMeter.app (default ~/Applications)
#   SIGN_IDENTITY=...   sign with this identity and the hardened runtime
#                       (used by release.sh; default is ad-hoc)
#   VERSION_OVERRIDE=x  build with this version instead of the VERSION file
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="WattMeter"
VERSION="${VERSION_OVERRIDE:-$(tr -d '[:space:]' < "${ROOT_DIR}/VERSION")}"
BUILD_NUMBER="$(git -C "${ROOT_DIR}" rev-list --count HEAD 2>/dev/null || echo 1)"
INSTALL_DIR="${INSTALL_DIR:-${HOME}/Applications}"
SIGN_IDENTITY="${SIGN_IDENTITY:-}"
APP_BUNDLE="${INSTALL_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

echo "Compiling ${APP_NAME} ${VERSION} (${BUILD_NUMBER})..."
swiftc -O \
    -target arm64-apple-macosx14.0 \
    -framework AppKit \
    -framework SwiftUI \
    -framework IOKit \
    -framework Combine \
    -framework UserNotifications \
    -lIOReport \
    "${ROOT_DIR}"/Sources/*.swift \
    -o "${MACOS_DIR}/${APP_NAME}"

cp "${ROOT_DIR}/Resources/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"

cat > "${CONTENTS_DIR}/Info.plist" << EOF_PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>WattMeter</string>
    <key>CFBundleIdentifier</key>
    <string>com.greenmars.wattmeter</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>WattMeter</string>
    <key>CFBundleDisplayName</key>
    <string>WattMeter</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSHumanReadableCopyright</key>
    <string>Copyright © 2026 GreenMars. MIT licence.</string>
</dict>
</plist>
EOF_PLIST

if [[ -n "${SIGN_IDENTITY}" ]]; then
    codesign --force --options runtime --timestamp --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}"
else
    codesign --force --deep --sign - "${APP_BUNDLE}" >/dev/null 2>&1 || true
fi

echo "Installed: ${APP_BUNDLE}"
