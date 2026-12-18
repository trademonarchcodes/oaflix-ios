#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
sips --setProperty format png -z 1024 1024 Viewer/Assets.xcassets/Brand.imageset/brand.jpg --out Viewer/Assets.xcassets/AppIcon.appiconset/AppIcon.png
xcodegen generate
