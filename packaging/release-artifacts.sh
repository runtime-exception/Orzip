#!/bin/bash
# Build a complete release set. Unlike the local build, a missing DMG is fatal.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${VERSION:?Set VERSION to X.Y.Z}"
[[ "$(uname -m)" == arm64 ]] || { echo "Apple Silicon required" >&2; exit 1; }
export ORZIP_DIST_DIR="$PWD/build/release-bundle"
export ORZIP_PACKAGING_DIR="$PWD/build/release-work"
bash packaging/build-app.sh
APP="$ORZIP_DIST_DIR/Orzip.app"
codesign --verify --deep --strict "$APP"
[[ "$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")" == "$VERSION" ]]
"$APP/Contents/MacOS/Orzip" --self-test
bash packaging/verify-sevenzip.sh "$APP"

DMG="Orzip-$VERSION.dmg"
ZIP="Orzip-$VERSION-mac-arm64.zip"
PKG="OrzipCLI-$VERSION.pkg"
hdiutil verify "$ORZIP_DIST_DIR/$DMG"
pkgutil --payload-files "$ORZIP_DIST_DIR/$PKG" > "$ORZIP_PACKAGING_DIR/payload.txt"
grep -E '(^|/)usr/local/bin/orzip$' "$ORZIP_PACKAGING_DIR/payload.txt"
ditto -c -k --keepParent "$APP" "$ORZIP_DIST_DIR/$ZIP"
unzip -tq "$ORZIP_DIST_DIR/$ZIP"

mkdir -p build/release-work/assets
cd build/release-work/assets
cp "$ORZIP_DIST_DIR/$DMG" "$ORZIP_DIST_DIR/$ZIP" "$ORZIP_DIST_DIR/$PKG" .
shasum -a 256 "$DMG" "$ZIP" "$PKG" > SHA256SUMS
shasum -a 256 -c SHA256SUMS
