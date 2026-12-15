#!/usr/bin/env bash
# Baca jejak uji-boot yang ditinggalkan os/debug/init: 2 MiB terakhir partisi
# `cache` berisi penanda "CITRUS-DEBUG-ALIVE" (ditulis paling awal oleh init)
# dan "CITRUS-DEBUG-DUMP v2" berisi dmesg.
#
# Kenapa ini penting: kernel ini tidak punya console (CONFIG_SERIAL_MSM_GENI_
# CONSOLE mati), jadi satu-satunya cara tahu sampai mana boot berjalan adalah
# dari apa yang sempat ditulis userspace. Kalau penanda TIDAK ada, kernel mati
# sebelum init. Kalau ada tapi dump kosong, init jalan lalu macet.
#
# Pemakaian:
#   bash scripts/21-read-boot-dump.sh            # baca + ringkas
#   bash scripts/21-read-boot-dump.sh --full     # cetak seluruh dmesg yang tersimpan
#   PART=cache bash scripts/21-read-boot-dump.sh
set -uo pipefail
source "$(dirname "$0")/lib.sh"

PART="${PART:-cache}"
REGION=2097152
OUT="$BUILD_DIR/cache-tail.bin"
FULL=0
[ "${1:-}" = "--full" ] && FULL=1

need adb
require_device

S="$(su_bin)"
step "Salin 2 MiB terakhir partisi $PART"
# Dibaca ke /sdcard dulu, lalu `adb pull`. Jangan lewat stdout adb shell:
# data biner bisa rusak karena terjemahan baris baru.
dev_su "rm -f /sdcard/ct.bin; tail -c $REGION /dev/block/by-name/$PART > /sdcard/ct.bin 2>/dev/null \
  || { sz=\$(blockdev --getsz /dev/block/by-name/$PART); dd if=/dev/block/by-name/$PART \
       of=/sdcard/ct.bin bs=4096 skip=\$((sz/8-512)) count=512 2>/dev/null; }" >/dev/null
adb pull /sdcard/ct.bin "$OUT" >/dev/null 2>&1 || die "gagal mengambil /sdcard/ct.bin"
dev_su "rm -f /sdcard/ct.bin" >/dev/null 2>&1

[ -s "$OUT" ] || die "berkas hasil kosong"

step "Isi"
python3 - "$OUT" "$FULL" <<'PY'
import sys, re
data = open(sys.argv[1], "rb").read()
full = sys.argv[2] == "1"
alive = b"CITRUS-DEBUG-ALIVE" in data
dump = data.find(b"=== CITRUS-DEBUG-DUMP")
print(f"  berkas          : {len(data):,} byte")
print(f"  penanda ALIVE   : {'ADA' if alive else 'TIDAK ADA'}")
print(f"  awal dump       : {'ADA' if dump >= 0 else 'TIDAK ADA'}")

if alive:
    i = data.find(b"CITRUS-DEBUG-ALIVE")
    print(f"  versi kernel    : {data[i:i+180].split(b'\\n')[0].decode('utf-8','replace')}")
if dump < 0:
    print("\n  Artinya: init TIDAK pernah jalan. Kernel berhenti sebelum userspace.")
    sys.exit(0)

body = data[dump:]
end = body.find(b"\x00" * 8)
if end > 0:
    body = body[:end]
text = body.decode("utf-8", "replace")
if not full:
    # Ringkas: baris penting saja, supaya tidak membanjiri layar.
    keys = ("Booting Linux", "Linux version", "Memory:", "percpu", "SMP:",
            "CPU", "initcall", "Freeing", "Run /init", "Kernel panic",
            "Internal error", "Unable to", "failed", "error", "Not syncing",
            "disagrees about version", "qca_cld3", "wlan", "mmc", "ufs",
            "clk", "regulator", "i2c", "spmi", "smp2p")
    lines = [l for l in text.splitlines() if any(k in l for k in keys)]
    print("\n  --- baris penting (pakai --full untuk semuanya) ---")
    print("\n".join(lines[-60:]) or "  (tidak ada baris yang cocok)")
    print(f"\n  panjang dmesg tersimpan: {len(text):,} byte, {len(text.splitlines())} baris")
else:
    print(text)
PY

c_dim "Berkas mentah: $OUT"
