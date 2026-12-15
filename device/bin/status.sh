#!/system/bin/sh
# Ringkasan status server di HP.
set -u
BASE=/data/local/ubuntu
LOG=$BASE/logs/server.log

if pidof s6-svscan >/dev/null 2>&1; then
  echo "status   : JALAN"
else
  echo "status   : MATI"
fi

echo "--- proses ---"
ps -A 2>/dev/null | grep -E 's6-svscan|sshd' | grep -v grep
echo "--- port listen ---"
# toybox: `netstat -l` tidak selalu menyaring, jadi saring LISTEN eksplisit.
netstat -tln 2>/dev/null | grep LISTEN | grep -E ':(22|80|443) ' || echo "(tidak ada port 22/80/443)"
echo "--- memori (MB) ---"
free -m 2>/dev/null | head -3
echo "--- log terakhir ---"
tail -n 10 "$LOG" 2>/dev/null || echo "(belum ada log)"
