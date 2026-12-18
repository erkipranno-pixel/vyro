# VYRO release plan

How VYRO goes from a personal tool to an app anyone can download from GitHub.

## 1. Identity

- **Name:** VYRO. It avoids Apple trademarks: "iPhone" appears only as a plain description ("for iPhone"), never in the name or icon.
- **Icon:** an abstract mark, a "V" whose right half is a mirrored reflection of the left. It shows no Apple hardware.
- **Bundle ID:** `io.github.erkipranno-pixel.vyro`. It must not change after the first release, because macOS ties permissions to it.
- **License:** GPL-3.0-or-later. VYRO ships pymobiledevice3, which is GPL-3.0, so the app as distributed must be GPL-compatible. Licenses of all bundled components are listed in `THIRD_PARTY_NOTICES.md`.

## 2. Security and privacy

What an attacker could want is the phone's screen, its sound, or control of the phone. Each path is covered as follows.

| Risk | Protection |
|---|---|
| Connecting to a stranger's phone, or a stranger's Mac reaching yours, on public Wi-Fi | macOS only offers phones paired with this Mac, and pairing needs physical approval on the phone. On top of that, VYRO keeps its own **trusted devices** list. A phone not on it is never connected; you are asked first, and you can forget devices at any time. After connecting, VYRO checks that the phone's ID matches the trusted one. |
| Eavesdropping on Wi-Fi | Video, sound and touches travel inside Apple's CoreDevice tunnel. That tunnel is encrypted with keys macOS creates when pairing; VYRO never sees or stores them. |
| Packets injected into the video stream from the network | The underlying library listens for video on every network interface. VYRO restricts this to the encrypted tunnel's interface and drops packets that don't come from the phone. |
| Another app on the Mac reading the decoded picture | The local video feed listens only on 127.0.0.1. It needs a random 192-bit password that is new each session, is checked in constant time, and is never written to disk or logs. |
| Code injected into VYRO's Python helper | The bundled Python runs in isolated mode (`-I -B`), so environment variables and user-installed packages are ignored. Every binary in the app is code-signed. |
| Tampered downloads or dependencies | Every Python package is pinned by version and SHA-256. The Python runtime's checksum is verified. Releases publish SHA-256 sums and GitHub build-provenance attestations, and are notarized once a Developer ID is available. |
| Data at rest | VYRO stores no secrets. Settings hold only trusted device IDs and names. Logs are owner-only (0600) and never contain screen content or passwords. |
| Data leaving the Mac | No analytics, accounts or update pings. The one exception: the first time control is set up, Apple's developer support files are downloaded and personalized by Apple's signing server, as Xcode does (see PRIVACY.md). |
| Accidental control | "Allow Control from This Mac" can be turned off (view only). The window title always says whether the link is USB or Wi-Fi. |

Reporting: `SECURITY.md` points to GitHub's private vulnerability reporting.

## 3. Self-contained app

Other people won't have Xcode, Python or pip, so `VYRO.app` carries everything:

- `Contents/MacOS/VYRO`: the Swift app.
- `Contents/Resources/python/`: a relocatable CPython 3.12 from python-build-standalone, checksum-verified.
- `Contents/Resources/helper/`: `vyro_helper.py` plus the pinned packages.
- Each Mach-O file is signed inside-out, then the app. A hardened runtime with minimal entitlements is used for notarization.
- One build per architecture (Apple silicon and Intel), each shipped as a DMG.

## 4. Repository

- `App/`: Swift sources.
- `Helper/`: Python helper and its tests.
- `Resources/`: Info.plist, icon, entitlements.
- `scripts/`: fetch-python, build, make-icon, make-dmg.
- `requirements.txt` (direct pins) and `requirements.lock` (all pins with hashes for both architectures).
- `.github/workflows/ci.yml`: builds and runs tests on every push and pull request.
- `.github/workflows/release.yml`: on a `v*` tag, builds both architectures, signs (Developer ID if secrets are set, otherwise ad-hoc), notarizes, creates DMGs and checksums, adds attestations and drafts a GitHub release.
- Docs: README, SECURITY, PRIVACY, CONTRIBUTING, CHANGELOG, THIRD_PARTY_NOTICES, plus issue templates and a pull request template.
- Dependabot for workflow actions.

## 5. Requirements users must know

| Feature | Needs |
|---|---|
| Screen and sound over USB | macOS 14+, any iPhone that trusts the Mac |
| Control from the Mac | iOS 27+, Developer Mode on |
| Wi-Fi | iOS 27+, Developer Mode on, iPhone paired with the Mac for wireless use, same network |

In v1.0 the first wireless pairing happens outside VYRO. From 1.1, **Devices → Set Up Wi-Fi** does it over the cable. Still to check before 1.1: a Mac that has never had Xcode.

## 6. Distribution and signing

- **Without** an Apple Developer Program membership ($99/year), releases are ad-hoc signed. On first open, macOS blocks the app, and the README explains System Settings → Privacy & Security → Open Anyway.
- **With** a Developer ID, add the GitHub secrets `MACOS_CERT_P12`, `MACOS_CERT_PASSWORD`, `NOTARY_APPLE_ID`, `NOTARY_TEAM_ID` and `NOTARY_PASSWORD`. Releases are then notarized and open with no warnings. Only the workflow handles these; they are never committed.
- Later: a Homebrew cask (`brew install --cask vyro`) and in-app update checks (Sparkle with EdDSA-signed updates).

## 7. Steps

1. Rename, icon and wordmark.
2. Trusted devices and security hardening.
3. Bundled Python runtime with pinned, hashed dependencies; build script.
4. Repository files, docs, tests, CI and release workflows.
5. Full test on a real iPhone: USB, Wi-Fi, the trust prompt, forgetting a device, and the bundled runtime.
6. **Needs the owner:** GitHub account and repository name, commit identity, and the go-ahead to publish.
7. Push, tag `v1.0.0`, check the release build, and publish the release.

## 8. After launch

- Wi-Fi setup assistant (1.1).
- Sparkle updates and a Homebrew cask.
- Non-US keyboard layouts and long-press gestures from the menu.
- Report the open UDP listener upstream to pymobiledevice3.
