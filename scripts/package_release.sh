#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT_DIR/Resources/Info.plist")"
RELEASE_DIR="$ROOT_DIR/release"
APP_NAME="MacTool-$VERSION-arm64"
STAGING_DIR="$(mktemp -d)"

trap 'rm -rf "$STAGING_DIR"' EXIT
"$ROOT_DIR/scripts/build_app.sh"
rm -rf "$RELEASE_DIR"
mkdir -p "$RELEASE_DIR"

ditto -c -k --sequesterRsrc --keepParent \
  "$ROOT_DIR/dist/MacTool.app" "$RELEASE_DIR/$APP_NAME.zip"

mkdir -p "$STAGING_DIR/dmg"
cp -R "$ROOT_DIR/dist/MacTool.app" "$STAGING_DIR/dmg/"
ln -s /Applications "$STAGING_DIR/dmg/Applications"
hdiutil create -quiet -fs HFS+ -volname "MacTool $VERSION" \
  -srcfolder "$STAGING_DIR/dmg" "$RELEASE_DIR/$APP_NAME.dmg"

(cd "$RELEASE_DIR" && shasum -a 256 ./*.dmg ./*.zip > SHA256SUMS.txt)
echo "Packaged release artifacts in: $RELEASE_DIR"
