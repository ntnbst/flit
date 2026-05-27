#!/usr/bin/env bash
set -euo pipefail

APP="Flit"
BUILD="build"
BUNDLE="$BUILD/$APP.app"

echo "==> Cleaning…"
rm -rf "$BUILD"
mkdir -p "$BUNDLE/Contents/MacOS" "$BUNDLE/Contents/Resources"

echo "==> Compiling…"
swiftc \
    -framework Cocoa \
    -O \
    -o "$BUNDLE/Contents/MacOS/$APP" \
    Sources/main.swift

echo "==> Copying Info.plist…"
cp Info.plist "$BUNDLE/Contents/"

echo ""
echo "✓  Built: $BUNDLE"
echo ""
echo "Next steps:"
echo "  1. cp -r $BUNDLE /Applications/"
echo "  2. open /Applications/$APP.app"
echo "  3. Grant Accessibility in: System Settings → Privacy & Security → Accessibility"
echo ""
echo "To launch at login:"
echo "  System Settings → General → Login Items → add /Applications/$APP.app"
