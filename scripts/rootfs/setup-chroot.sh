#!/bin/bash
# Dijalankan DI DALAM rootfs target (chroot), sebagai root.
# Env: ADMIN_USER, ADMIN_PASSWORD, SERVER_HOST, TZ_NAME, UBUNTU_VERSION
set -euo pipefail

export DEBIAN_FRONTEND=noninteractive

# Hindari peringatan "_apt sandbox" di chroot.
echo 'APT::Sandbox::User "root";' > /etc/apt/apt.conf.d/99sandbox
echo 'Acquire::Retries "3";'      > /etc/apt/apt.conf.d/99retries

PACKAGES=(
  openssh-server openssh-sftp-server
  s6 sudo
  ca-certificates curl wget git
  nano less htop tmux rsync
  unzip zip file jq
  procps iproute2 iputils-ping dnsutils net-tools iptables
  tzdata locales
  python3 python3-pip python3-venv sqlite3
  bash-completion
)

echo "==> apt update"
# Pastikan universe aktif (s6, dll ada di universe).
if [ -f /etc/apt/sources.list.d/ubuntu.sources ]; then
  sed -i 's/^Components:.*/Components: main restricted universe multiverse/' \
    /etc/apt/sources.list.d/ubuntu.sources
else
  sed -i -E 's/^(deb .*)(main|universe)[^#]*$/\1main restricted universe multiverse/' \
    /etc/apt/sources.list
fi
apt-get update -qq

echo "==> pasang paket dasar"
apt-get install -y --no-install-recommends "${PACKAGES[@]}"

echo "==> konfigurasi sistem"
echo "$SERVER_HOST" > /etc/hostname
cat > /etc/hosts <<EOF
127.0.0.1   localhost
127.0.1.1   $SERVER_HOST
::1         localhost ip6-localhost ip6-loopback
EOF

ln -snf "/usr/share/zoneinfo/$TZ_NAME" /etc/localtime
echo "$TZ_NAME" > /etc/timezone

sed -i 's/^# *en_US.UTF-8 UTF-8/en_US.UTF-8 UTF-8/' /etc/locale.gen
sed -i 's/^# *id_ID.UTF-8 UTF-8/id_ID.UTF-8 UTF-8/' /etc/locale.gen
locale-gen >/dev/null
echo 'LANG=en_US.UTF-8' > /etc/default/locale

echo "==> user $ADMIN_USER"
if ! id "$ADMIN_USER" >/dev/null 2>&1; then
  useradd -m -s /bin/bash -G sudo,users "$ADMIN_USER"
fi
echo "$ADMIN_USER:$ADMIN_PASSWORD" | chpasswd
passwd -l root >/dev/null

echo "==> sshd"
mkdir -p /etc/ssh/sshd_config.d
cat > /etc/ssh/sshd_config.d/10-server.conf <<EOF
# Dibuat oleh kit OS Poco M3. Port default 22.
Port 22
PermitRootLogin no
PasswordAuthentication yes
KbdInteractiveAuthentication no
UseDNS no
X11Forwarding no
AllowUsers $ADMIN_USER
MaxAuthTries 4
LoginGraceTime 20
ClientAliveInterval 60
ClientAliveCountMax 3
EOF

# Host key tetap dibuat saat boot pertama oleh /opt/server/boot.sh (ssh-keygen -A),
# supaya tiap device punya key sendiri.

echo "==> payload (boot.sh, s6 service, dsb)"
cp -a /tmp/payload/. /
rm -rf /tmp/payload
chown -R 0:0 /opt/server /etc/s6
chmod 0755 /opt/server/boot.sh /opt/server/shutdown.sh /etc/s6/services/sshd/run
mkdir -p /var/log/s6 /run/sshd

echo "==> DNS sementara (ditimpa start.sh dengan DNS Android)"
printf 'nameserver 1.1.1.1\nnameserver 8.8.8.8\n' > /etc/resolv.conf

echo "==> apt clean"
apt-get -y autoremove --purge >/dev/null
apt-get clean

echo "==> rootfs siap"
