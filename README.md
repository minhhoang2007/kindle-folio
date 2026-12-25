# Simple Home

A clean home screen for KOReader on Kindle, plus a small Mac app that sends books to it.

- **Library**: everything in your books folder, newest first
- **Web**: a light text browser for Wikipedia, free ebooks, papers and GitHub, with downloads
- **Transfer**: send books to and from a Mac over Wi-Fi or USB. Wi-Fi turns on and off by itself
- **Send to Kindle** in Finder's right-click and Share menus
- Wi-Fi, light and USB switches on the home screen

## Install

1. Copy `simplehome.koplugin` into `koreader/plugins` on the Kindle.
2. Copy `simplehome.koplugin/boot/Simple Home.sh` into `documents`, then open it from the Kindle library.
3. On the Mac, open `mac/install.command`.

Needs a jailbroken Kindle and KOReader 2026.07. Written on an 11th generation Kindle.

## Use

Right-click a book on the Mac and choose **Send to Kindle**. It arrives when the Kindle is awake with Simple Home open. The first time, tap **Allow** on the Kindle. Both have to be on the same Wi-Fi or phone hotspot.

Tap the top left corner of a page to go back to the home screen, and the top right corner for reading options.

Plug in the cable and tap **Connect to Mac** to open the Kindle as a drive. Simple Home comes back when you unplug it.

To skip the start-up option once, restart the Kindle with the cable plugged into a computer.

## Test

    sh tests/test_launcher.sh
    python3 tests/share_client.py KINDLE_ADDRESS 20
