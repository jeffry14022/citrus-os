#!/system/bin/sh
# Nyalakan Ubuntu chroot. Aman dipanggil berkali-kali.
set -u
BASE=/data/local/ubuntu
CHROOT=$BASE/rootfs
LOG=$BASE/logs/server.log

[ -x "$CHROOT/usr/sbin/sshd" ] || { echo "rootfs belum ada di $CHROOT (jalankan make deploy)"; exit 1; }

if pidof s6-svscan >/dev/null 2>&1; then
  echo "Ubuntu sudah jalan."
  exit 0
fi

mkdir -p "$BASE/logs"
[ -f "$LOG" ] && mv -f "$LOG" "$LOG.1"

is_mounted() { grep -qs " $1 " /proc/mounts; }

# Bind mount yang dibutuhkan userland Linux.
mkdir -p "$CHROOT/proc" "$CHROOT/sys" "$CHROOT/dev/pts"
is_mounted "$CHROOT/proc"    || mount -t proc  proc  "$CHROOT/proc"
is_mounted "$CHROOT/sys"     || mount -t sysfs sysfs "$CHROOT/sys"
is_mounted "$CHROOT/dev"     || mount -o bind /dev    "$CHROOT/dev"
is_mounted "$CHROOT/dev/pts" || mount -t devpts devpts "$CHROOT/dev/pts"

# DNS Android (per-interface), fallback publik.
DNS=$(getprop net.dns1 2>/dev/null)
[ -n "${DNS:-}" ] || DNS=1.1.1.1
printf 'nameserver %s\nnameserver 1.1.1.1\n' "$DNS" > "$CHROOT/etc/resolv.conf"

# Matikan Wi-Fi power save (tidak persisten, jadi diulang tiap start).
iw dev wlan0 set power_save off 2>/dev/null || true

# Tailscale (dan proses root lain) menandai socket dengan fwmark 0x80000. Di
# Android tabel "main" sengaja tanpa default route, jadi paket bertanda itu
# hanya melihat subnet lokal -> "network is unreachable". Tambahkan default
# route dari tabel wlan0 (1030) ke tabel main supaya tailscaled bisa konek.
GW=$(ip route show table 1030 2>/dev/null | awk '/^default/{print $3; exit}')
[ -n "${GW:-}" ] && ip route replace default via "$GW" dev wlan0 table main 2>/dev/null || true

# Direktori state Tailscale (dibuat dulu supaya service s6 tidak gagal).
mkdir -p "$CHROOT/var/lib/tailscale" "$CHROOT/run/tailscale"

# binfmt_misc: kernel MIUI mematikannya; kalau memakai kernel kustom (docs/08),
# mount di sini supaya box64 bisa menjadi "penerjemah" ELF x86_64 (Wine/MT5).
if mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc 2>/dev/null \
   || [ -d /proc/sys/fs/binfmt_misc ]; then
  if [ ! -e /proc/sys/fs/binfmt_misc/box64 ]; then
    printf ':box64:M::\\x7fELF\\x02\\x01\\x01\\x00\\x00\\x00\\x00\\x00\\x00\\x00\\x00\\x00\\x02\\x00\\x3e\\x00:\\xff\\xff\\xff\\xff\\xff\\xff\\xff\\x00\\xff\\xff\\xff\\xff\\xff\\xff\\xff\\xff\\xfe\\xff\\xff\\xff:/usr/bin/box64:P' \
      > /proc/sys/fs/binfmt_misc/register 2>/dev/null || true
  fi
fi

CMD="chroot $CHROOT /usr/bin/env -i HOME=/root TERM=xterm LANG=en_US.UTF-8 PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin /opt/server/boot.sh"

# Lepas dari sesi adb/Magisk supaya tidak ikut mati.
if command -v setsid >/dev/null 2>&1; then
  setsid nohup $CMD >>"$LOG" 2>&1 &
else
  nohup $CMD >>"$LOG" 2>&1 &
fi

sleep 3
if pidof s6-svscan >/dev/null 2>&1; then
  echo "Ubuntu jalan. Port yang listen:"
  netstat -tln 2>/dev/null | grep -E ':(22|80|443)\b' || true
else
  echo "GAGAL start. 30 baris terakhir $LOG:"
  tail -n 30 "$LOG" 2>/dev/null
  exit 1
fi
