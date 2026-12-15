#!/system/bin/sh
# Bootstrap Ubuntu — dijalankan otomatis oleh init sebagai root (u:r:magisk:s0)
# setiap boot, lewat device/overlay/ubuntu.rc yang ditanam di ramdisk boot.img.
#
# Fungsi:
#   1. Mengizinkan `adb shell` (uid 2000) memakai su tanpa dialog.
#   2. Memasang rootfs + Magisk module bila payload ada di /data/local/tmp.
#   3. Menyalakan Ubuntu lewat `su` (konteks magiskd).
#
# Kenapa lewat `su` dan bukan langsung: proses yang dijalankan langsung oleh
# `exec` di init.rc ikut dibunuh init (cgroup cleanup) saat perintahnya selesai —
# gejalanya "Server listening" lalu "Received signal 15". Proses yang lahir dari
# magiskd (lewat su) tidak dibunuh, jadi server tetap hidup setelah skrip selesai.
#
# Log: /data/local/tmp/ubuntu-bootstrap.log
# Skrip ini idempoten: aman dijalankan setiap boot.

LOG=/data/local/tmp/ubuntu-bootstrap.log
BASE=/data/local/ubuntu
PAY=/data/local/tmp/ubuntu-device
TAR=/data/local/tmp/ubuntu-rootfs.tar.gz
MOD=/data/adb/modules/ubuntu-server

# rotasi sederhana supaya log tidak tumbuh tanpa batas
if [ -f "$LOG" ] && [ "$(wc -c <"$LOG" 2>/dev/null || echo 0)" -gt 65536 ]; then
  mv -f "$LOG" "$LOG.1"
fi

exec >>"$LOG" 2>&1
chmod 0644 "$LOG" 2>/dev/null || true

echo
echo "=== $(date '+%Y-%m-%d %H:%M:%S') boot ==="
echo "uid=$(id -u) selinux=$(cat /proc/self/attr/current 2>/dev/null)"

# /data harus benar-benar siap sebelum menyentuh /data/adb
i=0
while [ ! -d /data/adb ] && [ $i -lt 60 ]; do
  sleep 1
  i=$((i + 1))
done
if [ ! -d /data/adb ]; then
  echo "FATAL: /data/adb tidak muncul; bootstrap berhenti"
  exit 1
fi

# ---------------------------------------------------------------- 1. izin su
MAGISK=""
for c in /debug_ramdisk/magisk /sbin/magisk /data/adb/magisk/magisk64; do
  if [ -x "$c" ]; then
    MAGISK=$c
    break
  fi
done
echo "magisk=$MAGISK"

if [ -n "$MAGISK" ]; then
  # policy: 0=query 1=deny 2=allow 3=restrict ; until=0 berarti permanen
  if "$MAGISK" --sqlite \
    "INSERT OR REPLACE INTO policies(uid,policy,until,logging,notification) VALUES(2000,2,0,1,1);"
  then
    echo "su untuk uid 2000 (adb shell): diizinkan"
  else
    echo "PERINGATAN: gagal menulis kebijakan su"
  fi
  "$MAGISK" --sqlite "SELECT uid,policy FROM policies;" 2>&1 | sed 's/^/    policy /'
fi

# ------------------------------------------------- 2. deploy rootfs (sekali)
if [ -f "$PAY/deploy.sh" ] && [ -f "$TAR" ]; then
  if [ -x "$BASE/rootfs/bin/bash" ] && [ -f "$MOD/module.prop" ]; then
    echo "rootfs + module sudah terpasang, deploy dilewati"
  else
    echo "--- deploy.sh mulai ---"
    sh "$PAY/deploy.sh" "$TAR"
    echo "--- deploy.sh selesai (rc=$?) ---"
  fi
else
  echo "payload tidak lengkap (deploy.sh/tarball tidak ada), deploy dilewati"
fi

# --------------------------------------------------------- 3. nyalakan Ubuntu
# Dilewatkan `su` supaya proses chroot lahir dari magiskd (tidak dibunuh init).
SU=/debug_ramdisk/su
[ -x "$SU" ] || SU=/sbin/su

start_ubuntu() {
  if [ -x "$BASE/bin/start.sh" ]; then
    if [ -x "$SU" ]; then
      "$SU" -c "sh $BASE/bin/start.sh"
      echo "start via su rc=$?"
    else
      sh "$BASE/bin/start.sh"
      echo "start langsung rc=$?"
    fi
  else
    echo "start.sh belum terpasang"
  fi
}

start_ubuntu

# Kalau chroot belum hidup (mis. modul baru dipasang pada boot ini), coba sekali lagi.
sleep 5
if pidof s6-svscan >/dev/null 2>&1; then
  echo "s6-svscan hidup: $(pidof s6-svscan)"
else
  echo "s6-svscan belum hidup, coba start ulang"
  start_ubuntu
fi

echo "=== bootstrap selesai ==="
