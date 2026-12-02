#!/bin/bash
set -euo pipefail
task_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$task_root"
export CLANG_MODULE_CACHE_PATH="$task_root/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$task_root/.build/ModuleCache"
task_flags=(--disable-sandbox --cache-path "$task_root/.build/cache" --config-path "$task_root/.build/config" --security-path "$task_root/.build/security" --manifest-cache local)
task_configuration="${1:-release}"
swift build "${task_flags[@]}" -c "$task_configuration"
task_bin="$(swift build "${task_flags[@]}" -c "$task_configuration" --show-bin-path)"
task_app="$task_root/dist/MComTool.app"
mkdir -p "$task_app/Contents/MacOS" "$task_app/Contents/Resources"
cp "$task_bin/MComTool" "$task_app/Contents/MacOS/MComTool.new"
mv "$task_app/Contents/MacOS/MComTool.new" "$task_app/Contents/MacOS/MComTool"
cp Resources/Info.plist "$task_app/Contents/Info.plist"
if [ -f Resources/AppIcon.icns ]; then cp Resources/AppIcon.icns "$task_app/Contents/Resources/AppIcon.icns"; fi
cp -R Resources/*.lproj "$task_app/Contents/Resources/"
codesign --force --sign - "$task_app"
printf 'Built %s\n' "$task_app"
