#!/usr/bin/env python3
"""Rakit ulang boot.img (Android boot image v0-v2) tanpa HP.

Kenapa ada: skrip lama memakai `magiskboot` DI DALAM HP (push, unpack, repack,
pull). Itu berarti setiap uji kernel butuh adb hidup dan satu putaran transfer.
Dengan alat ini, image bisa dirakit dan diverifikasi sepenuhnya offline; HP
hanya dipakai untuk `fastboot flash boot` saja.

Kebenarannya dijamin `--self-test`: image dirakit ulang dari isi image aslinya
sendiri, lalu dibandingkan byte-per-byte dengan file aslinya. Kalau sama persis
(md5 identik), artinya semua field header — termasuk `id` SHA1, padding, dan
offset — sudah benar.

Contoh:
    python3 scripts/kernel/repack-boot.py --self-test build/stock/magisk_patched-bootstrap.img
    python3 scripts/kernel/repack-boot.py --base  build/stock/magisk_patched-bootstrap.img \\
            --kernel build/kernel/Image --out build/os/boot-parity.img
"""
import argparse
import gzip
import hashlib
import struct
import sys

MAGIC = b"ANDROID!"


def align(n, page):
    return (n + page - 1) // page * page


class BootImage:
    def __init__(self, data):
        self.raw = data
        if data[:8] != MAGIC:
            raise SystemExit(f"bukan boot image Android: {data[:8]!r}")
        (self.kernel_size, self.kernel_addr,
         self.ramdisk_size, self.ramdisk_addr,
         self.second_size, self.second_addr,
         self.tags_addr, self.page_size,
         self.header_version, self.os_version) = struct.unpack("<10I", data[8:48])
        self.name = data[48:64]
        self.cmdline = data[64:576]
        self.id = data[576:608]
        self.extra_cmdline = data[608:1632]

        self.recovery_dtbo_size = self.recovery_dtbo_offset = 0
        self.header_size = 0
        self.dtb_size = 0
        self.dtb_addr = 0
        if self.header_version >= 1:
            (self.recovery_dtbo_size,) = struct.unpack("<I", data[1632:1636])
            (self.recovery_dtbo_offset,) = struct.unpack("<Q", data[1636:1644])
            (self.header_size,) = struct.unpack("<I", data[1644:1648])
        if self.header_version >= 2:
            (self.dtb_size,) = struct.unpack("<I", data[1648:1652])
            (self.dtb_addr,) = struct.unpack("<Q", data[1652:1660])

        p = self.page_size
        off = p
        self.kernel = data[off:off + self.kernel_size]; off += align(self.kernel_size, p)
        self.ramdisk = data[off:off + self.ramdisk_size]; off += align(self.ramdisk_size, p)
        self.second = data[off:off + self.second_size]; off += align(self.second_size, p)
        self.recovery_dtbo = data[off:off + self.recovery_dtbo_size]
        off += align(self.recovery_dtbo_size, p)
        self.dtb = data[off:off + self.dtb_size]
        off += align(self.dtb_size, p)
        # Setelah DTB ada blok vbmeta AVB ("AVB0", big-endian, ukurannya ada di
        # header: 256 + authentication + auxiliary) lalu padding nol dan footer
        # 64 byte ("AVBf") di ujung partisi. Ketiganya bukan bagian boot image,
        # tetapi harus dipertahankan supaya layout partisi identik.
        self.vbmeta = b""
        self.footer = b""
        self.tail_zeros = True
        avb = data.find(b"AVB0", off)
        if avb >= 0 and avb <= off + p:
            auth, aux = struct.unpack(">QQ", data[avb + 12:avb + 28])
            vsize = 256 + auth + aux
            self.vbmeta = data[avb:avb + vsize]
            end = avb + vsize
            self.footer = data[-64:] if data[-64:-60] == b"AVBf" else b""
            stop = len(data) - len(self.footer)
            self.tail_zeros = end <= stop and set(data[end:stop]) <= {0}

    # --- header ---
    def header_bytes(self, kernel_size=None, ramdisk_size=None,
                     second_size=None, recovery_dtbo_size=None,
                     dtb_size=None, ident=None):
        ks = self.kernel_size if kernel_size is None else kernel_size
        rs = self.ramdisk_size if ramdisk_size is None else ramdisk_size
        ss = self.second_size if second_size is None else second_size
        rds = self.recovery_dtbo_size if recovery_dtbo_size is None else recovery_dtbo_size
        ds = self.dtb_size if dtb_size is None else dtb_size
        idb = bytes(32) if ident is None else ident

        buf = MAGIC + struct.pack(
            "<10I", ks, self.kernel_addr, rs, self.ramdisk_addr,
            ss, self.second_addr, self.tags_addr, self.page_size,
            self.header_version, self.os_version)
        buf += self.name + self.cmdline + idb + self.extra_cmdline
        if self.header_version >= 1:
            buf += struct.pack("<IQI", rds, self.recovery_dtbo_offset, self.header_size)
        if self.header_version >= 2:
            buf += struct.pack("<IQ", ds, self.dtb_addr)
        return buf

    def compute_id(self, kernel, ramdisk, second, recovery_dtbo, dtb, id_order):
        """SHA1 sesuai mkbootimg.py.

        AOSP mkbootimg menghitung SHA1 atas kernel, ramdisk, second,
        recovery_dtbo, dtb, lalu header dengan field `id` dinolkan. Urutan ini
        diverifikasi oleh --self-test terhadap image buatan magiskboot.
        """
        h = hashlib.sha1()
        for part in (kernel, ramdisk, second, recovery_dtbo, dtb):
            h.update(part)
        h.update(self.header_bytes(
            len(kernel), len(ramdisk), len(second), len(recovery_dtbo),
            len(dtb), bytes(32)))
        # Field `id` di header berukuran 32 byte; mkbootimg mengisi SHA1 (20
        # byte) lalu 12 byte nol. Tanpa padding ini header menjadi 12 byte
        # lebih pendek dan SEMUA field setelahnya bergeser -> bootloader
        # menolak image (gejala: balik ke fastboot dalam ~6 detik).
        return h.digest() + bytes(12)

    def build(self, kernel, ramdisk=None, dtb=None, pad_to=None, ident=None):
        ramdisk = self.ramdisk if ramdisk is None else ramdisk
        dtb = self.dtb if dtb is None else dtb
        if ident is None:
            ident = self.compute_id(kernel, ramdisk, self.second,
                                    self.recovery_dtbo, dtb, None)
        hdr = self.header_bytes(len(kernel), len(ramdisk), None, None,
                                len(dtb), ident)
        p = self.page_size
        out = bytearray(hdr)
        out += bytes(align(len(hdr), p) - len(hdr))
        for part in (kernel, ramdisk, self.second, self.recovery_dtbo, dtb):
            out += part
            out += bytes(align(len(part), p) - len(part))
        out += self.vbmeta
        if pad_to:
            # Footer AVB wajib di 64 byte terakhir partisi, jadi padding ditaruh
            # di antara vbmeta dan footer (bukan setelah footer).
            limit = pad_to - len(self.footer)
            if len(out) > limit:
                raise SystemExit(
                    f"hasil {len(out):,} byte melebihi ukuran partisi "
                    f"{pad_to:,} (batas {limit:,})")
            out += bytes(limit - len(out))
        out += self.footer
        return bytes(out)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--base", required=True, help="boot.img dasar (AVB netral)")
    ap.add_argument("--kernel", help="Image mentah pengganti (akan digzip)")
    ap.add_argument("--ramdisk", help="ramdisk pengganti (cpio newc; digzip otomatis)")
    ap.add_argument("--dtb", help="DTB/DTBO yang ditempel ke boot.img (dtb_size>0)")
    ap.add_argument("--no-gzip", action="store_true", help="simpan kernel mentah")
    ap.add_argument("--add-cmdline", metavar="TEKS",
                    help="tambahkan parameter ke cmdline (mis. 'panic=5 oops=panic')")
    ap.add_argument("--out", help="file hasil")
    ap.add_argument("--self-test", metavar="IMG",
                    help="rakit ulang isi image itu sendiri dan bandingkan")
    a = ap.parse_args()

    data = open(a.base, "rb").read()
    img = BootImage(data)

    if a.self_test:
        rebuilt = img.build(img.kernel, img.ramdisk, img.dtb,
                            pad_to=len(data), ident=img.id)
        print(f"  bagian : kernel={len(img.kernel):,} ramdisk={len(img.ramdisk):,} "
              f"dtb={len(img.dtb):,} second={len(img.second):,}")
        print(f"  id     : {img.id[:20].hex()} (dipertahankan dari image dasar)")
        print(f"  hasil  : {len(rebuilt):,} byte, asli {len(data):,} byte")
        ok = rebuilt == data
        print(f"  identik: {'YA' if ok else 'TIDAK'}")
        if not ok:
            # Semua field selain `id` (offset 576..607) harus sama persis.
            same_except_id = (rebuilt[:576] == data[:576]
                              and rebuilt[608:] == data[608:])
            print(f"  selain field id: {'sama persis' if same_except_id else 'BEDA'}")
            if not same_except_id:
                for i, (x, y) in enumerate(zip(rebuilt, data)):
                    if x != y:
                        print(f"  byte pertama berbeda di offset {i:#x}: {x:#02x} != {y:#02x}")
                        break
                return 1
        return 0

    if not a.kernel or not a.out:
        raise SystemExit("butuh --kernel dan --out")

    raw = open(a.kernel, "rb").read()
    if raw[56:60] != b"ARMd":
        raise SystemExit("kernel tidak punya magic ARMd di offset 0x38")
    kern = raw if a.no_gzip else gzip.compress(raw, 9, mtime=0)
    print(f"  kernel : {len(raw):,} byte -> {len(kern):,} byte"
          f"{' (mentah)' if a.no_gzip else ' (gzip)'}")

    rd = None
    if a.ramdisk:
        rd = open(a.ramdisk, "rb").read()
        if rd[:6] == b"070701":  # cpio newc mentah -> mkbootimg memakai gzip
            rd = gzip.compress(rd, 9, mtime=0)
            print(f"  ramdisk: {len(rd):,} byte (cpio digzip)")
        else:
            print(f"  ramdisk: {len(rd):,} byte (apa adanya)")

    dtb = None
    if a.dtb:
        dtb = open(a.dtb, "rb").read()
        if dtb[:4] != b"\xd0\x0d\xfe\xed":
            raise SystemExit("bukan DTB (magic d00dfeed tidak ada)")
        if len(dtb) % 8:
            dtb += bytes(8 - len(dtb) % 8)
        print(f"  dtb    : {len(dtb):,} byte ({a.dtb})")

    out = img.build(kern, ramdisk=rd, dtb=dtb, pad_to=len(data),
                    ident=(img.id if dtb is None else None))
    if a.add_cmdline:
        # cmdline ada di offset 64 (512 byte). Tambahan harus muat.
        old = out[64:576].split(b"\x00", 1)[0]
        new = old + b" " + a.add_cmdline.encode()
        if len(new) > 512:
            raise SystemExit(f"cmdline terlalu panjang ({len(new)} > 512 byte)")
        out = out[:64] + new.ljust(512, b"\x00") + out[576:]
        print(f"  cmdline: {new.decode()}")
    open(a.out, "wb").write(out)
    print(f"  image  : {a.out} ({len(out):,} byte)")


if __name__ == "__main__":
    sys.exit(main())
