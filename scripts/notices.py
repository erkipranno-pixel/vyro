"""Writes THIRD_PARTY_NOTICES.md from the packages installed in a Python environment.

    path/to/python3 -I scripts/notices.py > THIRD_PARTY_NOTICES.md
"""
from importlib import metadata


def license_of(dist):
    meta = dist.metadata
    value = meta.get("License-Expression") or ""
    if not value:
        text = (meta.get("License") or "").strip()
        value = text if text and text != "UNKNOWN" and len(text) < 60 and "\n" not in text else ""
    if not value:
        classifiers = [c.split(" :: ")[-1] for c in meta.get_all("Classifier") or [] if c.startswith("License ::")]
        value = ", ".join(c for c in classifiers if c != "OSI Approved")
    if not value or value == "UNKNOWN":
        value = detect(dist) or "see the package's license file"
    return value


SIGNATURES = [("GNU GENERAL PUBLIC LICENSE", "Version 3", "GPL-3.0"), ("GNU LESSER GENERAL", "Version 3", "LGPL-3.0"),
              ("Apache License", "Version 2.0", "Apache-2.0"), ("Permission is hereby granted, free of charge", "", "MIT"),
              ("Redistribution and use in source and binary forms", "Neither the name", "BSD-3-Clause"),
              ("Redistribution and use in source and binary forms", "", "BSD-2-Clause"),
              ("Permission to use, copy, modify, and/or distribute", "", "ISC"),
              ("Mozilla Public License", "2.0", "MPL-2.0")]


def detect(dist):
    """Names the license from the text of the package's license file."""
    for file in dist.files or []:
        if "licen" in file.name.lower() or "copying" in file.name.lower():
            try:
                text = file.read_text()
            except (OSError, UnicodeDecodeError):
                continue
            for first, second, name in SIGNATURES:
                if first in text and second in text:
                    return name
    return ""


print("# Third-party notices\n")
print("VYRO itself is free software under the GNU General Public License v3 or later (see LICENSE).\n")
print("The app bundles the components below. Each package's full license text ships inside the app,")
print("in `Contents/Resources/python/lib/python3.12/site-packages/<package>.dist-info/`.\n")
print("| Component | Version | License |\n|---|---|---|")
print("| CPython (via python-build-standalone) | 3.12.16 | PSF-2.0, plus the licenses of its bundled libraries (OpenSSL, SQLite, libffi, …) |")
print("| scrcpy server (runs on the Android phone) | 5.1 | Apache-2.0, text in `Contents/Resources/android/LICENSE.txt` |")
rows = {}
for dist in metadata.distributions():
    name = dist.metadata["Name"]
    if name.lower() in ("pip",):
        continue
    rows[name.lower()] = f"| {name} | {dist.version} | {license_of(dist).replace('|', '/')} |"
for key in sorted(rows):
    print(rows[key])
print("\nIntel builds use cryptography 48.0.1 (Apache-2.0 OR BSD-3-Clause), the last release with Intel Mac support.")
