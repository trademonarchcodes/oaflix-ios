#!/usr/bin/env python3
"""Install the approved Manifest M artwork as the native app launcher icon.

The source image is fetched unchanged from the canonical master asset. Only the
outer black canvas is center-cropped to a square; the M artwork is not redrawn.
"""
from pathlib import Path
from urllib.request import urlopen
from io import BytesIO
import sys
from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
SOURCE = "https://raw.githubusercontent.com/trademonarchcodes/oaflix-android/main/branding/manifest-master-icon.png"

def main():
    if len(sys.argv) != 2 or sys.argv[1] not in {"android", "ios"}:
        raise SystemExit("Usage: apply_manifest_icon.py android|ios")
    with urlopen(SOURCE, timeout=30) as response:
        data = response.read()
    image = Image.open(BytesIO(data)).convert("RGB")
    width, height = image.size
    side = min(width, height)
    left = (width - side) // 2
    top = (height - side) // 2
    image = image.crop((left, top, left + side, top + side)).resize((1024, 1024), Image.Resampling.LANCZOS)
    if sys.argv[1] == "android":
        output = ROOT / "android/app/src/main/res/drawable-nodpi/manifest_launcher_foreground.png"
    else:
        if (ROOT / "Viewer/Assets.xcassets/AppIcon.appiconset").is_dir():
            output = ROOT / "Viewer/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
        else:
            output = ROOT / "App/Assets.xcassets/AppIcon.appiconset/AppIcon.png"
    output.parent.mkdir(parents=True, exist_ok=True)
    image.save(output, format="PNG", optimize=True)
    print(f"Installed canonical Manifest M icon: {output} ({width}x{height} source; square crop)")

if __name__ == "__main__":
    main()
