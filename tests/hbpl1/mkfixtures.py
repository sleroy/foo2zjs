#!/usr/bin/env python3
"""Generate deterministic PNM/PAM fixtures for foo2hbpl1 tests.

Usage: mkfixtures.py OUTDIR
"""
import os
import sys

W, H = 256, 96


def pattern(x, y, c=0):
    # Deterministic content: text-like bars plus a gradient block,
    # with blank rows/columns so every encoder path is exercised.
    if y < 10 or y > H - 10 or x < 12 or x > W - 12:
        return 0
    if (y // 6) % 2 == 0 and (x // 9) % 3:
        return 255
    if 40 <= y < 70:
        return (x * 3 + y * 7 + c * 50) & 0xFF
    return 0


def write(path, data):
    with open(path, "wb") as f:
        f.write(data)


def main(out):
    os.makedirs(out, exist_ok=True)

    # P4 bilevel (1 = black)
    rows = bytearray()
    for y in range(H):
        for xb in range(0, W, 8):
            b = 0
            for k in range(8):
                b = (b << 1) | (1 if pattern(xb + k, y) > 127 else 0)
            rows.append(b)
    write(f"{out}/mono.pbm", b"P4\n# fixture\n%d %d\n" % (W, H) + rows)

    # P5 8-bit gray (0 = black)
    g = bytes(255 - pattern(x, y) for y in range(H) for x in range(W))
    write(f"{out}/gray.pgm", b"P5\n%d %d\n255\n" % (W, H) + g)

    # P6 24-bit RGB
    rgb = bytearray()
    for y in range(H):
        for x in range(W):
            rgb += bytes(255 - pattern(x, y, c) for c in range(3))
    write(f"{out}/rgb.ppm", b"P6\n%d %d\n255\n" % (W, H) + rgb)

    # P7 CMYK
    cmyk = bytearray()
    for y in range(H):
        for x in range(W):
            cmyk += bytes(pattern(x, y, c) for c in range(4))
    hdr = (b"P7\nWIDTH %d\nHEIGHT %d\nDEPTH 4\nMAXVAL 255\n"
           b"TUPLTYPE CMYK\nENDHDR\n" % (W, H))
    write(f"{out}/cmyk.pam", hdr + cmyk)

    # Full-bleed A4-width strip: ink up to the bottom-right corner.  The
    # encoder's run search used to read ~16 k pixels past the page end
    # (out of the blank-row buffer): silent on glibc, SIGSEGV on Android.
    BW, BH, S = 4961, 1200, 600
    with open(f"{out}/bleed.pam", "wb") as f:
        f.write(b"P7\nWIDTH %d\nHEIGHT %d\nDEPTH 4\nMAXVAL 255\n"
                b"TUPLTYPE CMYK\nENDHDR\n" % (BW, BH))
        red, blue, white = bytes([0, 255, 255, 0]), bytes([255, 255, 0, 0]), bytes(4)
        top = red * S + white * (BW - S)
        bottom = white * (BW - S) + blue * S
        for y in range(BH):
            f.write(top if y < S else bottom)
    with open(f"{out}/bleed.pgm", "wb") as f:
        f.write(b"P5\n%d %d\n255\n" % (BW, BH))
        top = b"\x40" * S + b"\xff" * (BW - S)
        bottom = b"\xff" * (BW - S) + b"\x00" * S
        for y in range(BH):
            f.write(top if y < S else bottom)

    # Malformed inputs
    write(f"{out}/huge.pgm", b"P5\n100000 100000\n255\n" + g[:100])
    write(f"{out}/eof-in-comment.pgm", b"P5\n# comment with no newline")
    write(f"{out}/truncated.pgm", b"P5\n%d %d\n255\n" % (W, H) + g[:100])


if __name__ == "__main__":
    main(sys.argv[1])
