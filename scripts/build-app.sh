#!/bin/zsh
# Builds Lunii.app (universal arm64 + x86_64) and the `lunii` CLI into ./build.
set -euo pipefail
cd "$(dirname "$0")/.."
VERSION=${VERSION:-0.2.0}
OUT=build
APP=$OUT/Lunii.app

./scripts/build-ffmpeg.sh
xcrun swift build -c release --arch arm64 --arch x86_64 --product LuniiApp
xcrun swift build -c release --arch arm64 --arch x86_64 --product lunii
BIN=$(xcrun swift build -c release --arch arm64 --arch x86_64 --show-bin-path)

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/LuniiApp" "$APP/Contents/MacOS/Lunii"
cp "$BIN/lunii" "$OUT/lunii"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$APP/Contents/Resources/"
cp "$OUT/ffmpeg/ffmpeg" "$APP/Contents/MacOS/ffmpeg"
cp -R "$OUT/ffmpeg/LICENSES" "$APP/Contents/Resources/ffmpeg-licenses"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Lunii</string>
  <key>CFBundleDisplayName</key><string>Lunii</string>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID:-app.lunii.manager}</string>
  <key>CFBundleExecutable</key><string>Lunii</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleDevelopmentRegion</key><string>fr</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>Pour enregistrer ta voix quand tu crées une histoire (les titres annoncés sur la Lunii).</string>
  <key>NSRemovableVolumesUsageDescription</key><string>Lunii a besoin d'accéder à la carte de ta Lunii ou de ta Flam pour gérer ses histoires.</string>
  <key>NSDownloadsFolderUsageDescription</key><string>Pour installer les packs que tu as téléchargés.</string>
</dict></plist>
PLIST

# Ad-hoc signature (set SIGN_ID to a Developer ID to distribute).
codesign --force --options runtime --sign "${SIGN_ID:--}" "$APP/Contents/MacOS/ffmpeg"
ENT="$(mktemp)"
printf '<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n<plist version="1.0"><dict><key>com.apple.security.device.audio-input</key><true/></dict></plist>\n' > "$ENT"
codesign --force --options runtime --entitlements "$ENT" --sign "${SIGN_ID:--}" "$APP"
rm -f "$ENT"
codesign --force --sign "${SIGN_ID:--}" "$OUT/lunii"
echo "✅ $APP et $OUT/lunii"
