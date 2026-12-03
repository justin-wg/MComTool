#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/build-app.sh release
app="dist/MComTool.app"
codesign --verify --strict --deep "$app"
arch="$(lipo -archs "$app/Contents/MacOS/MComTool")"
archive="dist/MComTool-macOS-$arch.zip"
temp="$(mktemp -d dist/.package.XXXXXX)"
trap 'rmdir "$temp" 2>/dev/null || true' EXIT
ditto -c -k --sequesterRsrc --keepParent "$app" "$temp/release.zip"
unzip -tq "$temp/release.zip"
mv "$temp/release.zip" "$archive"
shasum -a 256 "$archive"
