#!/usr/bin/env python3
"""
Package the extension into dist/chrome/ and dist/firefox/ with generated PNG icons.
Zero external dependencies (Python 3 stdlib only).
"""

import os
import shutil
import struct
import zlib

ROOT_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
EXT_SRC = os.path.join(ROOT_DIR, "extension")
DIST_DIR = os.path.join(ROOT_DIR, "dist")


def make_png(size: int) -> bytes:
    """Generate a clean circular blue-gradient shield icon PNG of size x size."""
    raw = bytearray()
    cx = cy = (size - 1) / 2.0
    r_outer = size * 0.46
    r_inner = size * 0.24

    for y in range(size):
        raw.append(0)  # PNG filter type 0 (None)
        for x in range(size):
            dx = x - cx
            dy = y - cy
            dist = (dx * dx + dy * dy) ** 0.5
            if dist <= r_outer:
                # Smooth dark-blue to bright-blue gradient with white inner ring
                t = y / max(size - 1, 1)
                if r_inner * 0.72 <= dist <= r_inner:
                    r, g, b, a = 248, 250, 252, 255
                else:
                    r = int(37 + 22 * (1 - t))
                    g = int(99 + 31 * (1 - t))
                    b = int(235 + 11 * (1 - t))
                    a = 255
            else:
                r, g, b, a = 0, 0, 0, 0
            raw.extend((r, g, b, a))

    def chunk(tag: bytes, data: bytes) -> bytes:
        crc = zlib.crc32(tag + data) & 0xFFFFFFFF
        return struct.pack("!I", len(data)) + tag + data + struct.pack("!I", crc)

    ihdr = struct.pack("!IIBBBBB", size, size, 8, 6, 0, 0, 0)
    idat = zlib.compress(bytes(raw), level=9)
    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", ihdr) + chunk(b"IDAT", idat) + chunk(b"IEND", b"")


def build_target(target: str) -> None:
    out_dir = os.path.join(DIST_DIR, target)
    if os.path.exists(out_dir):
        shutil.rmtree(out_dir)
    os.makedirs(os.path.join(out_dir, "icons"), exist_ok=True)

    for fname in ("background.js", "popup.html", "popup.css", "popup.js"):
        shutil.copy2(os.path.join(EXT_SRC, fname), os.path.join(out_dir, fname))

    shutil.copy2(
        os.path.join(EXT_SRC, f"manifest.{target}.json"),
        os.path.join(out_dir, "manifest.json"),
    )

    for size in (16, 48, 128):
        with open(os.path.join(out_dir, "icons", f"icon{size}.png"), "wb") as f:
            f.write(make_png(size))

    print(f"Built {target} extension -> {out_dir}")


def main() -> int:
    build_target("chrome")
    build_target("firefox")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
