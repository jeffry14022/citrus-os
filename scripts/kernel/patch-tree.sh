#!/bin/sh
# Perbaikan source tree vendor Xiaomi (javashin/android_kernel_xiaomi_bengal)
# supaya bisa dikompilasi di kernel 4.19 dengan clang-10.
#
#   sh scripts/kernel/patch-tree.sh /path/ke/kernel/bengal
#
# Idempoten: aman dijalankan berkali-kali. Semua tambalan hanya menyentuh file
# yang memang cacat; tidak mengubah logika driver.
set -eu
KSRC="${1:?pakai: patch-tree.sh <dir-sumber-kernel>}"
cd "$KSRC"

say() { printf '  patch-tree: %s\n' "$*"; }

# --- 1. audio: guard deinit salah logika ------------------------------------
# "#if !LIME || !CITRUS" selalu benar untuk varian apa pun, padahal struct
# accdet_data hanya ada kalau LIME/CITRUS didefinisikan.
f=techpack/audio/asoc/codecs/wcd-mbhc-v2.c
if [ -f "$f" ] && grep -q 'if !defined(CONFIG_MACH_XIAOMI_LIME) || !defined(CONFIG_MACH_POCO_CITRUS)' "$f"; then
  sed -i.bak 's/#if !defined(CONFIG_MACH_XIAOMI_LIME) || !defined(CONFIG_MACH_POCO_CITRUS)/#if defined(CONFIG_MACH_XIAOMI_LIME) || defined(CONFIG_MACH_POCO_CITRUS)/' "$f"
  say "wcd-mbhc-v2.c: guard deinit dibetulkan"
fi

# --- 2. Makefile tanpa -I ke direktorinya sendiri ---------------------------
# Header vendor sering saling meng-include dengan nama polos
# ("cam_req_mgr_core.h", "cam_cci_dev.h"). Resolusi #include "..." dimulai dari
# direktori file yang meng-include, jadi setiap Makefile butuh -I ke dirnya
# sendiri. Beberapa Makefile vendor lupa, dan build gagal saat file pertama di
# dir itu dikompilasi.
patched=0
for mk in $(find techpack/camera -name Makefile); do
  d=$(dirname "$mk")
  rel=${d#./}
  grep -q 'obj-' "$mk" || continue
  grep -q -- "-I\$(srctree)/$rel\b" "$mk" && continue
  grep -q -- "-I\$(srctree)/$rel\$" "$mk" && continue
  printf 'ccflags-y += -I$(srctree)/%s\n' "$rel" >> "$mk"
  patched=$((patched + 1))
done
[ "$patched" -gt 0 ] && say "$patched Makefile kamera diberi -I ke dir sendiri"

# --- 3. trace header dengan TRACE_INCLUDE_PATH "." --------------------------
# include/trace/define_trace.h melakukan #include "./<file>.h" yang resolusi
# relatifnya ke include/trace, bukan ke direktori header itu. Solusi: beri -I
# ke direktori header sehingga "./<file>.h" ketemu lewat jalur -I.
for h in $(grep -rl '^#define TRACE_INCLUDE_PATH \.$' techpack --include='*trace*.h'); do
  d=$(dirname "$h")
  rel=${d#./}
  mk="$d/Makefile"
  if [ -f "$mk" ]; then
    grep -q -- "-I\$(srctree)/$rel\$" "$mk" && continue
    printf 'ccflags-y += -I$(srctree)/%s\n' "$rel" >> "$mk"
    say "trace: $h -> -I$rel"
  else
    # Header tanpa Makefile di dirnya (mis. sde_trace.h): tambahkan ke Makefile
    # induk yang mengompilasi file pemakainya.
    up=$(dirname "$d")
    upmk="$up/Makefile"
    [ -f "$upmk" ] || continue
    grep -q -- "-I\$(srctree)/$rel\$" "$upmk" && continue
    printf 'ccflags-y += -I$(srctree)/%s\n' "$rel" >> "$upmk"
    say "trace: $h -> -I$rel (via $upmk)"
  fi
done

say "selesai"
