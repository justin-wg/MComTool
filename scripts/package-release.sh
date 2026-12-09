#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
./scripts/build-app.sh release
app="dist/MComTool.app"
codesign --verify --strict --deep "$app"
arch="$(lipo -archs "$app/Contents/MacOS/MComTool")"
image="dist/MComTool-macOS-$arch.dmg"
temp="$(mktemp -d "$PWD/dist/.package.XXXXXX")"
mount="$temp/mount"
mounted=false
cleanup() {
  if $mounted; then
    hdiutil detach "$mount" || return 1
  fi
  rm -rf "$temp"
}
trap cleanup EXIT

mkdir "$temp/root" "$mount"
ditto "$app" "$temp/root/MComTool.app"
ln -s /Applications "$temp/root/Applications"
hdiutil create -volname MComTool -fs HFS+ -format UDZO -srcfolder "$temp/root" "$temp/release.dmg"
hdiutil verify "$temp/release.dmg"
hdiutil attach -readonly -nobrowse -mountpoint "$mount" "$temp/release.dmg"
mounted=true
test "$(readlink "$mount/Applications")" = /Applications
codesign --verify --strict --deep "$mount/MComTool.app"
cmp "$app/Contents/MacOS/MComTool" "$mount/MComTool.app/Contents/MacOS/MComTool"
cmp "$app/Contents/Info.plist" "$mount/MComTool.app/Contents/Info.plist"
hdiutil detach "$mount"
mounted=false
mv "$temp/release.dmg" "$image"
shasum -a 256 "$image"
