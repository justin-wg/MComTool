#!/bin/bash
set -euo pipefail
task_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$task_root"
export CLANG_MODULE_CACHE_PATH="$task_root/.build/ModuleCache"
export SWIFTPM_MODULECACHE_OVERRIDE="$task_root/.build/ModuleCache"
swift test --disable-sandbox --cache-path "$task_root/.build/cache" --config-path "$task_root/.build/config" --security-path "$task_root/.build/security" --manifest-cache local "$@"
