#!/bin/bash
set -euo pipefail
task_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$task_root"
mkdir -p .build/AppIcon.iconset
export CLANG_MODULE_CACHE_PATH="$task_root/.build/ModuleCache"
swift scripts/create-icon.swift .build/AppIcon.png
python3 - <<'PY'
from pathlib import Path
import subprocess, struct
chunks=[]
for size, code in [(16,b'icp4'),(32,b'icp5'),(64,b'icp6'),(128,b'ic07'),(256,b'ic08'),(512,b'ic09'),(1024,b'ic10')]:
    path=Path(f'.build/AppIcon.iconset/icon_{size}.png')
    subprocess.run(['sips','-z',str(size),str(size),'.build/AppIcon.png','--out',str(path)],check=True,capture_output=True)
    data=path.read_bytes(); chunks.append(code+struct.pack('>I',len(data)+8)+data)
payload=b''.join(chunks)
Path('Resources/AppIcon.icns').write_bytes(b'icns'+struct.pack('>I',len(payload)+8)+payload)
PY
