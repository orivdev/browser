#!/usr/bin/env python3
"""The iPhone app and its AutoFill extension must each declare the APIs Apple wants a reason for, and no others.

Each bundle needs its own manifest for the code it contains, including the Swift packages linked into it.
Names and reasons: https://developer.apple.com/documentation/bundleresources/describing-use-of-required-reason-api
"""
import pathlib
import plistlib
import re
import sys

root = pathlib.Path(__file__).resolve().parent.parent
packages = "Packages/BrowserKit/Sources"
# The extension links BrowserCore too, for website names only. It calls none of its settings code.
bundles = {
    "iPhone app": ("Apps/Shared/Resources/PrivacyInfo.xcprivacy", ["Apps/iOS", "Apps/Shared", packages]),
    "AutoFill extension": ("Apps/AutoFill/PrivacyInfo.xcprivacy", [
        "Apps/AutoFill", "Apps/Shared/PasswordsLocation.swift", "Apps/Shared/Components/PasswordsRowLayout.swift",
        f"{packages}/OrivVault"]),
}
# What the code does, and the reason that covers it.
uses = [
    ("UserDefaults", "1C8F.1", "settings shared in the app group", r"UserDefaults\(suiteName: group\)"),
    ("UserDefaults", "CA92.1", "the app's own settings", r"UserDefaults\.standard|UserDefaults\(suiteName: (?!group\))|@AppStorage"),
    ("SystemBootTime", "35F9.1", "time between events", r"\bsystemUptime\b|\bmach_absolute_time\b"),
    ("FileTimestamp", "C617.1", "dates of the app's own files",
     r"\b(?:creationDate|modificationDate|fileModificationDate|contentModificationDate|creationDateKey|contentModificationDateKey)\b"
     r"|\b(?:f|l)?stat(?:at)?\(|\bf?getattrlist(?:at|bulk)?\("),
    ("DiskSpace", None, "free space", r"\bvolume(?:Available|Total)Capacity|\bsystem(?:Free)?Size\b|\bf?statv?fs\("),
    ("ActiveKeyboards", None, "the person's keyboards", r"\bactiveInputModes\b"),
]

failures = []
for bundle, (manifest, sources) in bundles.items():
    path = root / manifest
    if not path.exists():
        failures.append(f"{bundle}: {manifest} is missing.")
        continue
    privacy = plistlib.loads(path.read_bytes())
    declared = {(entry["NSPrivacyAccessedAPIType"].removeprefix("NSPrivacyAccessedAPICategory"), reason)
                for entry in privacy["NSPrivacyAccessedAPITypes"] for reason in entry["NSPrivacyAccessedAPITypeReasons"]}
    files = [file for source in sources
             for file in ([root / source] if source.endswith(".swift") else sorted((root / source).rglob("*.swift")))]
    needed = set()
    for category, reason, purpose, pattern in uses:
        found = next((file for file in files if re.search(pattern, file.read_text())), None)
        if not found:
            continue
        where = found.relative_to(root)
        if reason is None:
            failures.append(f"{bundle}: {where} reads {purpose}. Choose Apple's reason for {category} and add it here and to {manifest}.")
            continue
        needed.add((category, reason))
        if (category, reason) not in declared:
            failures.append(f"{bundle}: {manifest} lacks {reason} ({category}: {purpose}), used in {where}.")
    for category, reason in sorted(declared - needed):
        failures.append(f"{bundle}: {manifest} declares {reason} ({category}), which the code doesn't use.")
    if privacy["NSPrivacyTracking"] or privacy["NSPrivacyTrackingDomains"] or privacy["NSPrivacyCollectedDataTypes"]:
        failures.append(f"{bundle}: {manifest} must say that Oriv tracks nobody and collects nothing.")
if failures:
    sys.exit("\n".join(failures))
print("Privacy manifests: ok")
