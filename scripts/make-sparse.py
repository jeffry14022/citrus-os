#!/usr/bin/env python3
"""Konversi image raw (ext4) ke Android sparse image untuk `fastboot flash`.

Format: sparse_header 28 byte + chunk_header 12 byte per chunk.
  raw (0xCAC1), fill (0xCAC2), don't-care (0xCAC3).

Dipakai untuk image `system` (3,36 GB) supaya kecil saat dikirim ke HP/QEMU
dan supaya fastboot tidak perlu membaca image mentah >2 GB (penyebab
"Failed reading from ..." di platform-tools baru).
"""
import os
import struct
import sys

BLK = 4096
CHUNK_BLKS = 512  # 2 MiB per chunk
RAW = 0xCAC1
FILL = 0xCAC2
DONT_CARE = 0xCAC3


def main():
    if len(sys.argv) != 3:
        raise SystemExit(f"pakai: {sys.argv[0]} SRC.img DST.sparse.img")
    src, dst = sys.argv[1], sys.argv[2]
    size = os.path.getsize(src)
    if size % BLK:
        raise SystemExit(f"ukuran bukan kelipatan {BLK}: {size}")
    total_blks = size // BLK
    chunk_bytes = CHUNK_BLKS * BLK
    zero = bytes(chunk_bytes)
    chunks = []  # (type, blocks, payload bytes)

    with open(src, "rb") as f:
        while True:
            data = f.read(chunk_bytes)
            if not data:
                break
            if len(data) % BLK:
                data += b"\0" * (BLK - len(data) % BLK)
            blocks = len(data) // BLK
            if data == zero[:len(data)]:
                chunks.append((DONT_CARE, blocks, b""))
                continue
            p = data[:4]
            if data == p * (len(data) // 4):
                chunks.append((FILL, blocks, p))
                continue
            chunks.append((RAW, blocks, data))

    with open(dst, "wb") as out:
        out.write(struct.pack("<IHHHHIIII", 0xED26FF3A, 1, 0, 28, 12, BLK,
                              total_blks, len(chunks), 0))
        for typ, blocks, payload in chunks:
            if typ == DONT_CARE:
                out.write(struct.pack("<HHII", typ, 0, blocks, 12))
            elif typ == FILL:
                out.write(struct.pack("<HHII", typ, 0, blocks, 16))
                out.write(payload)
            else:
                out.write(struct.pack("<HHII", typ, 0, blocks, 12 + len(payload)))
                out.write(payload)
    print(f"{dst}: {os.path.getsize(dst):,} byte, {len(chunks)} chunk "
          f"({sum(1 for c in chunks if c[0] == RAW)} raw, "
          f"{sum(1 for c in chunks if c[0] == FILL)} fill, "
          f"{sum(1 for c in chunks if c[0] == DONT_CARE)} don't-care)")


if __name__ == "__main__":
    main()
