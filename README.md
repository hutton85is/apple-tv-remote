# Apple TV Remote for Mac

Control your Apple TV from your MacBook's keyboard and trackpad.

Apple TV Remote is a small macOS app that lives in the menu bar, next to the
Wi‑Fi, battery and Control Center icons. It finds the Apple TVs on your network.
Click its icon and a remote shaped like the Siri Remote drops down. While the
remote is open, your keyboard and trackpad control the TV instead of the Mac.
Press **⌘C** to close it and get your keyboard back.

## Features

- **Menu bar app.** There's no Dock icon or window to manage, only an icon in the menu bar.
- **Finds Apple TVs automatically.** Any Apple TV on the same Wi‑Fi network shows up. Pair it once with a PIN, and the app reconnects to it on its own after that.
- **Keyboard control.** Arrow keys move, Return selects, Esc goes back and Tab goes Home.
- **Trackpad control.** Swipe with two fingers to move, and click to select.
- **App shortcuts.** Press **1**, **2** or **3** to open **Netflix**, **HBO Max** or **RÚV**.
- **Typing.** When a search or text field is open on the TV, type on the Mac keyboard.
- **Volume and playback.** Space plays and pauses. The **+ / −** keys and the Mac's volume keys change the TV's volume.

## Keyboard and trackpad controls

These work while the remote is open:

| On the Mac | On the Apple TV |
|---|---|
| ↑ ↓ ← → arrow keys | Move up, down, left, right |
| Return | Select |
| Esc | Back |
| Tab | Home |
| **1** | Open Netflix |
| **2** | Open HBO Max |
| **3** | Open RÚV |
| Space | Play / Pause |
| + / − | Volume up / down |
| Mac volume keys | TV volume (the mute key still mutes the Mac) |
| Letters and numbers | Type, when a text field is open on the TV |
| Delete | Delete a letter, when typing |
| Two-finger swipe on the trackpad | Move |
| Trackpad click (outside the remote) | Select |
| **⌘C** | Close the remote and give the keyboard and trackpad back to the Mac |

The 1, 2 and 3 shortcuts work only when you're not typing in a text field on the TV.
Other ⌘ shortcuts, like ⌘Tab, still work on the Mac while the remote is open.
If swipes go the wrong way, click the gear and turn on **Reverse swipe direction**.

## Requirements

- A Mac running macOS 13 (Ventura) or newer
- An Apple TV on the same Wi‑Fi network as the Mac
- The Xcode Command Line Tools (full Xcode is not needed). If they're missing, the build script offers to install them.

### Tested on

| | |
|---|---|
| Mac | MacBook Air, 13-inch, M5 |
| Chip | Apple M5 |
| Memory | 24 GB |
| macOS | Golden Gate 27.2.1 |

## Install

1. Open **Terminal** and download the project:
   ```bash
   git clone https://github.com/hutton85is/apple-tv-remote.git
   cd apple-tv-remote/AppleTVRemote
   ```
2. Build and install the app. The first run takes a few minutes:
   ```bash
   bash build-app.sh
   ```
   The script installs **Apple TV Remote** in your Applications folder, replaces any
   older version and opens the app.

   The first time, the script also creates a signing certificate in your keychain
   called "AppleTVRemote Local Signing". It lets macOS remember the app's permissions
   when you build it again. If macOS asks whether `codesign` may use the key, click
   **Always Allow**.

## First run

1. Click the remote icon in the menu bar.
2. If macOS asks to let the app find devices on your **local network**, click **Allow**.
3. Pick your Apple TV and click **Pair**. A PIN appears on the TV. Type it in and click **Pair**.
4. When macOS asks, turn on the app in **System Settings › Privacy & Security › Accessibility**.
   This permission lets the app take keyboard and trackpad input. If the keyboard still
   doesn't work, also turn on the app in **Privacy & Security › Input Monitoring**.

The app remembers your Apple TV and reconnects to it on its own.

## Troubleshooting

- **macOS keeps asking for Accessibility.** In Privacy & Security › Accessibility,
  select *Apple TV Remote*, remove it with the − button, then open the remote and allow it again.
  Also make sure only one copy of the app exists:
  `mdfind "kMDItemFSName == 'Apple TV Remote.app'"`.
- **No Apple TV is found.** Check that the TV is on and on the same Wi‑Fi network as your Mac,
  and that *Local Network* is allowed for the app in Privacy & Security.
- **The app can't talk to the TV.** The helper writes errors to
  `~/Library/Application Support/AppleTVRemote/bridge.log`.
- **Use a different Apple TV.** Click the gear, then *Change Apple TV…*, to pick a TV and pair again.

## How it works

The app has two parts:

- **The Mac app** (`AppleTVRemote/Sources/AppleTVRemote/`) is written in Swift. It draws
  the menu bar icon and the remote, and it captures the keyboard and trackpad while the
  remote is open.
- **A helper** (`AppleTVRemote/Helper/atv_bridge.py`) talks to the Apple TV. It uses the
  open-source [pyatv](https://pyatv.dev) library and runs in the background. The build
  script installs it with its own copy of Python in
  `~/Library/Application Support/AppleTVRemote/`.

Pairing keys are kept in `~/.pyatv.conf`, the same file that pyatv's `atvremote` command uses.

### Project layout

```
AppleTVRemote/
├── build-app.sh              builds, signs and installs the app
├── Package.swift             Swift package definition
├── Resources/Info.plist      app settings
├── Helper/atv_bridge.py      helper that talks to the Apple TV
└── Sources/AppleTVRemote/
    ├── App.swift             menu bar icon and the drop-down remote
    ├── InputCapture.swift    keyboard and trackpad capture
    ├── RemoteModel.swift     connection, pairing and remote commands
    └── RemoteViews.swift     the remote's interface
```
