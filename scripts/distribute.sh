#!/bin/zsh
# Build a team-testable Mac DLNA Server bundle and copy it to ~/Downloads
# as both a .app and a .zip (plus tester instructions).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/AppBundle/Info.plist" 2>/dev/null || echo "1.0.0")"
APP_NAME="Mac DLNA Server"
DOWNLOADS="${HOME}/Downloads"
STAGE_DIR="$(mktemp -d "${TMPDIR:-/tmp}/macdlna-dist.XXXXXX")"
trap 'rm -rf "$STAGE_DIR"' EXIT

if [[ -d /Applications/Xcode-beta.app ]]; then
  export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode-beta.app/Contents/Developer}"
elif [[ -d /Applications/Xcode.app ]]; then
  export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
fi

if [[ ! -x "${DEVELOPER_DIR:-}/usr/bin/xcodebuild" ]]; then
  echo "error: Xcode not found. Install Xcode or set DEVELOPER_DIR." >&2
  exit 1
fi

echo "==> Building Release with Xcode"
xcodebuild -project MacDLNAServer.xcodeproj -scheme MacDLNAServer \
  -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$ROOT/build/DerivedData" \
  CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO \
  build

BUILT="$ROOT/build/DerivedData/Build/Products/Release/MacDLNAServer.app"
if [[ ! -d "$BUILT" ]]; then
  echo "error: expected app not found at $BUILT" >&2
  exit 1
fi

DIST_APP="$STAGE_DIR/${APP_NAME}.app"
rm -rf "$DIST_APP"
ditto "$BUILT" "$DIST_APP"

echo "==> Signing"
codesign --force --deep --sign - \
  --entitlements "$ROOT/AppBundle/MacDLNAServer.entitlements" \
  --identifier "com.macdlnaserver.app" \
  "$DIST_APP"
codesign --verify --deep --strict "$DIST_APP"

# Friendly folder for the zip (app + how-to).
BUNDLE_DIR="$STAGE_DIR/${APP_NAME}"
mkdir -p "$BUNDLE_DIR"
ditto "$DIST_APP" "$BUNDLE_DIR/${APP_NAME}.app"
cp "$ROOT/AppBundle/TEST-INSTRUCTIONS.txt" "$BUNDLE_DIR/How to Test.txt"

# Don’t clobber a running copy in Downloads.
killall MacDLNAServer 2>/dev/null || true
sleep 0.3

echo "==> Copying to $DOWNLOADS"
mkdir -p "$DOWNLOADS"
rm -rf "$DOWNLOADS/${APP_NAME}.app"
ditto "$DIST_APP" "$DOWNLOADS/${APP_NAME}.app"

ZIP_NAME="Mac-DLNA-Server-${VERSION}.zip"
ZIP_PATH="$DOWNLOADS/${ZIP_NAME}"
rm -f "$ZIP_PATH"
# ditto preserves the code signature; `zip -r` often breaks it.
ditto -c -k --keepParent "$BUNDLE_DIR" "$ZIP_PATH"

# Also keep a copy under the repo dist/ folder (gitignored) and release/ (tracked).
for DEST in "$ROOT/dist" "$ROOT/release"; do
  rm -rf "$DEST"
  mkdir -p "$DEST"
  ditto "$DIST_APP" "$DEST/${APP_NAME}.app"
  ditto "$ZIP_PATH" "$DEST/${ZIP_NAME}"
  cp "$ROOT/AppBundle/TEST-INSTRUCTIONS.txt" "$DEST/How to Test.txt"
done

echo
echo "Ready for testers:"
echo "  App : $DOWNLOADS/${APP_NAME}.app"
echo "  Zip : $ZIP_PATH"
echo
ls -lh "$DOWNLOADS/${APP_NAME}.app" "$ZIP_PATH"
echo
echo "Send teammates the zip. They should unzip, then right-click the app → Open."
