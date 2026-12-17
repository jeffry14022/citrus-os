#!/usr/bin/env python3
"""Kembalikan Android sparse image menjadi file raw (bisa sparse/hole).

Dipakai container QEMU untuk me-mount ext4 `system` sebelum dimasukkan ke
metadata LP `super`. Chunk don't-care tidak ditulis (file tetap berlubang),
jadi file raw 3,36 GB hanya memakan ruang sebesar data aslinya.
"""
import os
import struct
import sys

SPARSE_MAGIC = 0xED26FF3A
RAW = 0xCAC1
FILL = 0xCAC2
DONT_CARE = 0xCAC3
CRC32 = 0xCAC4


def main():
    if len(sys.argv) != 3:
        raise SystemExit(f"pakai: {sys.argv[0]} SRC.sparse.img DST.raw")
    src_path, dst_path = sys.argv[1], sys.argv[2]
    with open(src_path, "rb") as src, open(dst_path, "w+b") as dst:
        hdr = src.read(28)
        if len(hdr) != 28:
            raise SystemExit("header sparse tidak lengkap")
        (magic, major, minor, fhsz, chsz, blk_sz, total_blks,
         total_chunks, _) = struct.unpack("<IHHHHIIII", hdr)
        if magic != SPARSE_MAGIC or fhsz != 28 or chsz != 12:
            raise SystemExit(f"bukan sparse valid (magic {magic:#x})")
        dst.truncate(total_blks * blk_sz)
        pos = 0
        for _ in range(total_chunks):
            ch = src.read(12)
            if len(ch) != 12:
                raise SystemExit("header chunk terpotong")
            typ, _res, blocks, total_sz = struct.unpack("<HHII", ch)
            data_len = total_sz - 12
            n = blocks * blk_sz
            if typ == RAW:
                data = src.read(data_len)
                if len(data) != data_len:
                    raise SystemExit("data raw terpotong")
                dst.seek(pos)
                dst.write(data)
                pos += n
            elif typ == FILL:
                pat = src.read(data_len)
                if len(pat) != 4:
                    raise SystemExit("payload fill bukan 4 byte")
                if pat != b"\0\0\0\0":
                    dst.seek(pos)
                    dst.write(pat * (n // 4))
                pos += n
            elif typ == DONT_CARE:
                pos += n
            elif typ == CRC32:
                src.read(data_len)
            else:
                raise SystemExit(f"tipe chunk tak dikenal: {typ:#x}")
        dst.flush()
        os.fsync(dst.fileno())
    print(f"{dst_path}: {total_blks * blk_sz:,} byte (raw, sparse di disk)")


if __name__ == "__main__":
    main()
