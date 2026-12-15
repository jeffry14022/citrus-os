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
  grep -q -- "-I\$(srctree)/$rel\$" "$mk" && continue
  # Pastikan file diakhiri newline: tanpa ini tambahan menempel ke baris
  # terakhir ("cam_irq_controller.occflags-y") dan make gagal aneh.
  [ -n "$(tail -c 1 "$mk")" ] && printf '\n' >> "$mk"
  printf 'ccflags-y += -I$(srctree)/%s\n' "$rel" >> "$mk"
  patched=$((patched + 1))
done
[ "$patched" -gt 0 ] && say "$patched Makefile kamera diberi -I ke dir sendiri"

# --- 3. trace header dengan TRACE_INCLUDE_PATH "." --------------------------
# include/trace/define_trace.h meng-include "<path>/<file>.h" dan path relatif
# di-resolve dari include/trace, bukan dari direktori header. "." jadi
# "./x.h" -> include/trace/x.h (tidak ada). Ganti dengan path relatif yang
# benar terhadap include/trace (../../<dir>).
for h in $(grep -rl '^#define TRACE_INCLUDE_PATH \.$' techpack --include='*trace*.h'); do
  d=$(dirname "$h")
  rel=${d#./}
  # Kalau TRACE_INCLUDE_FILE sudah berisi path lengkap (mis. cam_trace.h:
  # "../../techpack/.../cam_trace"), TRACE_INCLUDE_PATH "." memang benar dan
  # tidak boleh diubah - kalau diubah, path jadi dobel.
  tif=$(sed -n 's/^#define TRACE_INCLUDE_FILE //p' "$h" | head -1)
  case "$tif" in
    */*) say "trace: $h dilewati (TRACE_INCLUDE_FILE sudah berpath)"; continue ;;
  esac
  sed -i.bak "s|^#define TRACE_INCLUDE_PATH \\.\$|#define TRACE_INCLUDE_PATH ../../$rel|" "$h"
  say "trace: $h -> TRACE_INCLUDE_PATH ../../$rel"
done

# --- 4. flag plugin LTO yang ditolak GNU ld --------------------------------
# Makefile menambahkan "-plugin-opt=-warn-stack-size=..." dan
# arch/arm64/Makefile menambahkan "-plugin-opt=-code-model=large" TANPA syarat.
# Itu opsi plugin LTO yang hanya dikenal ld.lld; GNU ld (yang dipakai Xiaomi,
# dan kita) menolaknya: "bad -plugin-opt option". LTO di build kita mati, jadi
# dua baris itu dikomentari. Idempoten: setelah dikomentari, polanya tak cocok.
comment_ldflag() {
  f=$1; pat=$2
  grep -q -- "$pat" "$f" || return 0
  awk -v pat="$pat" '
    index($0, pat) == 1 { print "#citrus# (LTO-only, ditolak GNU ld) " $0; next }
    { print }
  ' "$f" > "$f.tmp" && mv "$f.tmp" "$f"
  say "ldflag: $f -> $pat dimatikan"
}
comment_ldflag Makefile 'KBUILD_LDFLAGS	+= -plugin-opt=-warn-stack-size'
comment_ldflag arch/arm64/Makefile 'KBUILD_LDFLAGS_MODULE	+= -plugin-opt=-code-model=large'

say "selesai"
