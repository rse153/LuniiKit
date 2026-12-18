#!/bin/sh
# Builds Lunii.app signed "Developer ID", packs it in a DMG, notarizes and staples it.
#   tools/release_mac.sh [--install]     --install  also copies the app to /Applications.
# Needs a Developer ID team in Xcode/Local.xcconfig and an App Store Connect API key for notarization:
# NOTARY_KEY_ID, NOTARY_ISSUER and NOTARY_KEY (path to the .p8), from the environment or tools/release.env.
# Bumps the build number first.
set -e
cd "$(dirname "$0")/../Xcode"
[ -f ../tools/release.env ] && . ../tools/release.env
: "${NOTARY_KEY_ID:?}" "${NOTARY_ISSUER:?}" "${NOTARY_KEY:?}"
TEAM_ID=${TEAM_ID:-$(sed -n 's/^DEVELOPMENT_TEAM *= *//p' Local.xcconfig 2>/dev/null)}
: "${TEAM_ID:?set DEVELOPMENT_TEAM in Xcode/Local.xcconfig}"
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
  <key>teamID</key><string>$TEAM_ID</string>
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
xcrun notarytool submit "$DMG" --key "$NOTARY_KEY" --key-id "$NOTARY_KEY_ID" --issuer "$NOTARY_ISSUER" --wait
xcrun stapler staple "$DMG"
xcrun stapler staple "$APP"
xcrun stapler validate -q "$DMG"
spctl -a -t exec -v "$APP"
if [ "$1" = "--install" ]; then
  rm -rf /Applications/Lunii.app && cp -R "$APP" /Applications/ && echo "Installée dans /Applications"
fi
echo "✅ $DMG"
