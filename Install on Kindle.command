#!/bin/sh
# Copies Folio to a Kindle that is connected as a drive. Double-click to run.
cd "$(dirname "$0")" || exit 1
K="${KINDLE:-/Volumes/Kindle}"
end() { printf '\n%s\n' "$1"; exit "$2"; }

echo "Looking for the Kindle..."
n=0
while [ ! -d "$K/koreader/plugins" ]; do
    [ "$n" = 0 ] && echo "Plug it in, then tap Connect to Mac on the Kindle."
    n=$((n + 1))
    [ "$n" -gt "${WAIT:-60}" ] && end "No Kindle with KOReader found. Nothing was changed." 1
    sleep 2
done

P="$K/koreader/plugins/simplehome.koplugin"
NEW="$K/koreader/plugins/.folio-new"
rm -rf "$NEW"
cp -R simplehome.koplugin "$NEW" || end "Could not copy. Nothing was changed." 1
diff -r simplehome.koplugin "$NEW" >/dev/null || { rm -rf "$NEW"; end "The copy came out wrong. Nothing was changed." 1; }
rm -rf "$P"
mv "$NEW" "$P" || end "Could not finish. Run this again." 1
cp simplehome.koplugin/boot/Folio.sh "$K/documents/Folio.sh" || end "Could not finish. Run this again." 1
rm -f "$K/documents/Simple Home.sh"
sync
diskutil eject "$K" >/dev/null 2>&1 || echo "Please eject the Kindle in Finder."
end "Done. Folio comes back on the Kindle by itself. If not, open it from the library." 0
