# calc-vault

An iPhone calculator that hides a photo and video gallery. It works as a normal calculator (scientific when you turn the phone sideways) until you type your code.

## What it does
- **Calculator:** operator precedence, repeat equals, percent, brackets, memory and scientific functions.
- **Your code:** 4, 6 or 8 digits, chosen on first launch. Type it on the calculator to open the gallery. Optional Face ID by holding a key; which key, for how long, and whether the display has to show 0 are settings.
- **Gallery:** month sections, pinch to resize, drag to select, search (names, captions, dates, and words in photos), filters, albums, a duplicate finder, favorites, captions, 30-day Recently Deleted.
- **Viewer:** swipe between items, pinch or double-tap to zoom, see-through filmstrip, pull down to close, swipe up for info, slideshow. Pictures and videos shrink to fit between the controls while those are showing. All of it can be changed in the viewer's settings.
- **Editor:** crop, turn, mirror, adjust and filter photos. Saves a copy, the original stays.
- **Videos:** start by themselves, loop, scrub, 0.25× to 2× speed, double-tap the sides to skip, hold for 2×, save a frame. Long ones continue where you left them.
- **Live Photos and GIFs** play too.
- **Importing:** from Photos (originals, with an offer to remove them there afterwards), camera, Files or the clipboard. Whole folders from Files, or zips of them, become albums, one per folder, subfolders included. Exact copies are skipped. (iOS only allows picking folders directly when the app is signed under its own bundle ID. Otherwise copy the folder in Files and paste it in the app, zip it, or turn on Folder in Files in the settings and put it in there.)
- **Backup:** the whole library in one encrypted file with its own password, which can be restored into any copy of the app.
- **Hiding:** locks when you leave, shows a calculator in the app switcher, can lock when placed face down or shaken, and can have a decoy library with its own code.

## How it's stored
Each library has a random 256-bit key. The key is wrapped with one derived from your code (PBKDF2-SHA256) and kept in the iOS keychain. Photos, videos, thumbnails and the index are encrypted with AES-GCM in 1 MB blocks. Videos are decrypted in memory while they play. A decrypted copy only exists for a moment while importing, sharing or saving back to Photos.

Things to know:
- There is no reset. Without the code (or Face ID, if turned on), the library can't be opened.
- Deleting the app deletes the library, so keep a backup.
- Folder in Files is off by default, because it makes a visible folder (On My iPhone › Calculator). The library itself is never stored there.
- A short numeric code relies on the iPhone's keychain for protection. It keeps out people holding your phone, not a forensic lab with your unlocked device.
- This hasn't had an outside security audit.

## Building
No Mac needed. The **Build IPA** workflow builds an unsigned IPA on GitHub Actions and puts it on the `latest` release; **Tests** runs unit and simulator tests. The project is generated from `project.yml` with [XcodeGen](https://github.com/yonaskolb/XcodeGen). Sign the IPA yourself before installing it (`com.obaba.calculator`, no special entitlements). Needs iOS 17 or later.

## Disclosure
Written with help from an AI assistant (Claude).

## License
MIT
