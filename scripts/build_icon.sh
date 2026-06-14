#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PNG_1024="$ROOT_DIR/Resources/AppIcon-1024.png"
ICONSET="$ROOT_DIR/Resources/AppIcon.iconset"
ICNS="$ROOT_DIR/Resources/AppIcon.icns"

mkdir -p "$ROOT_DIR/Resources" "$ICONSET"

swift "$ROOT_DIR/scripts/generate_icon.swift" "$PNG_1024"

sips -z 16 16 "$PNG_1024" --out "$ICONSET/icon_16x16.png" >/dev/null
sips -z 32 32 "$PNG_1024" --out "$ICONSET/icon_16x16@2x.png" >/dev/null
sips -z 32 32 "$PNG_1024" --out "$ICONSET/icon_32x32.png" >/dev/null
sips -z 64 64 "$PNG_1024" --out "$ICONSET/icon_32x32@2x.png" >/dev/null
sips -z 128 128 "$PNG_1024" --out "$ICONSET/icon_128x128.png" >/dev/null
sips -z 256 256 "$PNG_1024" --out "$ICONSET/icon_128x128@2x.png" >/dev/null
sips -z 256 256 "$PNG_1024" --out "$ICONSET/icon_256x256.png" >/dev/null
sips -z 512 512 "$PNG_1024" --out "$ICONSET/icon_256x256@2x.png" >/dev/null
sips -z 512 512 "$PNG_1024" --out "$ICONSET/icon_512x512.png" >/dev/null
cp "$PNG_1024" "$ICONSET/icon_512x512@2x.png"

iconutil -c icns "$ICONSET" -o "$ICNS"

echo "Built icon: $ICNS"
