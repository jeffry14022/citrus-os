#!/system/bin/sh
# Dijalankan Magisk pada late_start service: root aktif, /data sudah terbuka.
# Log: /data/local/ubuntu/logs/boot.log
BASE=/data/local/ubuntu
mkdir -p "$BASE/logs" 2>/dev/null

for _ in $(seq 1 30); do
  [ -x "$BASE/bin/start.sh" ] && break
  sleep 2
done

"$BASE/bin/start.sh" >> "$BASE/logs/boot.log" 2>&1
