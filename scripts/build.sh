#!/bin/bash
set -euo pipefail

# build.sh — Archive, export, notarize, and package Vellum Browser into a DMG.
#
# Usage: ./scripts/build.sh
#
# Reads version from project.yml. Expects .env with:
#   TEAM_ID, SIGNING_IDENTITY, DEVELOPER_ID_PROFILE, APP_SPECIFIC_PASSWORD_KEYCHAIN
#
# Output: build/Vellum-Browser-<version>.dmg (signed, notarized, stapled)

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/_common.sh"

load_env TEAM_ID SIGNING_IDENTITY DEVELOPER_ID_PROFILE APP_SPECIFIC_PASSWORD_KEYCHAIN

VERSION=$(grep "MARKETING_VERSION:" project.yml | sed 's/.*MARKETING_VERSION: //' | tr -d ' ')
DMG_NAME="Vellum-Browser-${VERSION}.dmg"
ARCHIVE_PATH="build/Vellum.xcarchive"
EXPORT_PATH="build/export"
EXPORT_OPTIONS_PLIST="/tmp/vellum-export-options.plist"
NOTARY_RESULT_PLIST="/tmp/vellum-notary-result.plist"
NOTARY_LOG_FILE="build/notary-log.json"
trap 'rm -f "$EXPORT_OPTIONS_PLIST"' EXIT

step "Building Vellum Browser v${VERSION}"

# Clean build dir (preserve root appcast and public key)
[[ -f appcast.xml ]] && cp appcast.xml /tmp/vellum_appcast_backup.xml || true
[[ -f vellum_public_key.pem ]] && cp vellum_public_key.pem /tmp/vellum_public_key_backup.pem || true
rm -rf build/
mkdir -p build
[[ -f /tmp/vellum_appcast_backup.xml ]] && mv /tmp/vellum_appcast_backup.xml appcast.xml || true
[[ -f /tmp/vellum_public_key_backup.pem ]] && mv /tmp/vellum_public_key_backup.pem vellum_public_key.pem || true

echo "Ensuring CEF & bundled extensions are present..."
./scripts/fetch-cef.sh

echo "Generating Xcode project..."
xcodegen

cat > "$EXPORT_OPTIONS_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>method</key>
    <string>developer-id</string>
    <key>signingStyle</key>
    <string>manual</string>
    <key>signingCertificate</key>
    <string>${SIGNING_IDENTITY}</string>
    <key>teamID</key>
    <string>${TEAM_ID}</string>
    <key>provisioningProfiles</key>
    <dict>
        <key>com.vellumbrowser.app</key>
        <string>${DEVELOPER_ID_PROFILE}</string>
    </dict>
</dict>
</plist>
EOF

echo "Archiving (this may take a few minutes)..."
if command -v xcbeautify >/dev/null 2>&1; then
    xcodebuild archive \
        -scheme vellum \
        -configuration Release \
        -destination "platform=macOS,arch=arm64" \
        -archivePath "$ARCHIVE_PATH" \
        2>&1 | xcbeautify
else
    xcodebuild archive \
        -scheme vellum \
        -configuration Release \
        -destination "platform=macOS,arch=arm64" \
        -archivePath "$ARCHIVE_PATH"
fi

[[ -d "$ARCHIVE_PATH" ]] || die "Archive failed — ${ARCHIVE_PATH} not found."

echo "Exporting signed app..."
xcodebuild -exportArchive \
    -archivePath "$ARCHIVE_PATH" \
    -exportPath "$EXPORT_PATH" \
    -exportOptionsPlist "$EXPORT_OPTIONS_PLIST"

APP_PATH="$EXPORT_PATH/Vellum.app"
[[ -d "$APP_PATH" ]] || die "Export failed — ${APP_PATH} not found."

echo "Copying exported app bundle..."
ditto "$APP_PATH" "build/Vellum.app"

echo "Signing embedded CEF framework, Sparkle, & Helper apps (inside-out)..."
SPARKLE_FW="build/Vellum.app/Contents/Frameworks/Sparkle.framework"
if [[ -d "$SPARKLE_FW" ]]; then
    codesign --force --deep --options runtime --timestamp --sign "$SIGNING_IDENTITY" "$SPARKLE_FW"
fi
CEF_FW="build/Vellum.app/Contents/Frameworks/Chromium Embedded Framework.framework"
if [[ -d "$CEF_FW" ]]; then
    find "$CEF_FW/Libraries" -type f -name "*.dylib" -exec \
        codesign --force --options runtime --timestamp --sign "$SIGNING_IDENTITY" {} \;
    codesign --force --options runtime --timestamp --sign "$SIGNING_IDENTITY" "$CEF_FW"
fi
for HELPER_APP in "build/Vellum.app/Contents/Frameworks/Vellum Helper"*.app; do
    [[ -d "$HELPER_APP" ]] || continue
    codesign --force --options runtime --timestamp --entitlements vellum/Info/vellum.entitlements --sign "$SIGNING_IDENTITY" "$HELPER_APP"
done
codesign --force --options runtime --timestamp --entitlements vellum/Info/vellum.entitlements --sign "$SIGNING_IDENTITY" "build/Vellum.app"

echo "Verifying exported app signature..."
codesign --verify --deep --strict --verbose=4 "build/Vellum.app" >/dev/null || die "App signature verification failed after export."

# --- Sign ---

step "Signing & packaging"

echo "Creating DMG (LZMA / ULMO)..."
create-dmg \
    --format ULMO \
    --app-drop-link 600 185 \
    --window-size 800 400 \
    --volname "Vellum Browser" \
    --skip-jenkins \
    "build/${DMG_NAME}" \
    "build/Vellum.app" 2>/dev/null || true

# create-dmg sometimes uses a temp name
TEMP_DMG=$(ls build/rw.*.dmg 2>/dev/null | head -1 || true)
[[ -n "$TEMP_DMG" ]] && mv "$TEMP_DMG" "build/${DMG_NAME}"
[[ -f "build/${DMG_NAME}" ]] || die "DMG creation failed."

echo "Signing DMG..."
codesign -f --timestamp -s "$SIGNING_IDENTITY" "build/${DMG_NAME}"

# --- Notarize ---

step "Notarizing"

xcrun notarytool submit "build/${DMG_NAME}" \
    --keychain-profile "${APP_SPECIFIC_PASSWORD_KEYCHAIN}" \
    --wait \
    --output-format plist > "$NOTARY_RESULT_PLIST"

NOTARY_ID="$(plutil -extract id raw -o - "$NOTARY_RESULT_PLIST")"
NOTARY_STATUS="$(plutil -extract status raw -o - "$NOTARY_RESULT_PLIST")"

if [[ "$NOTARY_STATUS" != "Accepted" ]]; then
    red "Notarization failed with status: ${NOTARY_STATUS}"
    xcrun notarytool log "$NOTARY_ID" \
        --keychain-profile "${APP_SPECIFIC_PASSWORD_KEYCHAIN}" \
        "$NOTARY_LOG_FILE"
    echo ""
    echo "High-signal notarization issues:"
    if command -v rg >/dev/null 2>&1; then
        rg -n "severity|path|message|issue" "$NOTARY_LOG_FILE" || true
    else
        grep -En "severity|path|message|issue" "$NOTARY_LOG_FILE" || true
    fi
    die "See ${NOTARY_LOG_FILE} for full notarization details."
fi

echo "Stapling notarization ticket..."
xcrun stapler staple "build/${DMG_NAME}"
xcrun stapler staple "build/Vellum.app"

green "Build complete: build/${DMG_NAME} ($(du -h "build/${DMG_NAME}" | cut -f1))"
