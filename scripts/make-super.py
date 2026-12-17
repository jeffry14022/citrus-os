#!/usr/bin/env python3
"""Bangun metadata LP (Android dynamic partitions) untuk super Poco M3.

Layout logical mengikuti `dynamic_partitions_op_list` ROM resmi
V14.0.2.0.SJFMIXM (citrus, A-only):

    system      3.613.609.984 byte   <- rootfs Citrus (ext4) di-flash ke sini
    vendor      1.226.702.848 byte
    product     1.538.150.400 byte
    system_ext    578.486.272 byte

Metadata ditulis dengan format LpMetadata v10.2 (sama seperti Android 12):
geometry di 4096 + backup 8192, metadata slot 0 di 12288 + backup 77824.
Partisi logical diletakkan mulai sector 2048 (1 MiB) dengan alignment 1 MiB.

Dipakai dua tempat:
  * scripts/28-vm-os.sh (di dalam container) menulis langsung ke disk.img
    QEMU pada offset partisi fisik `super` -> layout QEMU sama dengan HP.
  * bisa juga membuat file super.img standalone (--out) untuk inspeksi.
"""
import argparse
import hashlib
import os
import struct
import sys

LP_GEOMETRY_MAGIC = 0x616C4467
LP_HEADER_MAGIC = 0x414C5030
SECTOR = 512
ALIGN = 1024 * 1024
FIRST_LOGICAL_SECTOR = ALIGN // SECTOR  # 2048
META_MAX = 65536
SLOT_COUNT = 1
SUPER_SIZE = 8589934592
GROUP_NAME = "qti_dynamic_partitions"
GROUP_MAX = 8589934592

# (nama, ukuran byte, apakah memakai image system Citrus)
PARTITIONS = [
    ("system", 3613609984, True),
    ("vendor", 1226702848, False),
    ("product", 1538150400, False),
    ("system_ext", 578486272, False),
]

SPARSE_MAGIC = 0xED26FF3A
CHUNK_RAW = 0xCAC1
CHUNK_FILL = 0xCAC2
CHUNK_DONT_CARE = 0xCAC3
CHUNK_CRC32 = 0xCAC4


def align_up(x, a=ALIGN):
    return (x + a - 1) // a * a


def sha256(data):
    return hashlib.sha256(data).digest()


def build_blob(super_size):
    """Kembalikan (geometry_4096, metadata_65536, daftar layout)."""
    cur_sector = FIRST_LOGICAL_SECTOR
    layout = []
    extents = []
    for name, size, is_system in PARTITIONS:
        if size % SECTOR:
            raise SystemExit(f"ukuran {name} tidak kelipatan {SECTOR}")
        start_sector = cur_sector
        nsec = size // SECTOR
        layout.append({
            "name": name,
            "size": size,
            "start_sector": start_sector,
            "start_byte": start_sector * SECTOR,
            "sectors": nsec,
            "is_system": is_system,
        })
        extents.append((nsec, 0, start_sector, 0))  # num, tipe linear, target_data, source
        cur_sector = align_up((start_sector + nsec) * SECTOR) // SECTOR
    if cur_sector * SECTOR > super_size:
        raise SystemExit(f"logical ({cur_sector * SECTOR}) > super ({super_size})")

    # --- geometry (52 byte, checksum SHA256 dengan field checksum nol) ---
    geom = struct.pack("<II32sIII", LP_GEOMETRY_MAGIC, 52, b"\0" * 32,
                       META_MAX, SLOT_COUNT, 4096)
    csum = sha256(geom)
    geom = struct.pack("<II32sIII", LP_GEOMETRY_MAGIC, 52, csum,
                       META_MAX, SLOT_COUNT, 4096)
    geom_blob = geom + b"\0" * (4096 - len(geom))

    # --- tabel-tabel ---
    part_tbl = bytearray()
    ext_tbl = bytearray()
    for idx, p in enumerate(layout):
        part_tbl += struct.pack("<36sIIII", p["name"].encode().ljust(36, b"\0"),
                                0, idx, 1, 0)
    for nsec, ttype, tdata, tsrc in extents:
        ext_tbl += struct.pack("<QIQI", nsec, ttype, tdata, tsrc)
    grp_tbl = struct.pack("<36sIQ", GROUP_NAME.encode().ljust(36, b"\0"),
                          0, GROUP_MAX)
    blk_tbl = struct.pack("<QIIQ36sI", FIRST_LOGICAL_SECTOR, ALIGN, 0,
                          super_size, b"super".ljust(36, b"\0"), 0)

    p_off = 0
    e_off = p_off + len(part_tbl)
    g_off = e_off + len(ext_tbl)
    b_off = g_off + len(grp_tbl)
    tables = bytes(part_tbl) + bytes(ext_tbl) + grp_tbl + blk_tbl

    header = bytearray(256)
    struct.pack_into("<I", header, 0, LP_HEADER_MAGIC)
    struct.pack_into("<HH", header, 4, 10, 2)  # major 10, minor 2
    struct.pack_into("<I", header, 8, 256)     # header_size
    struct.pack_into("<I", header, 44, len(tables))
    header[48:80] = sha256(tables)
    struct.pack_into("<III", header, 80, p_off, len(layout), 52)
    struct.pack_into("<III", header, 92, e_off, len(extents), 24)
    struct.pack_into("<III", header, 104, g_off, 1, 48)
    struct.pack_into("<III", header, 116, b_off, 1, 64)
    struct.pack_into("<I", header, 128, 0)
    header[12:44] = b"\0" * 32
    header[12:44] = sha256(bytes(header))
    meta = bytes(header) + tables
    if len(meta) > META_MAX:
        raise SystemExit(f"metadata terlalu besar: {len(meta)}")
    meta_blob = meta + b"\0" * (META_MAX - len(meta))
    return geom_blob, meta_blob, layout


def write_at(f, offset, data):
    f.seek(offset)
    f.write(data)


def copy_raw_system(src_path, dst, base_offset, max_bytes):
    zero = bytes(4 * 1024 * 1024)
    pos = 0
    with open(src_path, "rb") as src:
        while True:
            data = src.read(len(zero))
            if not data:
                break
            if pos + len(data) > max_bytes:
                raise SystemExit(f"image system ({pos + len(data)}) melebihi partisi ({max_bytes})")
            if data != zero[:len(data)]:
                write_at(dst, base_offset + pos, data)
            pos += len(data)
    return pos


def copy_sparse_system(src_path, dst, base_offset, max_bytes):
    with open(src_path, "rb") as src:
        hdr = src.read(28)
        if len(hdr) != 28:
            raise SystemExit("header sparse tidak lengkap")
        (magic, major, minor, fhsz, chsz, blk_sz, total_blks,
         total_chunks, _) = struct.unpack("<IHHHHIIII", hdr)
        if magic != SPARSE_MAGIC or fhsz != 28 or chsz != 12:
            raise SystemExit(f"bukan Android sparse yang valid (magic {magic:#x})")
        if total_blks * blk_sz > max_bytes:
            raise SystemExit("image system sparse lebih besar dari partisi system")
        pos = 0
        for _ in range(total_chunks):
            ch = src.read(12)
            if len(ch) != 12:
                raise SystemExit("header chunk sparse terpotong")
            typ, _res, chunk_blks, total_sz = struct.unpack("<HHII", ch)
            data_len = total_sz - 12
            if typ == CHUNK_RAW:
                data = src.read(data_len)
                if len(data) != data_len:
                    raise SystemExit("data chunk raw terpotong")
                if data != bytes(len(data)):
                    write_at(dst, base_offset + pos, data)
                pos += chunk_blks * blk_sz
            elif typ == CHUNK_FILL:
                pat = src.read(data_len)
                if len(pat) != 4:
                    raise SystemExit("payload fill bukan 4 byte")
                n = chunk_blks * blk_sz
                if pat != b"\0\0\0\0":
                    write_at(dst, base_offset + pos, pat * (n // 4))
                pos += n
            elif typ == CHUNK_DONT_CARE:
                pos += chunk_blks * blk_sz
            elif typ == CHUNK_CRC32:
                src.read(data_len)
            else:
                raise SystemExit(f"tipe chunk sparse tak dikenal: {typ:#x}")
        if pos > max_bytes:
            raise SystemExit("posisi sparse melebihi partisi system")
        return pos


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--disk", help="file disk/partisi yang sudah ada (ditulis di offset)")
    ap.add_argument("--super-offset", type=int, default=0,
                    help="offset byte partisi super di dalam --disk")
    ap.add_argument("--out", help="tulis super.img standalone")
    ap.add_argument("--system", help="image ext4 raw untuk logical system")
    ap.add_argument("--system-sparse", help="image Android sparse untuk logical system")
    args = ap.parse_args()

    if bool(args.disk) == bool(args.out):
        raise SystemExit("pilih salah satu: --disk atau --out")
    if bool(args.system) == bool(args.system_sparse):
        raise SystemExit("pilih salah satu: --system atau --system-sparse")

    geom_blob, meta_blob, layout = build_blob(SUPER_SIZE)
    sys_part = next(p for p in layout if p["is_system"])

    if args.out:
        dst = open(args.out, "w+b")
        dst.truncate(SUPER_SIZE)
        base = 0
    else:
        need = args.super_offset + SUPER_SIZE
        if os.path.getsize(args.disk) < need:
            raise SystemExit(f"disk terlalu kecil: {os.path.getsize(args.disk)} < {need}")
        dst = open(args.disk, "r+b")
        base = args.super_offset

    try:
        # 0..4095 sengaja kosong (reserved)
        write_at(dst, base + 4096, geom_blob)
        write_at(dst, base + 8192, geom_blob)
        primary = 4096 + 4096 * 2
        backup = primary + META_MAX * SLOT_COUNT
        write_at(dst, base + primary, meta_blob)
        write_at(dst, base + backup, meta_blob)
        sys_off = base + sys_part["start_byte"]
        if args.system:
            used = copy_raw_system(args.system, dst, sys_off, sys_part["size"])
        else:
            used = copy_sparse_system(args.system_sparse, dst, sys_off, sys_part["size"])
        dst.flush()
        os.fsync(dst.fileno())
    finally:
        dst.close()

    print(f"super  : {SUPER_SIZE:,} byte, metadata v10.2 slot 0 @ {primary}, backup @ {backup}")
    print(f"group  : {GROUP_NAME} (maks {GROUP_MAX:,})")
    for p in layout:
        tag = f"  isi {used:,} byte" if p["is_system"] else ""
        print(f"  {p['name']:<11} {p['size']:>12,} byte @ sector {p['start_sector']}{tag}")


if __name__ == "__main__":
    main()
