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

# Ringkas isi pstore. Catatan: teks di dalam ramoops sering punya byte rusak
# (region ini ditulis tanpa ECC penuh), jadi jangan buang byte non-cetak —
# tampilkan sebagai titik supaya baris tetap sejajar.
if [ "$found" -eq 1 ]; then
  step "Rekaman di pstore"
  python3 - "$BUILD_DIR/pstore-pull" "$OUT" <<'PY'
import sys, os, re
src, outpath = sys.argv[1], sys.argv[2]

def vis(b):
    out = []
    for x in b:
        out.append("\n" if x == 10 else (chr(x) if 32 <= x < 127 else "\u00b7"))
    return "".join(out)

def ver(d):
    t = vis(d)
    m = re.search(r"4[.,]19[^\n]{0,120}", t)
    return (m.group(0) if m else "(versi tidak terbaca)")[:150]

recs = sorted(os.listdir(src))
with open(outpath, "w") as fh:
    for name in recs:
        d = open(os.path.join(src, name), "rb").read()
        t = vis(d)
        fh.write(f"=== {name} ===\n{t}\n")
        print(f"  --- {name} ({len(d):,} byte) ---")
        print(f"      {ver(d)}")
        lines = [l for l in t.splitlines() if len(l.strip()) > 8]
        for l in lines[-18:]:
            print("      " + l.strip()[:150])

# Cari rekaman kernel kita: nomor versi compiler lebih tahan rusak daripada kata.
print()
for name in recs:
    t = vis(open(os.path.join(src, name), "rb").read())
    if "9.4." in t:
        print(f"  >>> {name} dibuat oleh build KITA (gcc 9.4)")
    elif "12.0." in t:
        print(f"  >>> {name} kernel chisa (clang 12.0)")
    elif "10.0." in t:
        print(f"  >>> {name} kernel STOK (clang 10.0)")
    else:
        print(f"  >>> {name} tidak dikenal")
PY
  if [ "$SAVE" -eq 1 ]; then
    c_green "Disimpan: $OUT"
  else
    c_dim "Simpan lengkap: bash scripts/23-read-pstore.sh --save"
  fi
else
  c_dim "Tidak ada berkas pstore terbaca."
fi
