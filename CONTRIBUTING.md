# Contributing

Thanks for helping. Bug reports, fixes and ideas are all welcome; for anything big, open an issue
first so we can agree on the approach.

## Layout

| Path | What |
|---|---|
| `App/` | Swift/AppKit app: window, USB capture (`main.swift`), input (`Control.swift`), Wi-Fi video (`Wireless.swift`), trusted devices (`Trust.swift`), setup sheets (`Setup.swift`), Android (`Android.swift`, `AndroidSound.swift`, `AndroidTools.swift`, `AndroidWiFi.swift`) |
| `Helper/vyro_helper.py` | Python helper the app runs for control, Wi-Fi video and sound |
| `Helper/tests/` | Unit tests for the helper's pure logic |
| `Resources/` | Info.plist, entitlements, icon, brand SVGs |
| `scripts/` | build, sign, disk image, icon, Python runtime and dependency tooling |

## Build and test

```bash
./scripts/build.sh
```

```bash
dist/VYRO.app/Contents/Resources/python/bin/python3 -I -B -m unittest discover -s Helper/tests
```

Set `VYRO_DEBUG=1` in the environment VYRO is launched from to log extra detail to
`~/Library/Logs/VYRO/helper.log`.

## Changing dependencies

1. Edit `requirements.txt`.
2. Install it into a copy of the bundled Python, run `pip freeze`, and regenerate the lock:
   `python3 scripts/lock-deps.py freeze.txt > requirements.lock`.
3. Regenerate `THIRD_PARTY_NOTICES.md` with `scripts/notices.py`, and check any new license is
   GPL-3.0-compatible.
4. Build: the import check fails if a package in `requirements-exclude.txt` is now needed.

## Rules of thumb

- Nothing new may reach the network, the phone or the disk without a note in SECURITY.md or PRIVACY.md.
- Keep the helper's commands validated in `validate()`, and add a test for each new one.
- No secrets in the repository. Signing credentials live only in GitHub Actions secrets.

## Releasing

1. Update `VERSION` and `CHANGELOG.md`.
2. Tag: `git tag v1.2.3 && git push origin v1.2.3`.
3. GitHub Actions builds both architectures and drafts the release. Check it, then publish.

By contributing you agree your work is licensed under the GPL-3.0-or-later.
