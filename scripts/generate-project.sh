#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
cp branding/oaflix-android-launcher.png Viewer/Assets.xcassets/AppIcon.appiconset/AppIcon.png
xcodegen generate
