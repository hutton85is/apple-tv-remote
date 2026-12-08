# Apple TV Remote for Mac

A menu bar app that turns your MacBook into an Apple TV remote. Click the
remote icon in the menu bar, and a remote shaped like the Siri Remote drops down.
While it's open, your keyboard and trackpad control the TV. Press **⌘C** to
exit.

## Install

You need macOS 13 (Ventura) or newer and the Xcode Command Line Tools.
Full Xcode is not needed.

1. Open **Terminal** and go to this folder:
   ```bash
   cd ~/Downloads/AppleTVRemote
   ```
2. Build and install it (the first run takes a few minutes):
   ```bash
   bash build-app.sh
   ```
   This installs the app in Applications, replaces any older version and opens it.
   The first time, it creates a signing certificate called
   "AppleTVRemote Local Signing" in your keychain. Because of it, macOS remembers the
   Accessibility permission between builds. If macOS asks whether `codesign` may
   use the key, click **Always Allow**.

## First run

1. Click the remote icon in the menu bar.
2. If macOS asks to let the app find devices on your **local network**, click **Allow**.
3. Pick your Apple TV and click **Pair**. A PIN appears on the TV: type it in and click **Pair**.
4. When macOS asks, allow the app in **System Settings › Privacy & Security › Accessibility**.
   This lets the keyboard and trackpad control the TV.

The app remembers your Apple TV and reconnects on its own.

## Controls while the remote is open

| Mac | Apple TV |
|---|---|
| Arrow keys | Move |
| Return | Select |
| Esc | Back |
| Tab | Home |
| 1 / 2 / 3 | Open Netflix / HBO Max / RÚV (when not typing) |
| Space | Play / Pause |
| + / − | Volume up / down |
| Mac volume keys | TV volume (the mute key still mutes the Mac) |
| Letters and numbers | Type, when a text field is open on the TV |
| Delete | Delete a letter, when typing |
| Two-finger swipe on the trackpad | Move |
| Trackpad click (outside the remote) | Select |
| **⌘C** | Close the remote and get your keyboard and trackpad back |

Other ⌘ shortcuts, like ⌘Tab, still work on the Mac.
Swipes going the wrong way? Click the gear › **Reverse swipe direction**.

## Troubleshooting

- **macOS keeps asking for Accessibility.** In Privacy & Security › Accessibility,
  remove *Apple TV Remote* with the − button, then open the remote and allow it once.
  Also make sure only one copy of the app exists:
  `mdfind "kMDItemFSName == 'Apple TV Remote.app'"`.
- **No Apple TV found.** Check that the TV is on and on the same Wi‑Fi as your Mac,
  and that *Local Network* is allowed for the app in Privacy & Security.
- **Helper errors.** See `~/Library/Application Support/AppleTVRemote/bridge.log`.
- **Start over.** Gear › *Change Apple TV…* lets you pick and pair again.

## How it works

- `Sources/AppleTVRemote/`: the Swift app (menu bar icon, remote view, keyboard and trackpad capture).
- `Helper/atv_bridge.py`: a small helper that talks to the Apple TV with the open-source
  [pyatv](https://pyatv.dev) library. The app runs it in the background.
- Pairing keys are kept in `~/.pyatv.conf`, the same file pyatv's `atvremote` command uses.
