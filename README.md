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

It's free and open source, with no accounts or tracking. VYRO goes online only when it needs Apple's
developer support files to set up control or Wi-Fi: it downloads them from GitHub, and Apple signs
them for your phone, which sends Apple the phone's hardware identifiers. [Details](PRIVACY.md).

**New here? Follow the [step-by-step guide](#step-by-step-guide).**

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

## Step-by-step guide

<a id="install"></a>
### 1. Install VYRO

1. Open the [latest release](../../releases/latest) and, under **Assets**, download the file for your Mac:
   `apple-silicon` for M-series chips, `intel` for older Macs. **Apple menu → About This Mac** shows which you have.
2. Open the file and drag **VYRO** to **Applications**.
3. Open VYRO. If macOS blocks it, go to **System Settings → Privacy & Security**, scroll down and click
   **Open Anyway**. This happens because VYRO isn't signed with an Apple Developer ID yet.
4. Allow **Camera** (macOS treats a cabled iPhone's screen as a camera) and **Microphone** (for its sound).
   VYRO doesn't record anything.

### 2. See your iPhone with a cable

1. Connect the iPhone to the Mac and unlock it.
2. If the iPhone asks whether to trust this computer, tap **Trust** and enter your passcode.
3. The iPhone's screen appears in the VYRO window.

If watching is all you need, you're done.

### 3. Control your iPhone

This needs iOS 27 or later.

1. On the iPhone, open **Settings → Privacy & Security → Developer Mode**, turn it on and let the phone restart.
   It's a security setting meant for developers, so turn it off again if you stop using VYRO.
   If it isn't listed, pair the phone with Xcode first, as in step 4.
2. Unlock the iPhone and connect it again. The first setup needs the internet and can take a moment.
3. Use the phone from the Mac:

| To | Do this |
|---|---|
| Tap | Click |
| Swipe | Drag, or scroll |
| Type | Click a text field, then use the Mac's keyboard |
| Go home | ⌘1, or drag up from the bottom edge |
| Open the App Switcher | ⌘2 |
| Change the volume | ⌘= and ⌘- |
| Mute on the Mac | ⌘M |

To only watch, turn off **iPhone menu → Allow Control from This Mac**.

### 4. Go wireless (optional)

This needs iOS 27 or later, Developer Mode, and the iPhone and Mac on the same Wi-Fi network.
VYRO can't do the first wireless pairing itself yet, so it's done once in Apple's free Xcode:

1. Install Xcode 27 or later from the Mac App Store. It's a large download.
2. Pair the iPhone by following Apple's
   [Device Hub guide](https://developer.apple.com/documentation/xcode/managing-your-simulated-and-physical-devices-in-device-hub).
3. Open VYRO with the cable unplugged and the iPhone unlocked. After a few seconds VYRO asks whether to
   trust the phone over Wi-Fi. Choose **Trust This iPhone** only if it's yours.

VYRO then finds the phone by itself. Use the **Devices** menu to turn Wi-Fi off or forget a phone.

### Something not working?

| Problem | Try this |
|---|---|
| macOS won't open VYRO | **System Settings → Privacy & Security → Open Anyway** |
| No picture with a cable | Unlock the iPhone, tap **Trust**, and check VYRO is allowed under **System Settings → Privacy & Security → Camera**. Then press ⌘R |
| "View only: turn on Developer Mode" | Do step 3 |
| "View only: control needs iOS 27" | Update the iPhone. You can still watch with a cable |
| "No trusted iPhone found on Wi-Fi" | Unlock the iPhone, put both on the same network, and check the phone is paired (step 4). Then press ⌘R |
| Wi-Fi still fails | Use the cable. Guest and public networks often stop devices from seeing each other |

Still stuck? [Open an issue](../../issues/new/choose).

### Check your download (optional)

Compare this with `SHA256SUMS.txt` on the release page:

```bash
shasum -a 256 ~/Downloads/VYRO-*.dmg
```

## Security and privacy

- Over Wi-Fi, everything travels inside the encrypted tunnel macOS keeps with phones paired to
  this Mac. VYRO holds no keys and stores no secrets.
- VYRO adds its own **trusted devices** list on top. It checks the phone's identity after connecting,
  and listens for the phone's video only on that encrypted tunnel, never on your Wi-Fi network.
- The decoded picture stays on this Mac, behind a one-time password on the loopback interface.
- No accounts, analytics or tracking.

The details are in [SECURITY.md](SECURITY.md) and [PRIVACY.md](PRIVACY.md).

## Build from source

Needs Swift 6.2 or later, which comes with Xcode 26 and later or its command line tools
(`xcode-select --install`).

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
