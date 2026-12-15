#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="Tailbar"
BUILD_DIR="$APP_NAME.app"
# Ad-hoc signing is enough for local development and the embedded root helper
# LaunchDaemon (installed by install.sh/install-release.sh). Pass
# CODESIGN_IDENTITY="Developer ID Application: ..." to sign with a real
# identity for distribution.
SIGN_IDENTITY="${CODESIGN_IDENTITY:--}"

rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR/Contents/MacOS" \
  "$BUILD_DIR/Contents/Resources/Helper" \
  "$BUILD_DIR/Contents/Library/HelperTools"

echo "Compiling..."
# Keep the target below the host's newly-installed SDK/driver variant. The
# CommandLineTools image currently has a mismatched SwiftShims module cache;
# an explicit target plus a writable module cache makes rebuilds repeatable.
SWIFT_MODULE_CACHE="/private/tmp/tailbar-swift-cache"
mkdir -p "$SWIFT_MODULE_CACHE"
swiftc -O -target arm64-apple-macosx15.0 \
  -Xcc "-fmodules-cache-path=$SWIFT_MODULE_CACHE" \
  -framework AppKit -o "$BUILD_DIR/Contents/MacOS/$APP_NAME" Sources/*.swift
swiftc -O -target arm64-apple-macosx15.0 \
  -Xcc "-fmodules-cache-path=$SWIFT_MODULE_CACHE" \
  -framework Foundation -o "$BUILD_DIR/Contents/Library/HelperTools/TailbarHelper" Sources/Helper/main.swift

cp Resources/Info.plist "$BUILD_DIR/Contents/Info.plist"
cp Resources/AppIcon.icns "$BUILD_DIR/Contents/Resources/AppIcon.icns"
cp LICENSE THIRD_PARTY_NOTICES.md "$BUILD_DIR/Contents/Resources/"
install -m 755 tailscaled-wrapper.sh "$BUILD_DIR/Contents/Resources/Helper/tailscaled-wrapper.sh"
install -m 755 tailscale-watchdog.sh "$BUILD_DIR/Contents/Resources/Helper/tailscale-watchdog.sh"
# The install scripts copy this single LaunchDaemon plist to
# /Library/LaunchDaemons/app.tailbar.helperd.plist.
install -m 644 launchd/app.tailbar.helperd.plist "$BUILD_DIR/Contents/Resources/Helper/app.tailbar.helperd.plist"

echo "Signing with identity: $SIGN_IDENTITY"
if [ "$SIGN_IDENTITY" = "-" ]; then
  codesign --force --sign - --identifier app.tailbar.helper "$BUILD_DIR/Contents/Library/HelperTools/TailbarHelper"
  codesign --force --sign - "$BUILD_DIR"
else
  codesign --force --options runtime --timestamp --identifier app.tailbar.helper --sign "$SIGN_IDENTITY" "$BUILD_DIR/Contents/Library/HelperTools/TailbarHelper"
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$BUILD_DIR"
fi

echo "Built $BUILD_DIR"
