#!/bin/sh
# Builds and installs the iPhone app on a paired iPhone. Signing comes from Xcode/Local.xcconfig;
# DEVICE (the iPhone's identifier, see `xcrun devicectl list devices`) from the environment or tools/release.env.
# Optimised build: unoptimised Swift makes archive and MP3 work several times slower on the phone.
#   tools/deploy_iphone.sh
set -e
cd "$(dirname "$0")/../Xcode"
[ -f ../tools/release.env ] && . ../tools/release.env
: "${DEVICE:?set DEVICE to the iPhone identifier (xcrun devicectl list devices)}"
if ! xcrun devicectl list devices 2>/dev/null | grep "$DEVICE" | grep -q " available"; then
  echo "iPhone not reachable"; exit 1
fi
xcodegen generate -q
xcodebuild -project Lunii.xcodeproj -scheme LuniiPhone -destination "id=$DEVICE" \
  -derivedDataPath ../build/dd-iphone -allowProvisioningUpdates build -quiet \
  SWIFT_OPTIMIZATION_LEVEL=-O GCC_OPTIMIZATION_LEVEL=s
APP=../build/dd-iphone/Build/Products/Debug-iphoneos/Lunii.app
xcrun devicectl device install app --device "$DEVICE" "$APP" >/dev/null
BUNDLE_ID=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$APP/Info.plist")
xcrun devicectl device process launch --device "$DEVICE" "$BUNDLE_ID" >/dev/null || true
echo "Installed on iPhone"
