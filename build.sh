#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
SWIFT_OPTIMIZATION="${SWIFT_OPTIMIZATION:--O}"
SWIFT_COMPILE_THREADS="${SWIFT_COMPILE_THREADS:-4}"
MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.0}"
BUILD_ARCHITECTURES="${BUILD_ARCHITECTURES:-$(uname -m)}"

mkdir -p .build
architecture_outputs=()
for architecture in $BUILD_ARCHITECTURES; do
  case "$architecture" in
    arm64|x86_64) ;;
    *)
      echo "unsupported build architecture: $architecture" >&2
      exit 1
      ;;
  esac
  output=".build/OpenStudioNative-$architecture"
  swiftc "$SWIFT_OPTIMIZATION" -num-threads "$SWIFT_COMPILE_THREADS" \
    -target "$architecture-apple-macosx$MACOSX_DEPLOYMENT_TARGET" \
    -o "$output" Sources/*.swift \
    -framework SwiftUI \
    -framework AppKit \
    -framework AVFoundation \
    -framework AVKit \
    -framework ScreenCaptureKit \
    -framework QuartzCore \
    -framework UniformTypeIdentifiers \
    -framework ApplicationServices
  architecture_outputs+=("$output")
done

if [ "${#architecture_outputs[@]}" -eq 0 ]; then
  echo "BUILD_ARCHITECTURES is empty" >&2
  exit 1
elif [ "${#architecture_outputs[@]}" -eq 1 ]; then
  cp "${architecture_outputs[0]}" OpenStudioNative
else
  lipo -create -output OpenStudioNative "${architecture_outputs[@]}"
fi

mkdir -p OpenStudioNative.app/Contents/MacOS OpenStudioNative.app/Contents/Resources
cp OpenStudioNative OpenStudioNative.app/Contents/MacOS/
cp Resources/Info.plist OpenStudioNative.app/Contents/Info.plist
cp Resources/AppIcon.icns OpenStudioNative.app/Contents/Resources/AppIcon.icns
SIGN_IDENTITY="-"
if security find-identity 2>/dev/null | grep -q "OpenStudio Native Code Signing"; then
  SIGN_IDENTITY="OpenStudio Native Code Signing"
fi
codesign --force --deep --sign "$SIGN_IDENTITY" --identifier io.github.yakushevhk.openstudionative OpenStudioNative.app >/dev/null 2>&1 || true
echo "Built OpenStudioNative.app ($BUILD_ARCHITECTURES, macOS $MACOSX_DEPLOYMENT_TARGET+)"
