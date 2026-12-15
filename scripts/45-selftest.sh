#!/usr/bin/env bash
# Tes kesehatan lengkap: sisi Android (charging, suhu, Wi-Fi) + sisi Ubuntu
# (DNS, internet, disk, service). Jalankan setelah deploy.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

require_device
has_root || die "Butuh root (Magisk). Lihat docs/07-bootstrap-root.md."

step "Sisi Android"
# /sys/class/power_supply/* tidak terbaca dari user shell (SELinux), jadi pakai dumpsys.
BAT="$(adb shell dumpsys battery 2>/dev/null | tr -d '\r')"
bat_field() { printf '%s\n' "$BAT" | awk -F': *' -v k="$1" '$1 ~ "^ *"k"$" {print $2; exit}'; }
LEVEL="$(bat_field level)"
STATUS="$(bat_field status)"
HEALTH="$(bat_field health)"
TEMPD="$(bat_field temperature)"

case "${STATUS:-}" in
  1) STATUS_TXT="tidak diketahui" ;;
  2) STATUS_TXT="mengisi daya" ;;
  3) STATUS_TXT="mengosongkan" ;;
  4) STATUS_TXT="tidak mengisi" ;;
  5) STATUS_TXT="penuh" ;;
  *) STATUS_TXT="?" ;;
esac
case "${HEALTH:-}" in
  2) HEALTH_TXT="baik" ;;
  3) HEALTH_TXT="terlalu panas" ;;
  4) HEALTH_TXT="rusak" ;;
  5) HEALTH_TXT="tegangan berlebih" ;;
  7) HEALTH_TXT="terlalu dingin" ;;
  *) HEALTH_TXT="?" ;;
esac

printf '  baterai   : %s%% (%s)\n' "${LEVEL:-?}" "$STATUS_TXT"
printf '  health    : %s (%s)\n' "${HEALTH:-?}" "$HEALTH_TXT"
if [ -n "${TEMPD:-}" ]; then
  printf '  suhu bat  : %s C\n' "$(awk -v t="$TEMPD" 'BEGIN{printf "%.1f", t/10}')"
fi
printf '  suhu CPU  : %s C\n' \
  "$(adb shell 'cat /sys/class/thermal/thermal_zone0/temp' 2>/dev/null | tr -d '\r' | awk '{printf "%.1f", $1/1000}')"
printf '  wifi ip   : %s\n' \
  "$(adb shell ip -4 addr show wlan0 2>/dev/null | awk '/inet /{print $2}' | cut -d/ -f1 | tr -d '\r')"
printf '  ssid      : %s\n' "$(adb shell 'dumpsys wifi | grep -m1 "mWifiInfo" ' 2>/dev/null | tr -d '\r' | cut -c1-80 || true)"

step "Sisi Ubuntu (di dalam chroot)"
# Penting: jangan panggil su_bin/dev_su di sini. `adb shell` meneruskan stdin,
# dan panggilan adb tambahan (untuk mencari path su) akan menghabiskan file
# skrip sebelum perintah chroot sempat membacanya.
SU="$(su_bin)"
adb shell "$SU -c \"chroot $DEVICE_DIR/rootfs /usr/bin/env -i \
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin /bin/sh -s\"" \
  < "$REPO_ROOT/scripts/rootfs/selftest-inside.sh"

c_green "Selftest selesai. Yang GAGAL di atas adalah daftar kerja berikutnya."
