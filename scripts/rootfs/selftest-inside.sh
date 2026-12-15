#!/system/bin/sh
# Dijalankan DI DALAM chroot Ubuntu oleh scripts/45-selftest.sh
# Semua yang diuji di sini adalah hal yang biasanya "kelihatan rusak" di HP Linux:
# DNS, internet keluar, disk, memori, dan status service.
set -u

echo "hostname : $(cat /etc/hostname 2>/dev/null)"
echo "kernel   : $(uname -srm)"
echo "uptime   : $(cut -d. -f1 /proc/uptime 2>/dev/null) detik"
echo "disk /   : $(df -h / | awk 'NR==2{printf "%s terpakai dari %s (%s)", $3, $2, $5}')"
echo "memori   : $(free -m | awk 'NR==2{printf "%s MB dipakai / %s MB total", $3, $2}')"

echo "--- DNS ---"
if getent hosts archive.ubuntu.com >/dev/null 2>&1; then
  echo "OK  : $(getent hosts archive.ubuntu.com | head -1)"
else
  echo "GAGAL: resolusi DNS tidak jalan (cek /etc/resolv.conf)"
fi

echo "--- internet keluar (HTTPS) ---"
CODE=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 https://connectivity-check.ubuntu.com/ 2>/dev/null)
if [ "$CODE" = "204" ]; then
  echo "OK  : connectivity-check.ubuntu.com -> HTTP $CODE"
else
  echo "GAGAL: HTTP ${CODE:-timeout} (firewall / DNS / routing)"
fi

echo "--- repository Ubuntu ---"
CODE=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 https://ports.ubuntu.com/ubuntu-ports/dists/noble/Release 2>/dev/null)
if [ "$CODE" = "200" ]; then
  echo "OK  : ports.ubuntu.com -> HTTP $CODE"
else
  echo "GAGAL: HTTP ${CODE:-timeout} (apt update akan gagal)"
fi

echo "--- service s6 ---"
for s in /etc/s6/services/*; do
  [ -d "$s" ] || continue
  printf '%-10s: %s\n' "$(basename "$s")" "$(/usr/bin/s6-svstat "$s" 2>&1)"
done

echo "--- waktu ---"
date
