#!/usr/bin/env bash
# Render layar Citrus (desktop + boot splash) TANPA QEMU, untuk iterasi desain.
# Mengkompilasi os/ui/citrus-ui.c asli lewat os/ui/preview.c, menggambar ke
# buffer memori untuk ukuran layar HP (1080x2340) dan VM (1280x800), lalu
# mengubah PPM -> PNG di host. Hasil: build/preview/*.png
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p build/preview
docker run --rm --platform linux/arm64 -v "$PWD":/w -w /w debian:bookworm bash -c '
set -e
apt-get update -qq >/dev/null 2>&1
apt-get install -y -qq gcc libc6-dev >/dev/null 2>&1
echo citrusos > /etc/hostname
# Tiruan lingkungan HP supaya kartu status tidak kosong di pratinjau.
mkdir -p /etc/s6/services/a /etc/s6/services/b /etc/s6/services/c
printf "#!/bin/sh\necho podman version 4.3.1\n" > /usr/local/bin/podman
chmod +x /usr/local/bin/podman
gcc -O2 -Wall -Wextra -o /tmp/ui-preview os/ui/preview.c
/tmp/ui-preview 1280 800 build/preview/desktop-vm.ppm
/tmp/ui-preview 1080 2340 build/preview/desktop-hp.ppm
/tmp/ui-preview 1280 800 build/preview/boot-vm.ppm boot 45 "MENYIAPKAN LAYANAN"
/tmp/ui-preview 1080 2340 build/preview/boot-hp.ppm boot 45 "MENYIAPKAN LAYANAN"
/tmp/ui-preview 1280 800 build/preview/term-vm.ppm term
/tmp/ui-preview 1080 2340 build/preview/term-hp.ppm term
/tmp/ui-preview 1280 800 build/preview/settings-vm.ppm settings
/tmp/ui-preview 1080 2340 build/preview/settings-hp.ppm settings
'

python3 scripts/ppm2png.py --scale 2 build/preview/desktop-vm.ppm build/preview/boot-vm.ppm build/preview/term-vm.ppm build/preview/settings-vm.ppm
python3 scripts/ppm2png.py --scale 3 build/preview/desktop-hp.ppm build/preview/boot-hp.ppm build/preview/term-hp.ppm build/preview/settings-hp.ppm
ls -l build/preview/*.png
