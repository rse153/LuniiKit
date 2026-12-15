#!/bin/sh
# Builds and installs the iPhone app (Lunii, com.example.lunii.ios, personal team) on the paired iPhone.
# Optimised build: unoptimised Swift makes archive and MP3 work several times slower on the phone.
#   tools/deploy_iphone.sh
set -e
cd "$(dirname "$0")/../Xcode"
DEVICE=${DEVICE:-YOUR_DEVICE_ID}
if ! xcrun devicectl list devices 2>/dev/null | grep "$DEVICE" | grep -q " available"; then
  echo "iPhone not reachable"; exit 1
fi
xcodegen generate -q
xcodebuild -project Lunii.xcodeproj -scheme LuniiPhone -destination "id=$DEVICE" \
  -derivedDataPath ../build/dd-iphone -allowProvisioningUpdates build -quiet \
  SWIFT_OPTIMIZATION_LEVEL=-O GCC_OPTIMIZATION_LEVEL=s
xcrun devicectl device install app --device "$DEVICE" ../build/dd-iphone/Build/Products/Debug-iphoneos/Lunii.app >/dev/null
xcrun devicectl device process launch --device "$DEVICE" com.example.lunii.ios >/dev/null || true
echo "Installed on iPhone"
