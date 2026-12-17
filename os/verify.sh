#!/usr/bin/env bash
# Verifikasi Citrus OS setelah boot pertama, dari Mac lewat SSH.
#
#   bash os/verify.sh                     # pakai root@192.168.18.50
#   HOST=root@192.168.18.77 bash os/verify.sh
#
# Aman dijalankan berkali-kali: hanya membaca status, tidak mengubah apa pun.
set -uo pipefail
source "$(cd "$(dirname "$0")/.." && pwd)/scripts/lib.sh"

HOST="${HOST:-root@192.168.18.50}"
SSH_KEY="${SSH_KEY:-$HOME/.ssh/id_ed25519_poco}"
SSH=(ssh -i "$SSH_KEY" -o StrictHostKeyChecking=no -o ConnectTimeout=8 -o BatchMode=yes "$HOST")

if ! "${SSH[@]}" true 2>/dev/null; then
  die "tidak bisa SSH ke $HOST. Cek: Wi-Fi tersambung? IP benar? (HOST=root@ip bash os/verify.sh)"
fi

step "Identitas sistem"
"${SSH[@]}" 'echo "  host : $(cat /etc/hostname)"; echo "  kernel: $(uname -r)"; echo "  uptime: $(uptime -p 2>/dev/null || uptime)"'

step "Root filesystem"
"${SSH[@]}" 'df -h / | awk "NR==1||/\\//{printf \"  %-22s %6s %6s %5s\\n\", \$1, \$2, \$4, \$5}"'

step "Kernel: fitur container"
RES=$("${SSH[@]}" 'for f in binfmt_misc; do grep -q binfmt_misc /proc/filesystems && echo "binfmt_misc : ada" || echo "binfmt_misc : TIDAK"; done
for k in PID_NS IPC_NS USER_NS SYSVIPC MEMCG CGROUP_PIDS CGROUP_DEVICE CGROUP_FREEZER; do
  v=$(zcat /proc/config.gz 2>/dev/null | grep -c "^CONFIG_$k=y")
  [ "$v" = "1" ] && echo "$k : y" || echo "$k : TIDAK"
done
echo "box64 handler : $([ -f /proc/sys/fs/binfmt_misc/box64 ] && echo ada || echo belum-terdaftar)"')
printf '%s\n' "$RES" | sed 's/^/  /'

step "s6 services"
# Status asli s6 ada di <service>/supervise/status (biner), bukan
# /run/s6/services. s6-svstat membacanya dengan benar.
"${SSH[@]}" 'for d in /etc/s6/services/*/; do n=$(basename "$d"); printf "  %-14s %s\n" "$n" "$(s6-svstat "$d" 2>/dev/null || echo "-")"; done'

step "Jaringan"
"${SSH[@]}" 'ip -brief addr show 2>/dev/null | grep -v " lo " | sed "s/^/  /"; echo "  route : $(ip route | head -1)"'

step "Baterai (chargeguard)"
"${SSH[@]}" 'for f in capacity status input_suspend; do p=/sys/class/power_supply/battery/$f; [ -r "$p" ] && echo "  $f = $(cat "$p")"; done' 2>/dev/null

step "Layar"
"${SSH[@]}" 'for p in /dev/fb0 /dev/graphics/fb0; do [ -c "$p" ] && echo "  node  : $p"; done
echo "  geometry : $(cat /sys/class/graphics/fb0/virtual_size 2>/dev/null || echo -) $(cat /sys/class/graphics/fb0/bits_per_pixel 2>/dev/null)bpp"
echo "  service  : $(s6-svstat /etc/s6/services/ui 2>/dev/null || echo "-")"
echo "  input    : $(ls /dev/input/event* 2>/dev/null | tr '\n' ' ')$(ls /dev/uinput 2>/dev/null | tr '\n' ' ')"
echo "  state    : $(tr "\n" " " < /run/citrus-ui.state 2>/dev/null || echo -)"'
# Kontrol jarak jauh tanpa adb: `citrus-ui --tap X Y` menyentuh layar lewat
# /dev/uinput. Contoh dari Mac:
#   ssh root@IP '/usr/local/bin/citrus-ui --tap 69 459'
# Kalau tidak yakin koordinat, buka SETELAN lalu tap di layar untuk melihat
# koordinat terakhir di layar dan di /run/citrus-ui.state.
# Foto layar lewat SSH: citrus-ui menulis isi framebuffer ke PPM, host
# mengubahnya jadi PNG. Ini jalur "lihat layar" saat adb tidak tersedia.
if "${SSH[@]}" '/usr/local/bin/citrus-ui --dump /tmp/citrus-screen.ppm' >/dev/null 2>&1; then
  mkdir -p "$BUILD_DIR"
  if "${SSH[@]}" 'cat /tmp/citrus-screen.ppm' > "$BUILD_DIR/phone-screen.ppm" 2>/dev/null; then
    if python3 "$(dirname "$0")/../scripts/ppm2png.py" --scale 2 \
         "$BUILD_DIR/phone-screen.ppm" >/dev/null 2>&1; then
      echo "  foto     : $BUILD_DIR/phone-screen.png"
    fi
  fi
  "${SSH[@]}" 'rm -f /tmp/citrus-screen.ppm' >/dev/null 2>&1 || true
else
  echo "  foto     : tidak bisa (framebuffer belum ada)"
fi

step "Container"
"${SSH[@]}" 'command -v podman >/dev/null && echo "  podman : $(podman --version)" || echo "  podman : TIDAK ADA"
command -v docker >/dev/null && echo "  docker : shim -> $(readlink -f "$(command -v docker)")" || echo "  docker : belum ada"'
echo
echo "  Uji jalan container (butuh image alpine sudah ada):"
"${SSH[@]}" 'timeout 120 podman run --rm --network host alpine uname -m 2>&1 | tail -3 | sed "s/^/    /"' || true

echo
c_green "Verifikasi selesai. Baris yang menyebut TIDAK/gagal perlu diperbaiki sebelum lanjut."
