#!/bin/sh
# PID-supervisor di dalam rootfs. Dijalankan oleh /data/local/ubuntu/bin/start.sh
set -eu
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export LANG=${LANG:-en_US.UTF-8}

cd /
mkdir -p /run/sshd /var/log/s6

# Host key SSH dibuat sekali per device (bukan dibagi lewat image).
if [ ! -f /etc/ssh/ssh_host_ed25519_key ]; then
  ssh-keygen -A >/dev/null 2>&1
fi

# s6-svscan berjalan di foreground dan mengawasi semua service di /etc/s6/services.
exec /usr/bin/s6-svscan /etc/s6/services
