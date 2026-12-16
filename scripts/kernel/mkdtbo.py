#!/usr/bin/env python3
"""Bikin dtbo.img (Android DTBO image) dari daftar file DTB.

Kenapa perlu: di Poco M3 (citrus), DTB **tidak** ada di boot.img (dtb_size=0,
baik stok maupun kita). ABL memilih DTB dari partisi `dtbo`, yang isinya
Android DTBO image berisi 26 DTB dengan board-id berbeda. Akibatnya kernel
kustom selalu memakai DTB milik kernel stok; kalau binding di tree-nya beda,
driver bisa macet saat initcall. Port Halium dan kernel chisa sama-sama
membawa DTB sendiri karena alasan ini.

Format (AOSP `mkdtimg`):
    struct dt_table_header { u32 magic=0xd7b7ab1e; u32 total_size;
                             u32 header_size=32; u32 dt_entry_size=32;
                             u32 dt_entry_count; u32 dt_entries_offset=32;
                             u32 page_size; u32 version=0; }
    struct dt_table_entry  { u32 dt_size; u32 dt_offset; u32 id; u32 rev;
                             u32 custom[4]; }        # 32 byte
Semua big-endian. Offset data dibulatkan ke page_size.

Contoh:
    python3 scripts/kernel/mkdtbo.py --out build/dtbo/dtbo-chisa.img \\
            --dtb build/chisa/scuba-idp.dtb --page-size 4096 --pad-to 8388608
"""
import argparse
import struct

MAGIC = 0xD7B7AB1E


def build(dtbs, page_size=4096):
    hdr_size = 32
    ent_size = 32
    n = len(dtbs)
    data_start = hdr_size + ent_size * n
    data_start = (data_start + page_size - 1) // page_size * page_size

    entries = []
    blobs = []
    off = data_start
    for d in dtbs:
        if d[:4] != b"\xd0\x0d\xfe\xed":
            raise SystemExit("bukan DTB (magic d00dfeed tidak ada)")
        entries.append((len(d), off, 0, 0, (0, 0, 0, 0)))
        blobs.append(d)
        off += (len(d) + page_size - 1) // page_size * page_size

    total = off
    out = bytearray(struct.pack(">8I", MAGIC, total, hdr_size, ent_size, n,
                                hdr_size, page_size, 0))
    for sz, o, v, r, custom in entries:
        out += struct.pack(">4I4I", sz, o, v, r, *custom)
    for i, b in enumerate(blobs):
        out += bytes(data_start - len(out))
        out += b
        pad = (len(b) + page_size - 1) // page_size * page_size - len(b)
        out += bytes(pad)
    return bytes(out), entries


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dtb", action="append", required=True, help="file DTB (boleh berulang)")
    ap.add_argument("--out", required=True)
    ap.add_argument("--page-size", type=int, default=4096)
    ap.add_argument("--pad-to", type=int, default=0,
                    help="padding nol sampai ukuran partisi (mis. 8388608)")
    a = ap.parse_args()

    dtbs = [open(p, "rb").read() for p in a.dtb]
    img, entries = build(dtbs, a.page_size)
    if a.pad_to:
        if len(img) > a.pad_to:
            raise SystemExit(f"image {len(img):,} > partisi {a.pad_to:,}")
        img += bytes(a.pad_to - len(img))
    open(a.out, "wb").write(img)
    print(f"  {a.out}: {len(img):,} byte, {len(entries)} DTB")
    for i, (sz, off, _, _, _) in enumerate(entries):
        print(f"    entry{i}: size={sz:,} offset={off:,} ({a.dtb[i]})")


if __name__ == "__main__":
    main()
