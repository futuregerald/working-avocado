#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
ICON_DIR="$ROOT_DIR/assets/icon"
MASTER_PNG="$ICON_DIR/app_icon.png"

mkdir -p "$ICON_DIR"

if command -v swift >/dev/null 2>&1 && [[ -f "$ROOT_DIR/scripts/render_icon.swift" ]]; then
  swift "$ROOT_DIR/scripts/render_icon.swift" "$MASTER_PNG"
fi

if [[ ! -f "$MASTER_PNG" ]]; then
  echo "ERROR: Missing master icon at $MASTER_PNG" >&2
  exit 1
fi

if ! command -v sips >/dev/null 2>&1 || ! command -v iconutil >/dev/null 2>&1; then
  echo "ERROR: sips and iconutil are required to generate icon assets." >&2
  exit 1
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/wa-icon-build.XXXXXX")"
trap 'rm -rf "$TMP_DIR"' EXIT

ICONSET_DIR="$TMP_DIR/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"

AT_SIGN="@"
for sz in 16 32 128 256 512; do
  sz2=$((sz * 2))
  sips -z "$sz" "$sz" "$MASTER_PNG" --out "$ICONSET_DIR/icon_${sz}x${sz}.png" >/dev/null
  sips -z "$sz2" "$sz2" "$MASTER_PNG" --out "$ICONSET_DIR/icon_${sz}x${sz}${AT_SIGN}2x.png" >/dev/null
done

iconutil -c icns "$ICONSET_DIR" -o "$ICON_DIR/AppIcon.icns"
cp "$ICONSET_DIR/icon_128x128.png" "$ICON_DIR/app_icon_128.png"

ICO_DIR="$TMP_DIR/ico"
mkdir -p "$ICO_DIR"
for sz in 16 32 48 64 128 256; do
  sips -z "$sz" "$sz" "$MASTER_PNG" --out "$ICO_DIR/ico_${sz}.png" >/dev/null
done

/usr/bin/python3 - "$ICO_DIR" "$ICON_DIR/app_icon.ico" <<'PY'
import pathlib
import struct
import sys

ico_dir = pathlib.Path(sys.argv[1])
out_path = pathlib.Path(sys.argv[2])
sizes = [16, 32, 48, 64, 128, 256]

images = []
for sz in sizes:
    data = (ico_dir / f"ico_{sz}.png").read_bytes()
    images.append((sz, data))

header = struct.pack("<HHH", 0, 1, len(images))
entries = []
offset = 6 + 16 * len(images)
for sz, data in images:
    dim = 0 if sz >= 256 else sz
    entry = struct.pack("<BBBBHHII", dim, dim, 0, 0, 1, 32, len(data), offset)
    entries.append(entry)
    offset += len(data)

out_path.write_bytes(header + b"".join(entries) + b"".join(d for _, d in images))
PY

echo "Generated $ICON_DIR/AppIcon.icns, $ICON_DIR/app_icon.ico, and $ICON_DIR/app_icon_128.png"
