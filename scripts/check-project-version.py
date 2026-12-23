#!/usr/bin/env python3
"""The Xcode project is generated from project.yml. Both must carry the same single version and build."""
import pathlib
import re
import sys

root = pathlib.Path(__file__).resolve().parent.parent
spec = (root / "project.yml").read_text()
project = (root / "PersonalBrowser.xcodeproj/project.pbxproj").read_text()

failed = False
for key in ("MARKETING_VERSION", "CURRENT_PROJECT_VERSION"):
    wanted = set(re.findall(rf"^\s*{key}: '?([\d.]+)'?\s*$", spec, re.M))
    built = set(re.findall(rf"^\s*{key} = ([\d.]+);$", project, re.M))
    if len(wanted) != 1 or built != wanted:
        failed = True
        print(f"{key}: project.yml has {sorted(wanted)}, the Xcode project has {sorted(built)}.", file=sys.stderr)
if failed:
    sys.exit("Run `xcodegen generate` and commit the project.")
print("Project version: ok")
