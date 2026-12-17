<p align="center">
  <img src="docs/images/icon.png" width="128" alt="VYRO icon">
</p>
<p align="center">
  <img src="docs/images/wordmark.svg" width="300" alt="VYRO">
</p>
<p align="center">
  Your iPhone, on your Mac. See it, hear it and control it, over a cable or Wi-Fi.
</p>

---

VYRO shows your iPhone's screen in a Mac window, plays its sound through your Mac, and lets you
use the phone with your mouse, trackpad and keyboard. Plug in a cable, or leave the phone on the
same Wi-Fi and VYRO finds it, but only if you've told VYRO it's yours.

It's free, open source, and talks to nothing but your phone.

## Features

- **Live screen** in a resizable window that follows the phone into landscape, and full screen.
- **Sound** from the phone through your Mac, with a mute switch (⌘M).
- **Control**: click to tap, drag to swipe, scroll with the trackpad or wheel, and type.
  Swipe up from the bottom edge to go home. Menu shortcuts: Home ⌘1, App Switcher ⌘2, volume ⌘= and ⌘-.
- **USB or Wi-Fi**, switching automatically when you plug in or unplug.
- **Trusted devices**: VYRO never connects over a network to a phone you haven't approved.
- **View-only mode** when you just want to watch.

## Requirements

| | Needs |
|---|---|
| Screen and sound over USB | macOS 14 or later, an iPhone that trusts this Mac |
| Control from the Mac | iOS 27 or later, with **Developer Mode** on |
| Wi-Fi | iOS 27 or later, Developer Mode on, the iPhone paired with this Mac for wireless use, both on the same network |

Turn on Developer Mode on the iPhone in **Settings → Privacy & Security → Developer Mode**
(the iPhone restarts). If you don't see it, connect the phone to the Mac with a cable and open
VYRO once, then look again.

## Install

1. Download the disk image for your Mac from [Releases](../../releases/latest):
   `apple-silicon` for M-series Macs, `intel` for older ones.
2. Open it and drag **VYRO** to **Applications**.
3. Open VYRO. If macOS says it can't check the app, open **System Settings → Privacy & Security**,
   scroll down and click **Open Anyway**. (Releases signed with an Apple Developer ID don't need this.)
4. Allow **Camera** (macOS treats a cabled iPhone's screen as a camera) and **Microphone**
   (for its sound). Nothing is recorded.

To check a download, compare its SHA-256 with `SHA256SUMS.txt` on the release page:

```bash
shasum -a 256 ~/Downloads/VYRO-*.dmg
```

## Use

- **Cable:** connect the iPhone, unlock it, and tap **Trust** on the phone if it asks.
- **Wi-Fi:** unplug. After a few seconds VYRO looks for your phone on the network. The first time,
  it asks **Trust "<name>" over Wi-Fi?** Choose **Trust This iPhone** only if it's yours.
- **Devices menu:** turn Wi-Fi connections off, or forget a trusted phone.
- **iPhone menu → Allow Control from This Mac:** switch to view-only.

## Security and privacy

- Over Wi-Fi, everything travels inside the encrypted tunnel macOS keeps with phones paired to
  this Mac. VYRO holds no keys and stores no secrets.
- VYRO adds its own **trusted devices** list on top. It checks the phone's identity after connecting,
  and listens for the phone's video only on that encrypted tunnel, never on your Wi-Fi network.
- The decoded picture stays on this Mac, behind a one-time password on the loopback interface.
- No accounts, analytics or tracking.

The details are in [SECURITY.md](SECURITY.md) and [PRIVACY.md](PRIVACY.md).

## Build from source

Needs macOS 14+ and the Xcode command line tools (`xcode-select --install`).

```bash
./scripts/build.sh
```

```bash
open dist/VYRO.app
```

The build downloads a checksum-pinned Python runtime and installs hash-pinned packages from
`requirements.lock`. See [CONTRIBUTING.md](CONTRIBUTING.md).

## How it works

The window is a small Swift/AppKit app. Over USB it shows the phone through AVFoundation, the same
way QuickTime does. Control and Wi-Fi go through a Python helper bundled inside the app. It uses
[pymobiledevice3](https://github.com/doronz88/pymobiledevice3) to speak Apple's CoreDevice protocols:
HID events for touches and keys, and the screen and audio stream over Wi-Fi.

## Credits and license

VYRO is free software under the [GNU GPL v3 or later](LICENSE). It is built on
[pymobiledevice3](https://github.com/doronz88/pymobiledevice3) and
[python-build-standalone](https://github.com/astral-sh/python-build-standalone). Bundled components
and their licenses are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

VYRO is not affiliated with or endorsed by Apple Inc. iPhone, Mac and macOS are trademarks of
Apple Inc.
