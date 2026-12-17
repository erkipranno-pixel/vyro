# Privacy

VYRO has no accounts, analytics, crash reporting or ads, and no servers of its own.

**What stays on your Mac:** the phone's picture and sound are shown and played, never recorded or
saved. VYRO's preferences hold the names and IDs of phones you've trusted. The helper log in
`~/Library/Logs/VYRO/` holds connection events and errors only.

**The one time VYRO uses the internet:** to control a phone, iOS needs Apple's developer support files
(the Developer Disk Image) mounted on it, as Xcode does. If they aren't there yet, VYRO:

1. Downloads the image from the [DeveloperDiskImage](https://github.com/doronz88/DeveloperDiskImage)
   repository on GitHub, and caches it in `~/.pymobiledevice3`.
2. Asks Apple's signing server to personalize it for your phone. Like Xcode, this sends Apple your
   phone's hardware identifiers. Your phone refuses any image Apple hasn't signed.

After that, VYRO only talks to your phone.

**Permissions:** Camera (macOS presents a cabled iPhone's screen as a camera) and Microphone (its
sound). VYRO uses them for nothing else.
