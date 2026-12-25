#!/bin/sh
# Sets up everything: Kindle Drop on this Mac, then Folio on a connected Kindle.
# Double-click to run. Run it again to update.
cd "$(dirname "$0")" || exit 1
K="${KINDLE:-/Volumes/Kindle}"
end() { printf '\n%s\n' "$1"; exit "$2"; }

version() { sed -n 's:.*<key>CFBundleVersion</key><string>\(.*\)</string>.*:\1:p' "$1" 2>/dev/null; }
if [ "$(version "$HOME/Applications/Kindle Drop.app/Contents/Info.plist")" = "$(version mac/Info.plist)" ]; then
    echo "Kindle Drop is up to date."
else
    sh mac/install.command || echo "Kindle Drop was not installed. Carrying on with the Kindle."
fi

printf '\nLooking for the Kindle...\n'
n=0
while [ ! -d "$K/koreader/plugins" ]; do
    [ "$n" = 0 ] && echo "Plug it in. If Folio is already on it, tap Connect to Mac there."
    n=$((n + 1))
    [ "$n" -gt "${WAIT:-60}" ] && end "No Kindle with KOReader found. Nothing was changed on it." 1
    sleep 2
done

P="$K/koreader/plugins/simplehome.koplugin"
NEW="$K/koreader/plugins/.folio-new"
rm -rf "$NEW"
# -X leaves out the hidden files macOS would add. Only its own cp knows it.
cp -RX simplehome.koplugin "$NEW" 2>/dev/null || { rm -rf "$NEW"; cp -R simplehome.koplugin "$NEW"; } ||
    end "Could not copy. Nothing was changed on the Kindle." 1
diff -r -x '._*' -x .DS_Store simplehome.koplugin "$NEW" >/dev/null ||
    { rm -rf "$NEW"; end "The copy came out wrong. Nothing was changed on the Kindle." 1; }
rm -rf "$P"
mv "$NEW" "$P" || end "Could not finish. Run this again." 1
cp simplehome.koplugin/boot/Folio.sh "$K/documents/Folio.sh" || end "Could not finish. Run this again." 1
rm -f "$K/documents/Simple Home.sh"
sync
diskutil eject "$K" >/dev/null 2>&1 || echo "Please eject the Kindle in Finder."
end "Done. Open Folio from the Kindle's library. After an update it comes back by itself." 0
