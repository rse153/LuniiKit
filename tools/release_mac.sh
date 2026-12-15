#!/bin/sh
# Builds Lunii.app signed "Developer ID" (personal team, certificate managed by Xcode in the cloud),
# packs it in a DMG, notarizes and staples it.   tools/release_mac.sh [--install]
#   --install  also copies the app to /Applications.
# Notarization uses the App Store Connect key kept in a private folder.
# Bumps the build number first.
set -e
cd "$(dirname "$0")/../Xcode"
KEY_ID=YOUR_KEY_ID
ISSUER=YOUR_ISSUER_ID
KEY="$HOME/.private_keys/AuthKey_$KEY_ID.p8"
OUT=../build/release

BUILD=$(grep 'CURRENT_PROJECT_VERSION:' project.yml | head -1 | grep -oE '[0-9]+')  # the Mac target's (first)
NEXT=$((BUILD + 1))
sed -i '' "s/CURRENT_PROJECT_VERSION: \"$BUILD\"/CURRENT_PROJECT_VERSION: \"$NEXT\"/" project.yml
VERSION=$(grep 'MARKETING_VERSION:' project.yml | head -1 | grep -oE '[0-9.]+')
echo "Lunii $VERSION ($NEXT)"

../scripts/build-ffmpeg.sh
xcodegen generate -q
rm -rf "$OUT" && mkdir -p "$OUT"
xcodebuild -project Lunii.xcodeproj -scheme Lunii -configuration Release -destination 'generic/platform=macOS' \
  -archivePath "$OUT/Lunii.xcarchive" -allowProvisioningUpdates archive -quiet
cat > "$OUT/ExportOptions.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>method</key><string>developer-id</string>
  <key>teamID</key><string>YOUR_TEAM_ID</string>
  <key>signingStyle</key><string>automatic</string>
</dict></plist>
PLIST
xcodebuild -exportArchive -archivePath "$OUT/Lunii.xcarchive" -exportPath "$OUT/export" \
  -exportOptionsPlist "$OUT/ExportOptions.plist" -allowProvisioningUpdates -quiet
APP="$OUT/export/Lunii.app"
codesign --verify --deep --strict "$APP"

DMG="$OUT/Lunii-$VERSION.dmg"
STAGE="$OUT/dmg"
mkdir -p "$STAGE" && cp -R "$APP" "$STAGE/" && ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "Lunii $VERSION" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG" -quiet
rm -rf "$STAGE"
xcrun notarytool submit "$DMG" --key "$KEY" --key-id "$KEY_ID" --issuer "$ISSUER" --wait
xcrun stapler staple "$DMG"
xcrun stapler staple "$APP"
xcrun stapler validate -q "$DMG"
spctl -a -t exec -v "$APP"
if [ "$1" = "--install" ]; then
  rm -rf /Applications/Lunii.app && cp -R "$APP" /Applications/ && echo "Installée dans /Applications"
fi
echo "✅ $DMG"
