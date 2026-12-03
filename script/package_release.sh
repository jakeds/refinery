#!/usr/bin/env bash
set -euo pipefail
MODE="${1:-release}"
[[ "$MODE" == release || "$MODE" == --prepare-only || "$MODE" == --xcode-account ]] || {
  echo "usage: $0 [--prepare-only|--xcode-account]" >&2
  exit 2
}

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export CLANG_MODULE_CACHE_PATH="$ROOT_DIR/.build/ModuleCache"
export SWIFT_MODULECACHE_PATH="$ROOT_DIR/.build/ModuleCache"
export XDG_CACHE_HOME="$ROOT_DIR/.build/Cache"

: "${REFINERY_DEVELOPER_ID:?Set the Developer ID Application certificate name first}"
: "${REFINERY_PROVISIONING_PROFILE:?Set the production CloudKit provisioning profile path first}"
if [[ "$MODE" == release ]]; then
  : "${REFINERY_NOTARY_PROFILE:?Set the notarytool Keychain profile name first}"
fi
[[ "$REFINERY_DEVELOPER_ID" == "Developer ID Application:"* ]] || {
  echo "A Developer ID Application certificate is required for a shareable release." >&2
  exit 1
}
[[ -f "$REFINERY_PROVISIONING_PROFILE" ]] || {
  echo "Provisioning profile not found: $REFINERY_PROVISIONING_PROFILE" >&2
  exit 1
}

cd "$ROOT_DIR"
mkdir -p "$CLANG_MODULE_CACHE_PATH" "$XDG_CACHE_HOME"
swift build -c release --disable-sandbox
BUILD_BINARY="$(swift build -c release --disable-sandbox --show-bin-path)/Refinery"

RELEASE_DIR="$ROOT_DIR/dist/release"
APP_BUNDLE="$RELEASE_DIR/Refinery.app"
APP_CONTENTS="$APP_BUNDLE/Contents"
RELEASE_VERSION="${REFINERY_RELEASE_VERSION:-0.3.55}"
RELEASE_BUILD="${REFINERY_RELEASE_BUILD:-65}"
ZIP_PATH="$RELEASE_DIR/Refinery-$RELEASE_VERSION-macOS.zip"
mkdir -p "$RELEASE_DIR"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_CONTENTS/MacOS" "$APP_CONTENTS/Resources" "$APP_CONTENTS/Frameworks"
cp "$BUILD_BINARY" "$APP_CONTENTS/MacOS/Refinery"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP_CONTENTS/MacOS/Refinery"
ditto "$(dirname "$BUILD_BINARY")/Sparkle.framework" "$APP_CONTENTS/Frameworks/Sparkle.framework"
cp "$ROOT_DIR/Assets/Refinery.icns" "$APP_CONTENTS/Resources/Refinery.icns"
if [[ -d "$(dirname "$BUILD_BINARY")/FluidAudio_FluidAudio.bundle" ]]; then
  cp -R "$(dirname "$BUILD_BINARY")/FluidAudio_FluidAudio.bundle" "$APP_CONTENTS/Resources/"
fi
cp "$REFINERY_PROVISIONING_PROFILE" "$APP_CONTENTS/embedded.provisionprofile"
chmod +x "$APP_CONTENTS/MacOS/Refinery"
cat > "$APP_CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>Refinery</string>
  <key>CFBundleIdentifier</key><string>app.refinery.macos</string>
  <key>CFBundleName</key><string>Refinery</string>
  <key>CFBundleDisplayName</key><string>Refinery</string>
  <key>CFBundleShortVersionString</key><string>$RELEASE_VERSION</string>
  <key>CFBundleVersion</key><string>$RELEASE_BUILD</string>
  <key>CFBundleIconFile</key><string>Refinery</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>LSUIElement</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Refinery records your voice while a recording is active, then transcribes it on this Mac.</string>
  <key>SUFeedURL</key><string>https://raw.githubusercontent.com/jakeds/refinery-updates/main/appcast.xml</string>
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUPublicEDKey</key><string>yBflPa/QbMmbskLVEDLb+QNAfd+1XWopQwp5ZLVeqbg=</string>
</dict></plist>
PLIST

codesign --force --deep --options runtime --timestamp \
  --sign "$REFINERY_DEVELOPER_ID" "$APP_CONTENTS/Frameworks/Sparkle.framework"
codesign --force --options runtime --timestamp \
  --entitlements "$ROOT_DIR/Refinery.iCloud.production.entitlements" \
  --sign "$REFINERY_DEVELOPER_ID" "$APP_BUNDLE"
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"
if [[ "$MODE" == --prepare-only ]]; then
  ditto -c -k --keepParent "$APP_BUNDLE" "$ZIP_PATH"
  echo "Signed build prepared for notarization: $ZIP_PATH"
  exit 0
fi
if [[ "$MODE" == --xcode-account ]]; then
  PROFILE_PLIST="$RELEASE_DIR/RefineryProfile.plist"
  openssl cms -verify -noverify -inform DER \
    -in "$REFINERY_PROVISIONING_PROFILE" -out "$PROFILE_PLIST" 2>/dev/null
  PROFILE_UUID="$(/usr/libexec/PlistBuddy -c 'Print UUID' "$PROFILE_PLIST")"
  PROFILE_NAME="$(/usr/libexec/PlistBuddy -c 'Print Name' "$PROFILE_PLIST")"
  TEAM_ID="$(/usr/libexec/PlistBuddy -c 'Print :TeamIdentifier:0' "$PROFILE_PLIST")"
  PROFILE_LIBRARY="$HOME/Library/MobileDevice/Provisioning Profiles"
  mkdir -p "$PROFILE_LIBRARY"
  if [[ "$REFINERY_PROVISIONING_PROFILE" != "$PROFILE_LIBRARY/$PROFILE_UUID.provisionprofile" ]]; then
    cp "$REFINERY_PROVISIONING_PROFILE" "$PROFILE_LIBRARY/$PROFILE_UUID.provisionprofile"
  fi

  ARCHIVE_PATH="$RELEASE_DIR/Refinery.xcarchive"
  EXPORT_OPTIONS="$RELEASE_DIR/XcodeUploadOptions.plist"
  NOTARIZED_PATH="$RELEASE_DIR/notarized"
  rm -rf "$ARCHIVE_PATH" "$NOTARIZED_PATH"
  mkdir -p "$ARCHIVE_PATH/Products/Applications"
  ditto "$APP_BUNDLE" "$ARCHIVE_PATH/Products/Applications/Refinery.app"
  python3 - "$ARCHIVE_PATH" "$EXPORT_OPTIONS" "$PROFILE_NAME" "$TEAM_ID" "$REFINERY_DEVELOPER_ID" <<'PY'
import datetime
import plistlib
import subprocess
import sys
from pathlib import Path

archive, export_options = map(Path, sys.argv[1:3])
profile_name, team_id, certificate = sys.argv[3:6]
app = archive / 'Products/Applications/Refinery.app'
with (app / 'Contents/Info.plist').open('rb') as file:
    app_info = plistlib.load(file)
architectures = subprocess.check_output(
    ['/usr/bin/lipo', '-archs', str(app / 'Contents/MacOS/Refinery')], text=True
).split()
archive_info = {
    'ApplicationProperties': {
        'ApplicationPath': 'Applications/Refinery.app',
        'Architectures': architectures,
        'CFBundleIdentifier': app_info['CFBundleIdentifier'],
        'CFBundleShortVersionString': app_info['CFBundleShortVersionString'],
        'CFBundleVersion': app_info['CFBundleVersion'],
        'SigningIdentity': certificate,
        'Team': team_id,
    },
    'ArchiveVersion': 2,
    'CreationDate': datetime.datetime.now(datetime.timezone.utc),
    'Name': 'Refinery',
    'SchemeName': 'Refinery',
}
with (archive / 'Info.plist').open('wb') as file:
    plistlib.dump(archive_info, file)
options = {
    'destination': 'upload',
    'method': 'developer-id',
    'signingStyle': 'manual',
    'signingCertificate': certificate,
    'teamID': team_id,
    'iCloudContainerEnvironment': 'Production',
    'provisioningProfiles': {app_info['CFBundleIdentifier']: profile_name},
}
with export_options.open('wb') as file:
    plistlib.dump(options, file)
PY
  xcodebuild -exportArchive -archivePath "$ARCHIVE_PATH" \
    -exportPath "$RELEASE_DIR/xcode-upload" -exportOptionsPlist "$EXPORT_OPTIONS" \
    -allowProvisioningUpdates
  echo "Waiting for Apple's notarization result…"
  for attempt in {1..90}; do
    if xcodebuild -exportNotarizedApp -archivePath "$ARCHIVE_PATH" \
      -exportPath "$NOTARIZED_PATH" >"$RELEASE_DIR/xcode-notarization.log" 2>&1; then
      break
    fi
    if (( attempt == 90 )); then
      cat "$RELEASE_DIR/xcode-notarization.log" >&2
      exit 1
    fi
    sleep 30
  done
  rm -rf "$APP_BUNDLE"
  ditto "$NOTARIZED_PATH/Refinery.app" "$APP_BUNDLE"
  xcrun stapler validate "$APP_BUNDLE"
  rm -f "$ZIP_PATH"
  ditto -c -k --keepParent "$APP_BUNDLE" "$ZIP_PATH"
  spctl -a -t execute -vv "$APP_BUNDLE"
  echo "Ready to share: $ZIP_PATH"
  exit 0
fi
ditto -c -k --keepParent "$APP_BUNDLE" "$ZIP_PATH"
xcrun notarytool submit "$ZIP_PATH" --keychain-profile "$REFINERY_NOTARY_PROFILE" --wait
xcrun stapler staple "$APP_BUNDLE"
xcrun stapler validate "$APP_BUNDLE"
rm -f "$ZIP_PATH"
ditto -c -k --keepParent "$APP_BUNDLE" "$ZIP_PATH"
spctl -a -t execute -vv "$APP_BUNDLE"
echo "Ready to share: $ZIP_PATH"
