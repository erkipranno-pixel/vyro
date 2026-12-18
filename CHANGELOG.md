# Changelog

## 1.1.0-beta.4

- Android sound adapts to uneven connections, so there are fewer clicks and gaps.
- First tests on real Android phones (Samsung Galaxy A16 5G and Xiaomi 14, both Android 15): screen, control and
  sound work.
- The README explains the extra setting that Xiaomi phones can need.

## 1.1.0-beta.3

- **Android phones over Wi-Fi** (Android 11 or later), set up once with the cable. Encrypted, and VYRO checks each
  time that it's really your phone.
- Switch between an iPhone and an Android phone on Wi-Fi in the Devices menu.

## 1.1.0-beta.2

- **Sound from Android phones** (Android 11 or later), with the same mute switch (⌘M) as iPhone.

## 1.1.0-beta.1

A test version.

- **Android phones** over a cable (preview): screen, mouse and keyboard. Google's `adb` is downloaded only if you agree.
- **Set Up Wi-Fi** (Devices menu): pairs the iPhone on the cable with this Mac, without Xcode.

## 1.0.0

First public release.

- iPhone screen and sound over USB; control with mouse, trackpad and keyboard (iOS 27+).
- Wi-Fi mirroring, sound and control, switching automatically with the cable.
- Trusted devices: VYRO only connects over Wi-Fi to phones you approve, and verifies their ID.
- Video listener bound to the encrypted tunnel, accepting only the phone's packets.
- Self-contained app with a checksum-pinned Python runtime and hash-pinned packages.
- New name and icon.
