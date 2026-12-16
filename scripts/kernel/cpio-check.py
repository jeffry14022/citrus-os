#!/usr/bin/env python3
"""Periksa initramfs cpio (format newc): cari symlink yang menunjuk ke luar
arsip (target absolut yang tidak ada di dalam initramfs).

Kenapa perlu: `busybox --install -s /ir/bin` membuat symlink ABSOLUT ke
`/ir/bin/busybox` — path saat build di dalam Docker. Di HP, initramfs diekstrak
ke `/`, jadi `/ir/bin/busybox` tidak ada dan SETIAP applet (mount, sed, dd, ...)
gagal dengan "not found". Init kita mati di baris pertama (`mount -t proc`).

Contoh ketahuan: scripts/28-vm-os.sh -> "/init: line 50: mount: not found".

Pemakaian:
  python3 scripts/kernel/cpio-check.py build/os/initramfs/initramfs.cpio
Keluar 1 kalau ada symlink menggantung.
"""
import sys

MAGIC = b"070701"


def baca(path):
    data = open(path, "rb").read()
    if not data.startswith(MAGIC):
        raise SystemExit("bukan cpio newc: %s" % path)
    i = 0
    entri = {}
    while True:
        if data[i:i + 6] != MAGIC:
            raise SystemExit("header rusak di offset %d" % i)
        f = [int(data[i + 6 + n * 8:i + 6 + (n + 1) * 8], 16) for n in range(13)]
        mode, nama_len = f[1], f[11]
        ukuran = f[6]
        nama = data[i + 110:i + 110 + nama_len - 1].decode(errors="replace")
        pos = i + 110 + nama_len
        pos = (pos + 3) & ~3
        isi = data[pos:pos + ukuran]
        pos = (pos + ukuran + 3) & ~3
        if nama == "TRAILER!!!":
            break
        entri[nama.lstrip("./")] = (mode, isi)
        i = pos
    return entri


def main():
    if len(sys.argv) < 2:
        raise SystemExit(__doc__)
    entri = baca(sys.argv[1])
    nama = {k.lstrip("/") for k in entri}
    rusak = []
    for k, (mode, isi) in entri.items():
        if mode & 0o170000 != 0o120000:
            continue
        target = isi.decode(errors="replace")
        if target.startswith("/"):
            if target.lstrip("/") not in nama:
                rusak.append((k, target))
    print(f"  entri: {len(entri)}, symlink menggantung: {len(rusak)}")
    for k, t in rusak[:5]:
        print(f"    {k} -> {t}")
    if rusak:
        print("  GAGAL: perbaiki symlink jadi relatif (mis. 'busybox'), "
              "bukan path build.")
        return 1
    print("  OK: semua symlink menunjuk isi initramfs")
    return 0


if __name__ == "__main__":
    sys.exit(main())
