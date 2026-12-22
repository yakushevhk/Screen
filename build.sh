#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
SWIFT_OPTIMIZATION="${SWIFT_OPTIMIZATION:--O}"
SWIFT_COMPILE_THREADS="${SWIFT_COMPILE_THREADS:-4}"
swiftc "$SWIFT_OPTIMIZATION" -num-threads "$SWIFT_COMPILE_THREADS" -o OpenStudioNative Sources/*.swift \
  -framework SwiftUI \
  -framework AppKit \
  -framework AVFoundation \
  -framework AVKit \
  -framework ScreenCaptureKit \
  -framework QuartzCore \
  -framework UniformTypeIdentifiers \
  -framework ApplicationServices
mkdir -p OpenStudioNative.app/Contents/MacOS OpenStudioNative.app/Contents/Resources
cp OpenStudioNative OpenStudioNative.app/Contents/MacOS/
cp Resources/Info.plist OpenStudioNative.app/Contents/Info.plist
cp Resources/AppIcon.icns OpenStudioNative.app/Contents/Resources/AppIcon.icns
SIGN_IDENTITY="-"
if security find-identity 2>/dev/null | grep -q "OpenStudio Native Code Signing"; then
  SIGN_IDENTITY="OpenStudio Native Code Signing"
fi
codesign --force --deep --sign "$SIGN_IDENTITY" --identifier io.github.yakushevhk.openstudionative OpenStudioNative.app >/dev/null 2>&1 || true
echo "Built OpenStudioNative.app"
