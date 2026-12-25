# Folio

A clean home screen for KOReader on Kindle, plus a small Mac app that sends books to it.

<p>
  <img src="docs/home.png" width="24%" alt="Home screen">
  <img src="docs/library.png" width="24%" alt="Library">
  <img src="docs/web.png" width="24%" alt="Web">
  <img src="docs/reading.png" width="24%" alt="Reading options">
</p>

- **Library**: everything in your books folder, newest first
- **Web**: a light text browser for Wikipedia, free ebooks, papers and GitHub, with downloads. Swipe or tap the sides to turn pages
- **Transfer**: send books to and from a Mac over Wi-Fi or USB. Wi-Fi turns on and off by itself
- **Send to Kindle** in Finder's right-click and Share menus
- Wi-Fi, light and USB switches on the home screen

## Install

You need a jailbroken Kindle that can open `.sh` files from its library, and [KOReader](https://github.com/koreader/koreader/wiki/Installation-on-Kindle-devices) 2026.07. If the Kindle is not jailbroken yet, start with the [Kindle Modding guide](https://kindlemodding.org/jailbreaking/). This was written on an 11th generation Kindle (firmware 5.19) and has not been tried on others.

With a Mac (macOS 12 or newer):

1. Open KOReader on the Kindle once to check that it works, then exit.
2. Download this repo (**Code > Download ZIP**) and unzip it.
3. Connect the Kindle with a cable. It shows up as a drive.
4. Open `Install.command`. If macOS blocks it, type `sh ` in Terminal, drag the file in and press Return. It sets up the Mac app and the Kindle, and may ask to install Apple's command line tools first. If it does, open it again afterwards.
5. On the Kindle, open **Folio** from the library, like a book.
6. Put the Mac and the Kindle on the same Wi-Fi. Right-click a book in Finder, choose **Send to Kindle**, and tap **Allow** on the Kindle the first time.

Without a Mac, do steps 1 to 3, then copy the `simplehome.koplugin` folder into `koreader/plugins` and `simplehome.koplugin/boot/Folio.sh` into `documents`. Eject the Kindle and open **Folio**.

To start it with the Kindle, turn on **Settings > Open when the Kindle starts**.

To update, download the repo again and repeat steps 3 and 4. To remove it, turn off the start option, then delete `koreader/plugins/simplehome.koplugin` and `documents/Folio.sh` from the Kindle, and **Kindle Drop** from the Applications folder in your home folder.

## Use

Right-click a book on the Mac and choose **Send to Kindle**. It arrives when the Kindle is awake with Folio open. Both have to be on the same Wi-Fi or phone hotspot.

Tap the top left corner of a page to go back to the home screen, and the top right corner for reading options.

Plug in the cable and tap **Connect to Mac** to open the Kindle as a drive. Folio comes back when you eject it or unplug it.

To skip the start-up option once, restart the Kindle with the cable plugged into a computer.

## Test

    sh tests/test_launcher.sh
    python3 tests/share_client.py KINDLE_ADDRESS 20
