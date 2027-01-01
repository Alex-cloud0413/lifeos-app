#!/usr/bin/env python3
"""Report dominant iPhone screen-margin colors using synthetic screenshots only."""
import json
from collections import Counter
from pathlib import Path
import sys
from PIL import Image

root = Path(__file__).resolve().parents[2] / "QA" / "AppleDesign"
measurements = {}
standard = ("Today", "Calendar", "Ledger", "Statistics", "ReviewEmpty", "Review")
errors = []


def measure(path):
    with Image.open(path) as image:
        width, height = image.size
        image = image.convert("RGB")
        # Avoid the top bars, swipe area and status indicators.
        points = [
            image.getpixel((x, int(y * height / 100)))
            for x in (width // 100, width - 1 - width // 100)
            for y in range(21, 85)
        ]
        rgb, count = Counter(points).most_common(1)[0]
    return {"rgb": "#%02X%02X%02X" % rgb, "votes": count, "samples": len(points)}


old_light = root.parent / "A01-iPhone"
if old_light.is_dir():
    measurements["before-light-A01"] = {
        file.stem.split("-")[-1]: measure(file)
        for file in sorted(old_light.glob("*.png"))
        if file.stem.split("-")[-1] in ("Today", "Calendar", "Ledger", "Stats", "Review")
    }

for folder in sorted(root.iterdir()):
    if not folder.is_dir() or not folder.name.startswith(("before-", "after-")):
        continue
    frames = {
        png.stem: measure(png)
        for png in sorted(folder.glob("*.png"))
        if not png.stem.startswith(("Unavailable-", "Disabled"))
    }
    if folder.name.startswith("after-"):
        expected = "#000000" if "-dark-" in folder.name else "#FFFFFF"
        errors += [
            f"{folder.name}/{name}"
            for name in standard
            if frames.get(name, {}).get("rgb") != expected
        ]
    measurements[folder.name] = frames
print(json.dumps(measurements, indent=2))
if errors:
    print("Review background checks for", errors, file=sys.stderr)
    sys.exit(1)
