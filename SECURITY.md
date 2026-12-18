# Security

## Reporting a vulnerability

Please report security problems privately through this repository's **Security → Report a
vulnerability** page (GitHub private vulnerability reporting), not in a public issue. Expect a reply
within a week. Fixes are released as soon as they're ready, with credit if you'd like it.

## What VYRO protects

VYRO can see your phone's screen, hear its sound and control it, so those are what an attacker
would want. Here is how each way in is closed.

### Connecting to the wrong phone, or the wrong Mac connecting to yours

- macOS only lists phones that are **paired with this Mac**, and pairing has to be approved on the
  phone itself. A stranger's phone on public Wi-Fi isn't offered at all.
- VYRO keeps its own **trusted devices** list on top. A phone that isn't on it is never connected
  to; VYRO asks first, with "Not Now" as the safe choice, and Return can't approve it by accident.
  You can forget devices, or turn Wi-Fi off entirely, in the Devices menu.
- **Set Up Wi-Fi** pairs only the phone on this Mac's cable, never one found on the network, and
  a phone that doesn't trust this Mac yet asks for its passcode first. It then joins the trusted list.
- After connecting, VYRO checks that the phone's unique ID matches the trusted one, and stops if not.
- Over USB, the phone's own "Trust This Computer" prompt applies. When several phones are
  connected, VYRO controls only the one it's showing.

### Eavesdropping or tampering on the network

- Video, sound and input travel inside Apple's **CoreDevice tunnel**, which macOS encrypts with keys
  created during pairing. VYRO never sees or stores those keys.
- The library VYRO builds on listens for the phone's video on every network interface. VYRO
  replaces that listener with one **bound to the tunnel's own interface and address**
  (`IPV6_BOUND_IF`), which also **drops any packet that isn't from the phone**. Nobody else on the
  Wi-Fi can send packets into the stream.

### Android phones

- VYRO uses phones **on the cable**, and over Wi-Fi only phones you **set up with the cable first**. It ignores all
  others, and turns off `adb`'s automatic network connections when it starts `adb` itself.
- Wi-Fi uses Android's **Wireless debugging**, which is encrypted (TLS) and lets in only computers the phone's owner
  allowed. VYRO never uses `adb`'s older, unencrypted network mode.
- **Fake phones:** `adb` itself doesn't check which phone it reached, so someone on the same network could pose as
  yours. During setup, on the cable, VYRO leaves a random 256-bit secret on the phone. On each Wi-Fi connection the
  phone must answer a fresh random challenge with it before VYRO shows anything or sends any input. The secret itself
  never crosses the network.
- The secret can be read by other computers the phone's owner allowed to debug it, and by programs running as you on
  this Mac.
- The phone's owner must turn on USB debugging and tap **Allow** for this Mac.
- `adb` is downloaded over HTTPS from Google with a **pinned SHA-256**, and VYRO checks **Google's code signature**
  before it's kept and each time VYRO starts using it. scrcpy's phone component is pinned when VYRO is built.
- The picture and input go through a **socket file in a private folder**, not a network port. While `adb` runs, though,
  other programs on this Mac can use it to reach a phone you allowed, as with any Android tool. VYRO stops it on
  quitting, unless another app had started it.

### Other software on the same Mac

- The decoded picture is served only on `127.0.0.1`, behind a **random 192-bit password** that is new
  each session, kept in memory and checked in constant time. Requests from web pages are refused.
- The helper's Python runs in **isolated mode** (`-I -B`): `PYTHON*` variables, user-installed
  packages and the working folder are ignored, and `DYLD_*` variables are removed. Every binary in
  the app is code-signed, and releases can be notarized.
- Commands from the app are validated (types, ranges, lengths) before anything reaches the phone.

### Data at rest

- VYRO stores **no secrets**. Its preferences hold only trusted phones' IDs and names.
- The helper log (`~/Library/Logs/VYRO/helper.log`) is readable only by you (folder 0700, file 0600)
  and never contains screen content, sound or passwords.

### Supply chain

- The Python runtime is pinned by SHA-256 (`scripts/fetch-python.sh`).
- Every Python package is pinned by version and SHA-256 for both architectures
  (`requirements.lock`, installed with `--require-hashes`, wheels only, no build scripts).
- Packages VYRO doesn't need are left out (`requirements-exclude.txt`), and the build fails if that
  would break an import.
- Releases are built by GitHub Actions from the tagged commit, with SHA-256 sums and GitHub
  build-provenance attestations. Verify one with `gh attestation verify VYRO-….dmg --repo erkipranno-pixel/vyro`.

## Limits

- Anything already running as you on your Mac can do what you can, including using VYRO. VYRO
  can't protect against malware on the Mac itself.
- Control and Wi-Fi need Developer Mode, which also lets Xcode and other developer tools work with
  the phone. Turn it off when you don't need it.
- Releases without an Apple Developer ID are ad-hoc signed, so macOS can't verify who built them.
  Check the SHA-256 and attestation instead.
