#!/usr/bin/env python3
"""Baca properti FDT (DTB) tanpa `dtc`: model, qcom,msm-id, qcom,board-id.

Kenapa perlu: di citrus, DTB dikirim ABL dari partisi `dtbo` atau dari DTB yang
ditempel di boot.img. ABL memilihnya berdasarkan `qcom,msm-id` +
`qcom,board-id` di dalam tiap DTB, bukan berdasarkan nama berkas. Jadi untuk
tahu DTB mana yang cocok dengan HP, kedua properti itu harus dibaca dari
binernya. `dtc` tidak tersedia di macOS ini.

Pemakaian:
    python3 scripts/kernel/fdtinfo.py build/chisa/scuba-idp.dtb build/dtbo/stock/*.dtb
    python3 scripts/kernel/fdtinfo.py --dump build/stock/magisk_patched-bootstrap.img
"""
import struct
import sys

FDT_MAGIC = 0xD00DFEED
BEGIN_NODE, END_NODE, PROP, NOP, END = 1, 2, 3, 4, 9


def align4(n):
    return (n + 3) & ~3


def parse(data, off=0):
    """Kembalikan (props, total_size). props = {path: {nama: bytes}}."""
    if data[off:off + 4] != b"\xd0\x0d\xfe\xed":
        raise ValueError("bukan FDT (magic d00dfeed tidak ada)")
    magic, total, off_struct, off_strings, off_rsv, version = \
        struct.unpack(">6I", data[off:off + 24])

    p = off + off_struct
    path = []
    props = {}
    while p < len(data):
        tok, = struct.unpack(">I", data[p:p + 4])
        p += 4
        if tok == BEGIN_NODE:
            end = data.index(b"\0", p)
            path.append(data[p:end].decode(errors="replace"))
            p = align4(end + 1)
        elif tok == END_NODE:
            path.pop()
        elif tok == PROP:
            ln, nameoff = struct.unpack(">II", data[p:p + 8])
            p += 8
            val = data[p:p + ln]
            p = align4(p + ln)
            s0 = off + off_strings + nameoff
            s1 = data.index(b"\0", s0)
            key = "/" + "/".join(x for x in path if x)
            props.setdefault(key, {})[data[s0:s1].decode(errors="replace")] = val
        elif tok == NOP:
            continue
        elif tok == END:
            break
    return props, total


def cells(val):
    n = len(val) // 4
    return list(struct.unpack(">%dI" % n, val[:n * 4]))


def describe(data, off=0, label=""):
    props, total = parse(data, off)
    root = props.get("/", {})
    model = root.get("model", b"").rstrip(b"\0").decode(errors="replace")
    print(f"{label}\n  model    : {model!r}")
    for k in ("qcom,msm-id", "qcom,board-id", "qcom,pmic-id"):
        v = root.get(k)
        print(f"  {k:<10}: {cells(v) if v is not None else '-'}")
    print(f"  totalsize: {total:,}")
    return total


def main(argv):
    if argv and argv[0] == "--dump":
        for p in argv[1:]:
            data = open(p, "rb").read()
            off = 0
            n = 0
            while True:
                off = data.find(b"\xd0\x0d\xfe\xed", off)
                if off < 0:
                    break
                n += 1
                try:
                    total = describe(data, off, f"  [{p} @ {off:#x}] DTB #{n}")
                except Exception as e:
                    print(f"  [{p} @ {off:#x}] gagal: {e}")
                    off += 4
                    continue
                off += max(total, 4)
            print(f"{p}: {n} DTB")
        return

    for p in argv:
        try:
            describe(open(p, "rb").read(), 0, p)
        except Exception as e:
            print(f"{p}: {e}")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    main(sys.argv[1:])
