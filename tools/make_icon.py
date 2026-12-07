#!/usr/bin/env python3
"""Draw the app icon with nothing but the standard library.

Renders a rounded-square calendar glyph at 2048px, downsamples for clean edges,
writes a PNG by hand (zlib + struct), then builds a .icns with sips + iconutil.
"""

from __future__ import annotations

import struct
import subprocess
import sys
import zlib
from pathlib import Path

SIZE = 1024
SS = 2  # supersampling factor
W = SIZE * SS

BG_TOP = (53, 105, 90)
BG_BOTTOM = (32, 74, 61)
PAPER = (247, 243, 234)
HEADER = (201, 96, 63)
DOT = (47, 93, 80)
RULE = (203, 195, 178)


def in_round_rect(x: float, y: float, x0: float, y0: float, x1: float, y1: float, r: float) -> bool:
    if x < x0 or x > x1 or y < y0 or y > y1:
        return False
    cx = min(max(x, x0 + r), x1 - r)
    cy = min(max(y, y0 + r), y1 - r)
    dx = x - cx
    dy = y - cy
    return dx * dx + dy * dy <= r * r


def scale(value: float) -> float:
    return value * SS


def blend(dst, index: int, color, alpha: float) -> None:
    if alpha <= 0:
        return
    if alpha > 1:
        alpha = 1.0
    r, g, b = color
    dr, dg, db = dst[index], dst[index + 1], dst[index + 2]
    dst[index] = int(dr + (r - dr) * alpha)
    dst[index + 1] = int(dg + (g - dg) * alpha)
    dst[index + 2] = int(db + (b - db) * alpha)
    dst[index + 3] = max(dst[index + 3], int(255 * alpha))


def render() -> bytearray:
    buffer = bytearray(W * W * 4)

    # Rounded square background with a vertical gradient.
    x0, y0, x1, y1, radius = scale(62), scale(62), scale(962), scale(962), scale(200)
    for y in range(int(y0), int(y1) + 1):
        t = (y - y0) / max(1.0, (y1 - y0))
        color = tuple(int(BG_TOP[i] + (BG_BOTTOM[i] - BG_TOP[i]) * t) for i in range(3))
        for x in range(int(x0), int(x1) + 1):
            if in_round_rect(x, y, x0, y0, x1, y1, radius):
                blend(buffer, (y * W + x) * 4, color, 1.0)

    # Paper body.
    px0, py0, px1, py1, pr = scale(292), scale(250), scale(732), scale(800), scale(48)
    for y in range(int(py0), int(py1) + 1):
        for x in range(int(px0), int(px1) + 1):
            if in_round_rect(x, y, px0, py0, px1, py1, pr):
                blend(buffer, (y * W + x) * 4, PAPER, 1.0)

    # Header band, clipped to the paper's rounded top.
    hx0, hy0, hx1, hy1 = px0, py0, px1, scale(352)
    for y in range(int(hy0), int(hy1) + 1):
        for x in range(int(hx0), int(hx1) + 1):
            if in_round_rect(x, y, px0, py0, px1, py1, pr):
                blend(buffer, (y * W + x) * 4, HEADER, 1.0)

    # Two binding tabs above the paper.
    for tab_x in (scale(380), scale(644)):
        tx0, ty0, tx1, ty1, tr = tab_x - scale(26), scale(212), tab_x + scale(26), scale(286), scale(26)
        for y in range(int(ty0), int(ty1) + 1):
            for x in range(int(tx0), int(tx1) + 1):
                if in_round_rect(x, y, tx0, ty0, tx1, ty1, tr):
                    blend(buffer, (y * W + x) * 4, PAPER, 1.0)

    # Text rules.
    for rule_y in (scale(560), scale(646)):
        rx0, ry0, rx1, ry1, rr = scale(360), rule_y, scale(600), rule_y + scale(18), scale(9)
        for y in range(int(ry0), int(ry1) + 1):
            for x in range(int(rx0), int(rx1) + 1):
                if in_round_rect(x, y, rx0, ry0, rx1, ry1, rr):
                    blend(buffer, (y * W + x) * 4, RULE, 1.0)

    # Accent dot marking "today".
    cx, cy, radius_dot = scale(636), scale(560), scale(40)
    for y in range(int(cy - radius_dot), int(cy + radius_dot) + 1):
        for x in range(int(cx - radius_dot), int(cx + radius_dot) + 1):
            dx, dy = x - cx, y - cy
            if dx * dx + dy * dy <= radius_dot * radius_dot:
                blend(buffer, (y * W + x) * 4, DOT, 1.0)

    return buffer


def downsample(buffer: bytearray) -> bytearray:
    out = bytearray(SIZE * SIZE * 4)
    for y in range(SIZE):
        for x in range(SIZE):
            r = g = b = a = 0
            for dy in range(SS):
                row = ((y * SS + dy) * W + x * SS) * 4
                for dx in range(SS):
                    index = row + dx * 4
                    r += buffer[index]
                    g += buffer[index + 1]
                    b += buffer[index + 2]
                    a += buffer[index + 3]
            count = SS * SS
            target = (y * SIZE + x) * 4
            out[target] = r // count
            out[target + 1] = g // count
            out[target + 2] = b // count
            out[target + 3] = a // count
    return out


def write_png(path: Path, width: int, height: int, rgba: bytearray) -> None:
    raw = b"".join(
        b"\x00" + bytes(rgba[y * width * 4 : (y + 1) * width * 4]) for y in range(height)
    )

    def chunk(tag: bytes, data: bytes) -> bytes:
        return (
            struct.pack(">I", len(data))
            + tag
            + data
            + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
        )

    png = b"\x89PNG\r\n\x1a\n"
    png += chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 6, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(raw, 9))
    png += chunk(b"IEND", b"")
    path.write_bytes(png)


def main() -> int:
    root = Path(__file__).resolve().parent.parent
    assets = root / "assets"
    assets.mkdir(exist_ok=True)

    master = assets / "icon.png"
    write_png(master, SIZE, SIZE, downsample(render()))
    print("wrote {}".format(master))

    iconset = assets / "AppIcon.iconset"
    if iconset.exists():
        subprocess.run(["rm", "-rf", str(iconset)])
    iconset.mkdir()

    for size in (16, 32, 128, 256, 512):
        for factor, suffix in ((1, ""), (2, "@2x")):
            pixels = size * factor
            out = iconset / "icon_{}x{}{}.png".format(size, size, suffix)
            subprocess.run(
                ["sips", "-z", str(pixels), str(pixels), str(master), "--out", str(out)],
                capture_output=True,
            )

    result = subprocess.run(
        ["iconutil", "-c", "icns", str(iconset), "-o", str(assets / "AppIcon.icns")],
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        print("iconutil failed: {}".format(result.stderr), file=sys.stderr)
        return 1
    print("wrote {}".format(assets / "AppIcon.icns"))
    return 0


if __name__ == "__main__":
    sys.exit(main())
