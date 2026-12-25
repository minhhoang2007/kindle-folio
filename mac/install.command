#!/bin/sh
# Builds Kindle Drop and puts it in your Applications folder.
set -e
cd "$(dirname "$0")"
if ! xcrun --find clang >/dev/null 2>&1; then
    echo "Apple's command line tools are needed. Follow the prompt, then run this again."
    xcode-select --install
    exit 1
fi
APP="$HOME/Applications/Kindle Drop.app"
SHARE="$APP/Contents/PlugIns/Share.appex"
BUILD="$(mktemp -d)"
osascript -e 'quit app "Kindle Drop"' >/dev/null 2>&1 || true

echo "Building..."
xcrun clang -O2 -fobjc-arc -mmacosx-version-min=12.0 KindleDrop.m \
    -framework Cocoa -o "$BUILD/KindleDrop"
xcrun clang -O2 -fobjc-arc -fapplication-extension -mmacosx-version-min=12.0 Share.m \
    -framework Cocoa -framework UniformTypeIdentifiers -e _NSExtensionMain -o "$BUILD/KindleDropShare"

rm -rf "$HOME/Applications/Kindle Drop.app"
mkdir -p "$APP/Contents/MacOS" "$SHARE/Contents/MacOS"
cp "$BUILD/KindleDrop" "$APP/Contents/MacOS/Kindle Drop"
cp Info.plist "$APP/Contents/Info.plist"
cp "$BUILD/KindleDropShare" "$SHARE/Contents/MacOS/KindleDropShare"
cp Share-Info.plist "$SHARE/Contents/Info.plist"
cp Share.entitlements "$BUILD/"
xattr -cr "$APP"
codesign --force --sign - --entitlements "$BUILD/Share.entitlements" "$SHARE"
codesign --force --sign - "$APP"

# Tell macOS about the new menu items.
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"
pluginkit -a "$SHARE" || true
pluginkit -e use -i io.github.simplehome.kindledrop.share || true
/System/Library/CoreServices/pbs -update >/dev/null 2>&1 || true

echo
echo "Installed. Right-click a book in Finder and look for Send to Kindle"
echo "under Quick Actions or Services, or Kindle Drop in the Share menu."
open "$APP"
