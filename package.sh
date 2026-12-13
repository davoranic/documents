#!/bin/zsh
# Packages Documents for handing to another Mac: a release build, signed with
# the Developer ID so macOS will open it, zipped as build/Documents-<version>.zip.
#
#     ./package.sh             build, sign and zip
#     ./package.sh --notarize  also send it to Apple to be notarized, and staple
#                              the ticket (needs a saved notarytool profile:
#                              NOTARY_PROFILE, "ResumeBuilder" unless set)
#
# Unlike install.sh, the packaged app names no shelf file of its own: on a Mac
# that has none it keeps its shelf in its Application Support folder. The
# version comes from the VERSION file; the build number is BUILD_NUMBER, 1
# unless set.
set -eu
cd "$(dirname "$0")"

version="$(cat VERSION)"
build="${BUILD_NUMBER:-1}"
out="build"
app="$out/Documents.app"
zip="$out/Documents-$version.zip"

echo "building $version ($build)"
swift build -c release

rm -rf "$app" "$zip"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/DocumentsApp "$app/Contents/MacOS/Documents"
cp .build/release/documents-mcp "$app/Contents/MacOS/documents-mcp"
cp Resources/icon.icns "$app/Contents/Resources/icon.icns"
[ -f Resources/Assets.car ] && cp Resources/Assets.car "$app/Contents/Resources/Assets.car"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Documents</string>
  <key>CFBundleDisplayName</key><string>Documents</string>
  <key>CFBundleIdentifier</key><string>com.davoranic.documents</string>
  <key>CFBundleExecutable</key><string>Documents</string>
  <key>CFBundleIconFile</key><string>icon</string>
  <key>CFBundleIconName</key><string>icon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleVersion</key><string>$build</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>NSHumanReadableCopyright</key><string>© 2026 Davor Anic</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
</dict>
</plist>
PLIST

# Signed with the Developer ID when this Mac has one, so another Mac will open
# it; otherwise signed for this Mac only.
identity="$(security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)"
if [ -n "$identity" ]; then
  echo "signing as $identity"
  codesign --force --options runtime --timestamp --sign "$identity" "$app/Contents/MacOS/documents-mcp"
  codesign --force --options runtime --timestamp --sign "$identity" "$app"
else
  echo "no Developer ID on this Mac: signing for this Mac only"
  codesign --force --deep --sign - "$app"
fi
codesign --verify --strict --verbose=1 "$app"

ditto -c -k --keepParent "$app" "$zip"

if [ "${1:-}" = "--notarize" ]; then
  profile="${NOTARY_PROFILE:-ResumeBuilder}"
  xcrun notarytool submit "$zip" --keychain-profile "$profile" --wait
  xcrun stapler staple "$app"
  rm -f "$zip"
  ditto -c -k --keepParent "$app" "$zip"
  spctl --assess --type execute --verbose "$app"
else
  echo "not notarized: another Mac will warn before opening it. Run ./package.sh --notarize to fix that."
fi
echo "package: $(pwd)/$zip"
