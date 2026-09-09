#!/usr/bin/env bash
# Read-only bundle checks plus a helper smoke test in a temporary directory.
set -euo pipefail
APP_PATH="${1:-dist/Lumen.app}"
for executable in Lumen lumen-meta-bg lumen-thumb-bg lumen-image-bg; do
  test -x "$APP_PATH/Contents/MacOS/$executable"
done
test -d "$APP_PATH/Contents/Resources/Lumen_LumenKit.bundle"
/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP_PATH/Contents/Info.plist" >/dev/null
codesign --verify --deep --strict "$APP_PATH"
python3 - "$APP_PATH" <<'PY'
import json, pathlib, subprocess, sys, tempfile, struct, zlib
app = pathlib.Path(sys.argv[1]).resolve()
with tempfile.TemporaryDirectory(prefix='lumen-bundle-check-') as scratch:
    root = pathlib.Path(scratch)
    source, dest = root/'fixture.png', root/'decoded.png'
    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data))
    source.write_bytes(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', 1, 1, 8, 2, 0, 0, 0)) + chunk(b'IDAT', zlib.compress(b'\x00\xff\xff\xff')) + chunk(b'IEND', b''))
    result = subprocess.run([str(app/'Contents/MacOS/lumen-image-bg'), str(source), str(dest), '512'], capture_output=True, timeout=15, check=True)
    reply = json.loads(result.stdout)
    assert not reply.get('error'), reply
    assert reply['originalWidth'] == 1 and reply['originalHeight'] == 1
    assert dest.is_file() and dest.stat().st_size > 0
print('Bundle resources, signatures, and image helper verified.')
PY
if [[ "${2:-}" == "--distribution" ]]; then
  spctl -a -t exec "$APP_PATH"
  xcrun stapler validate "$APP_PATH"
fi
