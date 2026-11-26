#!/usr/bin/env python3
"""Generate the extension icons: a blue rounded square with two white arrows."""

import math
import os
import struct
import zlib

BLUE = (47, 107, 255, 255)
WHITE = (255, 255, 255, 255)
CLEAR = (0, 0, 0, 0)


def chunk(tag, data):
    return (
        struct.pack(">I", len(data))
        + tag
        + data
        + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)
    )


def write_png(path, size, pixels):
    raw = b"".join(b"\x00" + b"".join(bytes(p) for p in row) for row in pixels)
    blob = b"\x89PNG\r\n\x1a\n"
    blob += chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0))
    blob += chunk(b"IDAT", zlib.compress(raw, 9))
    blob += chunk(b"IEND", b"")
    with open(path, "wb") as handle:
        handle.write(blob)


def in_rounded(x, y, size, radius):
    if x < 0 or y < 0 or x >= size or y >= size:
        return False
    cx = min(max(x, radius), size - radius)
    cy = min(max(y, radius), size - radius)
    return (x - cx) ** 2 + (y - cy) ** 2 <= radius * radius


def in_triangle(px, py, a, b, c):
    def sign(p1, p2, p3):
        return (p1[0] - p3[0]) * (p2[1] - p3[1]) - (p2[0] - p3[0]) * (p1[1] - p3[1])

    d1 = sign((px, py), a, b)
    d2 = sign((px, py), b, c)
    d3 = sign((px, py), c, a)
    has_neg = d1 < 0 or d2 < 0 or d3 < 0
    has_pos = d1 > 0 or d2 > 0 or d3 > 0
    return not (has_neg and has_pos)


def draw(size):
    radius = size * 0.22
    pixels = []
    for y in range(size):
        row = []
        for x in range(size):
            px, py = x + 0.5, y + 0.5
            if not in_rounded(px, py, size, radius):
                row.append(CLEAR)
                continue

            arrow = False
            # Top arrow, pointing right.
            if size * 0.20 <= px <= size * 0.62 and size * 0.33 <= py <= size * 0.43:
                arrow = True
            if in_triangle(
                px, py,
                (size * 0.58, size * 0.25),
                (size * 0.82, size * 0.38),
                (size * 0.58, size * 0.51),
            ):
                arrow = True
            # Bottom arrow, pointing left.
            if size * 0.38 <= px <= size * 0.80 and size * 0.57 <= py <= size * 0.67:
                arrow = True
            if in_triangle(
                px, py,
                (size * 0.42, size * 0.49),
                (size * 0.18, size * 0.62),
                (size * 0.42, size * 0.75),
            ):
                arrow = True

            row.append(WHITE if arrow else BLUE)
        pixels.append(row)
    return pixels


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    icons = os.path.join(here, "..", "extension", "icons")
    os.makedirs(icons, exist_ok=True)
    write_png(os.path.join(icons, "icon128.png"), 128, draw(128))
    print("wrote", os.path.join(icons, "icon128.png"))


if __name__ == "__main__":
    import sys

    if "--app" in sys.argv:
        output = sys.argv[sys.argv.index("--app") + 1]
        write_png(output, 1024, draw(1024))
        print("wrote", output)
    else:
        main()
