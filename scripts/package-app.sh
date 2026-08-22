#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

if [[ -d /Applications/Xcode-beta.app ]]; then
  export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode-beta.app/Contents/Developer}"
elif [[ -d /Applications/Xcode.app ]]; then
  export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
fi

DIST="$ROOT/dist"
APP="$DIST/Mac DLNA Server.app"
mkdir -p "$DIST"
rm -rf "$APP"

if [[ -x "${DEVELOPER_DIR:-}/usr/bin/xcodebuild" ]]; then
  echo "Building with Xcode ($DEVELOPER_DIR)…"
  xcodebuild -project MacDLNAServer.xcodeproj -scheme MacDLNAServer \
    -configuration Release -destination 'platform=macOS,arch=arm64' \
    -derivedDataPath "$ROOT/build/DerivedData" \
    CODE_SIGN_IDENTITY="-" CODE_SIGNING_REQUIRED=NO build
  BUILT="$ROOT/build/DerivedData/Build/Products/Release/MacDLNAServer.app"
  cp -R "$BUILT" "$APP"
else
  echo "Building with SwiftPM…"
  swift build -c release --arch arm64
  BIN_DIR="$(swift build -c release --arch arm64 --show-bin-path)"
  BIN="$BIN_DIR/MacDLNAServer"
  mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
  cp "$BIN" "$APP/Contents/MacOS/MacDLNAServer"
  cp "$ROOT/AppBundle/Info.plist" "$APP/Contents/Info.plist"
  printf 'APPL????' > "$APP/Contents/PkgInfo"
  chmod +x "$APP/Contents/MacOS/MacDLNAServer"
  if command -v codesign >/dev/null 2>&1; then
    codesign --force --sign - \
      --entitlements "$ROOT/AppBundle/MacDLNAServer.entitlements" \
      --identifier "com.macdlnaserver.app" \
      "$APP"
  fi
fi

echo "Built: $APP"
echo "Open with:  open \"$APP\""
