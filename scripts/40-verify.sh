#!/usr/bin/env bash
# Verifikasi: server benar-benar melayani SSH dari jaringan.
set -euo pipefail
source "$(dirname "$0")/lib.sh"

require_device

step "Cari IP Wi-Fi HP"
IP="$(adb shell ip -4 addr show wlan0 2>/dev/null | awk '/inet /{print $2}' | cut -d/ -f1 | tr -d '\r' | head -1)"
[ -n "$IP" ] || die "HP tidak punya IP di wlan0. Pastikan Wi-Fi tersambung."
c_green "IP: $IP"

step "Tes port 22"
OK=0
for i in 1 2 3 4 5; do
  if nc -z -G 3 "$IP" 22 >/dev/null 2>&1; then OK=1; break; fi
  sleep 2
done
[ "$OK" -eq 1 ] || { c_red "Port 22 tidak terbuka."; c_dim "Cek: make status"; exit 1; }
c_green "Port 22 terbuka."

step "Banner SSH"
nc -G 3 "$IP" 22 </dev/null | head -1 || true

CRED="$BUILD_DIR/admin-credentials.txt"
printf '\nLogin dari Mac:\n'
printf '  ssh %s@%s\n' "$ADMIN_USER" "$IP"
if [ -f "$CRED" ]; then
  printf '  password: %s\n' "$(awk -F= '/^password=/{print $2}' "$CRED")"
fi

step "Status proses di HP"
dev_su "$DEVICE_DIR/bin/status.sh" || true
