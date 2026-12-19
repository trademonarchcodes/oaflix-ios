#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
sips --setProperty format png -z 1024 1024 branding/oaflix-android-launcher.jpg --out Viewer/Assets.xcassets/AppIcon.appiconset/AppIcon.png
xcodegen generate
