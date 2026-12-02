#!/bin/bash
# Local build script — requires Xcode + iPhoneOS SDK installed on this Mac.
# The GitHub Actions workflow (build-ipa.yml) does the same thing in the cloud.
set -euo pipefail
cd "$(dirname "$0")"

if ! xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1; then
  echo "ERROR: iPhoneOS SDK not found. Install Xcode first, then: sudo xcode-select -s /Applications/Xcode.app"
  exit 1
fi

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "ERROR: xcodegen not found. Install with: brew install xcodegen"
  exit 1
fi

xcodegen generate

xcodebuild \
  -project CraftShell.xcodeproj \
  -scheme CraftShell \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -derivedDataPath build/DerivedData \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
  IPHONEOS_DEPLOYMENT_TARGET=15.1 ONLY_ACTIVE_ARCH=NO \
  clean build

APP="$(find build/DerivedData/Build/Products/Release-iphoneos -maxdepth 1 -name '*.app' -type d | head -1)"
[ -z "$APP" ] && { echo "No .app produced"; exit 1; }

codesign --force --deep --sign - --identifier com.artcraft.wordcraft.ios15 "$APP"

rm -rf build/Payload && mkdir -p build/Payload
cp -R "$APP" build/Payload/
cd build && zip -qry WordCraft-iPadOS15.ipa Payload
shasum -a 256 WordCraft-iPadOS15.ipa
echo "Done: $(pwd)/WordCraft-iPadOS15.ipa"
