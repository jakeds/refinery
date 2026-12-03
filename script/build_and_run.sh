#!/usr/bin/env bash
set -euo pipefail

MODE="${1:-run}"
APP_NAME="Refinery"
DISPLAY_NAME="$APP_NAME"
BUNDLE_ID="app.refinery.macos"
LS_UI_ELEMENT="true"
if [[ "$MODE" == --preview-* ]]; then
  DISPLAY_NAME="Refinery Preview"
  BUNDLE_ID="app.refinery.macos.preview"
  LS_UI_ELEMENT="false"
fi
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_BUNDLE="$ROOT_DIR/dist/$APP_NAME.app"
APP_CONTENTS="$APP_BUNDLE/Contents"
APP_BINARY="$APP_CONTENTS/MacOS/$APP_NAME"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
export CLANG_MODULE_CACHE_PATH="$ROOT_DIR/.build/ModuleCache"
export SWIFT_MODULECACHE_PATH="$ROOT_DIR/.build/ModuleCache"
export XDG_CACHE_HOME="$ROOT_DIR/.build/Cache"

cd "$ROOT_DIR"
mkdir -p "$CLANG_MODULE_CACHE_PATH" "$XDG_CACHE_HOME"
swift build -c debug --disable-sandbox
BUILD_BINARY="$(swift build -c debug --disable-sandbox --show-bin-path)/$APP_NAME"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_CONTENTS/MacOS"
mkdir -p "$APP_CONTENTS/Resources"
mkdir -p "$APP_CONTENTS/Frameworks"
cp "$BUILD_BINARY" "$APP_BINARY"
install_name_tool -add_rpath "@executable_path/../Frameworks" "$APP_BINARY"
ditto "$(dirname "$BUILD_BINARY")/Sparkle.framework" "$APP_CONTENTS/Frameworks/Sparkle.framework"
cp "$ROOT_DIR/Assets/Refinery.icns" "$APP_CONTENTS/Resources/Refinery.icns"
if [[ -d "$(dirname "$BUILD_BINARY")/FluidAudio_FluidAudio.bundle" ]]; then
  cp -R "$(dirname "$BUILD_BINARY")/FluidAudio_FluidAudio.bundle" "$APP_CONTENTS/Resources/"
fi
chmod +x "$APP_BINARY"
cat > "$APP_CONTENTS/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>$DISPLAY_NAME</string>
  <key>CFBundleDisplayName</key><string>$DISPLAY_NAME</string>
  <key>CFBundleShortVersionString</key><string>0.3.55</string>
  <key>CFBundleVersion</key><string>65</string>
  <key>CFBundleIconFile</key><string>Refinery</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>LSUIElement</key><$LS_UI_ELEMENT/>
  <key>NSMicrophoneUsageDescription</key><string>Refinery records your voice while a recording is active, then transcribes it on this Mac.</string>
  <key>SUFeedURL</key><string>https://raw.githubusercontent.com/jakeds/refinery-updates/main/appcast.xml</string>
  <key>SUEnableAutomaticChecks</key><true/>
  <key>SUPublicEDKey</key><string>yBflPa/QbMmbskLVEDLb+QNAfd+1XWopQwp5ZLVeqbg=</string>
</dict></plist>
PLIST
SIGN_ENTITLEMENTS="$ROOT_DIR/Refinery.entitlements"
if [[ -n "${REFINERY_PROVISIONING_PROFILE:-}" ]]; then
  [[ -f "$REFINERY_PROVISIONING_PROFILE" ]] || { echo "Provisioning profile not found: $REFINERY_PROVISIONING_PROFILE" >&2; exit 1; }
  cp "$REFINERY_PROVISIONING_PROFILE" "$APP_CONTENTS/embedded.provisionprofile"
  SIGN_ENTITLEMENTS="$ROOT_DIR/Refinery.iCloud.entitlements"
fi
SIGN_IDENTITY="${REFINERY_SIGN_IDENTITY:-}"
if [[ -z "$SIGN_IDENTITY" ]]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*) \([A-F0-9]\{40\}\) "Apple Development:.*/\1/p' | head -1)"
fi
if [[ -n "$SIGN_IDENTITY" ]]; then
  codesign --force --deep --options runtime --timestamp=none --sign "$SIGN_IDENTITY" "$APP_CONTENTS/Frameworks/Sparkle.framework" >/dev/null
  codesign --force --options runtime --timestamp=none --entitlements "$SIGN_ENTITLEMENTS" --sign "$SIGN_IDENTITY" "$APP_BUNDLE" >/dev/null
else
  codesign --force --deep --sign - "$APP_CONTENTS/Frameworks/Sparkle.framework" >/dev/null
  codesign --force --entitlements "$SIGN_ENTITLEMENTS" --sign - "$APP_BUNDLE" >/dev/null
fi

open_app() { /usr/bin/open -n "$APP_BUNDLE" --args "$@"; }
case "$MODE" in
  --build-only) ;;
  run) open_app ;;
  --debug|debug) lldb -- "$APP_BINARY" ;;
  --logs|logs) open_app; /usr/bin/log stream --info --style compact --predicate "process == \"$APP_NAME\"" ;;
  --telemetry|telemetry) open_app; /usr/bin/log stream --info --style compact --predicate "subsystem == \"$BUNDLE_ID\"" ;;
  --verify|verify) open_app; sleep 2; pgrep -x "$APP_NAME" >/dev/null ;;
  --preview-*|--smoke-test-api|--smoke-test-selection|--smoke-test-parakeet|--smoke-test-parakeet-file) open_app "$MODE" ;;
  *) echo "usage: $0 [run|--build-only|--debug|--logs|--telemetry|--verify|--preview-settings|--preview-onboarding|--smoke-test-api|--smoke-test-selection|--smoke-test-parakeet|--smoke-test-parakeet-file]" >&2; exit 2 ;;
esac
