#!/bin/bash
# audience: machine
# Builds build-objc/Codenotch VP.app from VP-ObjC/ (same steps as the clang
# block in VP-ObjC/README-VP.md, kept in one script so the file list -- now
# including WiFiMonitor.m and CoreWLAN, PR136 -- cannot drift). Does not
# install; run Scripts/install-vp-objc.sh afterwards.
set -euo pipefail
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_DIR"
APP="build-objc/Codenotch VP.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

clang -fobjc-arc -Wall -Wno-unused-function \
  -framework AppKit -framework CoreGraphics -framework Security -framework QuartzCore -framework CoreWLAN \
  VP-ObjC/Palette.m VP-ObjC/Glyphs.m VP-ObjC/UsageModel.m \
  VP-ObjC/ClaudeUsageFile.m VP-ObjC/ClaudeOAuthUsage.m VP-ObjC/CodexUsageReader.m \
  VP-ObjC/WiFiMonitor.m VP-ObjC/NotchWindow.m VP-ObjC/AppDelegate.m VP-ObjC/main.m \
  -o "$APP/Contents/MacOS/Codenotch VP"

cp VP/Info.plist "$APP/Contents/Info.plist"
cp VP-ObjC/assets/icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
for svg in icon-settings icon-quit; do
  [ -f "VP-ObjC/assets/$svg.svg" ] && cp "VP-ObjC/assets/$svg.svg" "$APP/Contents/Resources/$svg.svg"
done
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(git rev-list --count HEAD)" "$APP/Contents/Info.plist"
codesign --force --deep -s - "$APP" >/dev/null 2>&1
echo "built: $APP"
