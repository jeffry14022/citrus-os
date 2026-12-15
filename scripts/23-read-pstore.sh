#!/usr/bin/env bash
# Ambil log kernel dari boot SEBELUMNYA (yang gagal).
#
# Kenapa ini bisa: config stok punya
#   CONFIG_PSTORE=y / PSTORE_RAM=y / PSTORE_CONSOLE=y
# dan DTB stok punya node `ramoops` di reserved-memory. Jadi kernel yang panic
# akan menuliskan printk terakhirnya ke RAM yang tidak disentuh boot berikutnya.
# Setelah HP masuk Android (kernel stok), isi itu muncul sebagai berkas di
# /sys/fs/pstore. Android juga sering menyalinnya ke Dropbox sebagai
# SYSTEM_LAST_KMSG, jadi dua-duanya diperiksa.
#
# Ini satu-satunya cara melihat "kenapa kernel kita diam": kernel ini tidak
# punya console (SERIAL_MSM_GENI_CONSOLE mati), dan initramfs debug tidak pernah
# jalan karena macetnya sebelum userspace.
#
# Pemakaian:
#   bash scripts/23-read-pstore.sh
#   bash scripts/23-read-pstore.sh --save   # simpan ke build/pstore-last.log
set -uo pipefail
source "$(dirname "$0")/lib.sh"

SAVE=0
[ "${1:-}" = "--save" ] && SAVE=1
OUT="$BUILD_DIR/pstore-last.log"

need adb
require_device

if ! has_root; then
  c_red "Butuh root (Magisk). Setujui prompt Superuser di layar HP lalu ulangi."
  exit 1
fi

step "Isi /sys/fs/pstore"
dev_su 'ls -l /sys/fs/pstore/ 2>&1' | tr -d '\r' | sed 's/^/  /'

step "Ambil berkas pstore"
tmp=/sdcard/pstore
dev_su "rm -rf $tmp; mkdir -p $tmp; cp /sys/fs/pstore/* $tmp/ 2>/dev/null; ls $tmp" >/dev/null 2>&1
rm -f "$BUILD_DIR"/pstore-*.bin
adb pull "$tmp" "$BUILD_DIR/pstore-pull" >/dev/null 2>&1 || true
dev_su "rm -rf $tmp" >/dev/null 2>&1

found=0
if [ -d "$BUILD_DIR/pstore-pull" ]; then
  shopt -s nullglob
  for f in "$BUILD_DIR/pstore-pull"/*; do
    found=1
    sz=$(wc -c < "$f" | tr -d ' ')
    printf '  %s (%s byte)\n' "$(basename "$f")" "$sz"
  done
  shopt -u nullglob
fi

step "Dropbox: SYSTEM_LAST_KMSG"
dev_su 'ls -t /data/system/dropbox 2>/dev/null | grep -i -E "kmsg|last" | head -5' | tr -d '\r' | sed 's/^/  /'

# Ringkas isi pstore: pesan kernel berupa teks setelah header biner pstore.
if [ "$found" -eq 1 ]; then
  step "Pesan kernel dari boot yang gagal"
  python3 - "$BUILD_DIR/pstore-pull" "$OUT" <<'PY'
import sys, os, re, gzip, zlib
src, outpath = sys.argv[1], sys.argv[2]
chunks = []
for name in sorted(os.listdir(src)):
    p = os.path.join(src, name)
    d = open(p, "rb").read()
    # PSTORE compress (deflate) kadang aktif; coba dekompresi.
    for attempt in (d, d[16:], d[32:]):
        try:
            t = zlib.decompressobj(-15).decompress(attempt)
            if t.count(b"\n") > 3:
                d = t
                break
        except Exception:
            pass
    txt = re.sub(rb"[^\x09\x0a\x0d\x20-\x7e]+", b"\n", d).decode("utf-8", "replace")
    lines = [l for l in txt.splitlines() if len(l) > 8]
    chunks.append((name, lines))
total = 0
with open(outpath, "w") as fh:
    for name, lines in chunks:
        print(f"  --- {name}: {len(lines)} baris teks ---")
        fh.write(f"=== {name} ===\n" + "\n".join(lines) + "\n")
        total += len(lines)
        # tampilkan baris yang biasanya menunjukkan titik mati
        keys = ("panic", "Call trace", "Unable to", "Internal error", "Oops", "BUG:",
                "not syncing", "Kernel Offset", "CPU:", "PC is at", "LR is at",
                "end Kernel", "watchdog", "WDOG", "reset")
        hits = [l for l in lines if any(k in l for k in keys)]
        for l in hits[-25:]:
            print("    " + l.strip()[:160])
if total == 0:
    print("  (tidak ada teks — artinya kernel tidak sempat menulis panic)")
PY
  if [ "$SAVE" -eq 1 ]; then
    c_green "Disimpan: $OUT"
  else
    c_dim "Simpan lengkap: bash scripts/23-read-pstore.sh --save"
  fi
else
  c_dim "Tidak ada berkas pstore terbaca."
fi
