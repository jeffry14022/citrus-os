#!/usr/bin/env python3
"""Ubah screenshot PPM (QEMU `screendump`) menjadi PNG.

QEMU selalu bisa menulis PPM tanpa pustaka tambahan; PNG dipakai supaya hasilnya
bisa dilihat langsung (GitHub, editor, `read` di agen). Tanpa dependensi luar:
PNG ditulis dengan zlib standar Python.

  python3 scripts/ppm2png.py build/vm/shots/*.ppm      # .ppm -> .png
  python3 scripts/ppm2png.py --scale 2 out.ppm         # perkecil 2x
"""
import sys
import zlib
import struct
import os


def read_ppm(path):
    with open(path, "rb") as f:
        data = f.read()
    if not data.startswith(b"P6"):
        raise SystemExit(f"{path}: bukan PPM P6")
    # Header: P6 <lebar> <tinggi> <maxval>\n (dipisah spasi/komentar)
    fields, i = [], 2
    while len(fields) < 3:
        while i < len(data) and data[i:i + 1].isspace():
            i += 1
        if data[i:i + 1] == b"#":
            while i < len(data) and data[i:i + 1] != b"\n":
                i += 1
            continue
        j = i
        while j < len(data) and not data[j:j + 1].isspace():
            j += 1
        fields.append(int(data[i:j]))
        i = j
    i += 1  # satu whitespace setelah maxval
    w, h, _ = fields
    return w, h, data[i:i + w * h * 3]


def write_png(path, w, h, rgb, scale=1):
    if scale > 1:
        nw, nh = w // scale, h // scale
        out = bytearray(nw * nh * 3)
        n = scale * scale
        for y in range(nh):
            for x in range(nw):
                r = g = b = 0
                for dy in range(scale):
                    row = ((y * scale + dy) * w + x * scale) * 3
                    for dx in range(scale):
                        o = row + dx * 3
                        r += rgb[o]
                        g += rgb[o + 1]
                        b += rgb[o + 2]
                o = (y * nw + x) * 3
                out[o] = r // n
                out[o + 1] = g // n
                out[o + 2] = b // n
        w, h, rgb = nw, nh, bytes(out)

    raw = bytearray()
    stride = w * 3
    for y in range(h):
        raw.append(0)  # filter none
        raw += rgb[y * stride:(y + 1) * stride]

    def chunk(tag, payload):
        return (struct.pack(">I", len(payload)) + tag + payload +
                struct.pack(">I", zlib.crc32(tag + payload) & 0xffffffff))

    png = b"\x89PNG\r\n\x1a\n"
    png += chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0))
    png += chunk(b"IDAT", zlib.compress(bytes(raw), 9))
    png += chunk(b"IEND", b"")
    with open(path, "wb") as f:
        f.write(png)


def main(argv):
    scale = 1
    files = []
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--scale":
            scale = int(argv[i + 1])
            i += 2
            continue
        files.append(a)
        i += 1
    if not files:
        raise SystemExit(__doc__)
    for p in files:
        w, h, rgb = read_ppm(p)
        out = os.path.splitext(p)[0] + ".png"
        write_png(out, w, h, rgb, scale)
        print(f"{p} ({w}x{h}) -> {out}")


if __name__ == "__main__":
    main(sys.argv[1:])
