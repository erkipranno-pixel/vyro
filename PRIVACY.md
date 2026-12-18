# Privacy

VYRO has no accounts, analytics, crash reporting or ads, and no servers of its own.

**What stays on your Mac:** the phone's picture and sound are shown and played, never recorded or
saved. VYRO's preferences hold the names and IDs of phones you've trusted. The helper log in
`~/Library/Logs/VYRO/` holds connection events and errors only.

**When VYRO uses the internet for an iPhone:** to control a phone, iOS needs Apple's developer support files
(the Developer Disk Image) mounted on it, as Xcode does. If they aren't there yet, VYRO:

1. Downloads the image from the [DeveloperDiskImage](https://github.com/doronz88/DeveloperDiskImage)
   repository on GitHub, and caches it in `~/.pymobiledevice3`.
2. Asks Apple's signing server to personalize it for your phone. Like Xcode, this sends Apple your
   phone's hardware identifiers. Your phone refuses any image Apple hasn't signed.

**For an Android phone:** if you choose to use one and accept Google's licence, VYRO downloads the `adb` tool from
`dl.google.com`, once. Google sees an ordinary download, with your IP address. VYRO sends nothing about you or your
phone. `adb` keeps a key in `~/.android`, so the phone can recognise this Mac.

If you set up Wi-Fi for an Android phone, VYRO looks for it on your local network. It keeps the phone's name, serial
number and a random secret in a file only you can read, and the same secret on the phone, to recognise it. Forgetting
the phone deletes them from this Mac.

After that, VYRO only talks to your phone. It doesn't read an Android phone's clipboard.

**Permissions:** Camera (macOS presents a cabled iPhone's screen as a camera) and Microphone (its
sound). VYRO uses them for nothing else.
