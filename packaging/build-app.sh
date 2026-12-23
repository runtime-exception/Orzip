#!/bin/bash
# Build a double-clickable Orzip.app, a drag-to-Applications DMG, and a CLI installer pkg.
# Local/ad-hoc signed only: on other Macs the first launch needs right-click -> Open
# (or System Settings -> Privacy & Security -> Open Anyway). See docs/packaging.md.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

APP_NAME="Orzip"
VERSION="${VERSION:-0.3.10}"
BUILD_NUMBER="${BUILD_NUMBER:-18}"
if [[ ! "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ || ! "$BUILD_NUMBER" =~ ^[1-9][0-9]*$ ]]; then
    echo "Expected VERSION=X.Y.Z and a positive BUILD_NUMBER" >&2
    exit 1
fi
BUNDLE_ID="com.orzip.app"
DIST="${ORZIP_DIST_DIR:-$ROOT/dist/$VERSION}"
WORK="${ORZIP_PACKAGING_DIR:-$ROOT/build/packaging-$VERSION}"
APP="$DIST/$APP_NAME.app"

echo "==> verify bundled 7-Zip"
(cd "$ROOT/packaging/ThirdParty/7zip" && shasum -a 256 -c SHA256SUMS)

echo "==> clean"
rm -rf "$DIST" "$WORK"
mkdir -p "$DIST" "$WORK" "$APP/Contents/MacOS" "$APP/Contents/Resources"

echo "==> build release binaries"
cd "$ROOT/Orzip"
BUILD_ARGS=(--build-system native --disable-sandbox)
if [[ -n "${ORZIP_BUILD_PATH:-}" ]]; then BUILD_ARGS+=(--scratch-path "$ORZIP_BUILD_PATH"); fi
swift build "${BUILD_ARGS[@]}" -c release --product OrzipGUI
swift build "${BUILD_ARGS[@]}" -c release --product orzip
BIN_DIR="$(swift build "${BUILD_ARGS[@]}" -c release --show-bin-path)"
cd "$ROOT"
GUI_BIN="$BIN_DIR/OrzipGUI"
CLI_BIN="$BIN_DIR/orzip"

echo "==> icon"
swift "$ROOT/packaging/make-icon.swift" "$WORK/AppIcon.iconset"
if ! iconutil -c icns "$WORK/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns" 2>/dev/null; then
    echo "iconutil rejected the generated iconset; using validated AppIcon.icns"
    cp "$ROOT/packaging/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
fi

echo "==> bundle"
cp "$GUI_BIN" "$APP/Contents/MacOS/Orzip"
cp "$CLI_BIN" "$APP/Contents/Resources/orzip"
ditto "$ROOT/packaging/Resources" "$APP/Contents/Resources"
chmod 755 "$APP/Contents/MacOS/Orzip" "$APP/Contents/Resources/orzip"
ditto "$ROOT/packaging/ThirdParty/7zip" "$APP/Contents/Resources/ThirdParty/7zip"
mv "$APP/Contents/Resources/ThirdParty/7zip/7zz" "$APP/Contents/Resources/7zz"
chmod 755 "$APP/Contents/Resources/7zz"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleDisplayName</key><string>Orzip</string>
    <key>CFBundleExecutable</key><string>Orzip</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>Orzip</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
    <key>UTExportedTypeDeclarations</key>
    <array><dict>
        <key>UTTypeIdentifier</key><string>com.orzip.archive-application</string>
        <key>UTTypeDescription</key><string>Orzip archive application</string>
        <key>UTTypeConformsTo</key><array><string>public.data</string></array>
    </dict></array>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSHumanReadableCopyright</key><string>Copyright © 2026 Orzip.</string>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key><string>Archive</string>
            <key>CFBundleTypeRole</key><string>Viewer</string>
            <key>LSHandlerRank</key><string>Alternate</string>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>zip</string><string>zipx</string><string>7z</string><string>rar</string>
                <string>cbr</string><string>tar</string><string>gz</string><string>tgz</string>
                <string>bz2</string><string>tbz2</string><string>xz</string><string>txz</string>
                <string>dmg</string><string>iso</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

plutil -insert NSServices -xml "$(cat "$ROOT/packaging/Services.plist")" "$APP/Contents/Info.plist"

printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> sign (ad-hoc)"
codesign --force --sign - "$APP/Contents/Resources/7zz" >/dev/null
codesign --force --deep --sign - "$APP" >/dev/null
codesign --verify --deep --strict --verbose=2 "$APP" 2>&1 | tail -2

echo "==> DMG"
DMG_ROOT="$(mktemp -d "$WORK/.dmg-root.XXXXXX")"
trap 'rm -rf "$DMG_ROOT"' EXIT
ditto "$APP" "$DMG_ROOT/$APP_NAME.app"
ln -s /Applications "$DMG_ROOT/Applications"
DMG_PATH="$DIST/$APP_NAME-$VERSION.dmg"
if hdiutil create -quiet -volname "$APP_NAME" -srcfolder "$DMG_ROOT" \
    -ov -format UDZO "$DMG_PATH"; then
    ZIP_PATH=""
else
    echo "DMG creation is unavailable; producing an app ZIP instead"
    ZIP_PATH="$DIST/$APP_NAME-$VERSION-mac-arm64.zip"
    ditto -c -k --keepParent "$APP" "$ZIP_PATH"
fi

echo "==> CLI installer pkg"
PKG_ROOT="$WORK/pkg-root"
mkdir -p "$PKG_ROOT/usr/local/bin"
cp "$CLI_BIN" "$PKG_ROOT/usr/local/bin/orzip"
chmod 755 "$PKG_ROOT/usr/local/bin/orzip"
mkdir -p "$PKG_ROOT/usr/local/libexec/orzip" "$PKG_ROOT/usr/local/share/orzip"
cp "$APP/Contents/Resources/7zz" "$PKG_ROOT/usr/local/libexec/orzip/7zz"
ditto "$APP/Contents/Resources/ThirdParty/7zip" "$PKG_ROOT/usr/local/share/orzip/7zip"
pkgbuild --root "$PKG_ROOT" \
    --identifier "com.orzip.cli" \
    --version "$VERSION" \
    --install-location "/" \
    "$DIST/${APP_NAME}CLI-$VERSION.pkg" >/dev/null

echo
echo "==> artifacts"
ls -lh "$DIST"
echo
echo "App:      $APP"
if [[ -n "$ZIP_PATH" ]]; then
    echo "ZIP:      $ZIP_PATH"
else
    echo "DMG:      $DMG_PATH"
fi
echo "CLI pkg:  $DIST/${APP_NAME}CLI-$VERSION.pkg  (installs /usr/local/bin/orzip)"
echo
echo "Note: ad-hoc signed, not notarized. Local double-click works;"
echo "      other Macs need right-click -> Open (see docs/packaging.md)."
