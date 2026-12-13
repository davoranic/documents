#!/bin/zsh
# Builds Documents and puts it in /Applications, where the Mac expects an app
# to live, then points the Claude connector at the copy it just installed.
#
#     ./install.sh
#
# The shelf file the app reads is written into the bundle, so the app reads the
# same links.json whether it is opened from the Finder or run from the command
# line.
set -eu
cd "$(dirname "$0")"

version="$(cat VERSION)"
here="$(cd .. && pwd)"
shelf="${SHELF_DATA:-$here/links.json}"
app="/Applications/Documents.app"
staged="$(mktemp -d)/Documents.app"

echo "building"
swift build -c release

echo "assembling $staged"
mkdir -p "$staged/Contents/MacOS" "$staged/Contents/Resources"
cp .build/release/DocumentsApp "$staged/Contents/MacOS/Documents"
cp .build/release/documents-mcp "$staged/Contents/MacOS/documents-mcp"
cp Resources/icon.icns "$staged/Contents/Resources/icon.icns"
# The icon that follows Light and Dark (macOS 26), drawn to the app icon standard by
# ~/chat-archive/_app/make-icon.sh; icon.icns stays for anything that reads the file.
[ -f Resources/Assets.car ] && cp Resources/Assets.car "$staged/Contents/Resources/Assets.car"
cat > "$staged/Contents/Info.plist" <<PLIST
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
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>NSHumanReadableCopyright</key><string>© 2026 Davor Anic</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSSupportsAutomaticTermination</key><false/>
  <key>LSEnvironment</key>
  <dict><key>SHELF_DATA</key><string>$shelf</string></dict>
</dict>
</plist>
PLIST
codesign --force --deep -s - "$staged" 2>&1 | tail -1

echo "installing $app"
osascript -e 'quit app "Documents"' 2>/dev/null || true
sleep 1
rm -rf "$app"
cp -R "$staged" "$app"
rm -rf "$(dirname "$staged")"

echo "connecting"
"$app/Contents/MacOS/Documents" --connect claude-code
