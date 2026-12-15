# 04 — Menjadikan server ini berguna (dan aman)

## 1. Kunci SSH: pakai key, matikan password

Dari Mac:

```bash
ssh-keygen -t ed25519 -C "mac->poco-m3"      # kalau belum punya
ssh-copy-id -p 22 admin@<ip-hp>
```

Lalu di HP:

```bash
ssh admin@<ip-hp>
sudo tee /etc/ssh/sshd_config.d/20-key-only.conf >/dev/null <<'EOF'
PasswordAuthentication no
PubkeyAuthentication yes
PermitRootLogin no
EOF
sudo s6-svscanctl -a /etc/s6/services
```

Simpan password `admin` di tempat aman sebagai cadangan darurat (kalau key hilang,
kamu masih bisa masuk lewat adb: `adb shell '/debug_ramdisk/su -c /data/local/ubuntu/bin/start.sh'`,
lalu balikkan config).

## 2. Jangan buka ke internet

Jangan port-forward 22 di router. Untuk akses dari luar rumah, pasang **Tailscale**
dengan mode userspace (tidak butuh `/dev/net/tun` yang sering bermasalah di Android):

```bash
curl -fsSL https://tailscale.com/install.sh | sh
sudo tailscaled --tun=userspace-networking --socks5-server=localhost:1055 >/dev/null 2>&1 &
sudo tailscale up --ssh
```

Kalau Tailscale dianggap terlalu berat, alternatif: WireGuard di router rumah, bukan di HP.

`ufw`/`fail2ban` di sini kurang cocok: keduanya butuh modul netfilter yang tidak lengkap
di kernel Android. Pertahanan yang efektif: **key-only SSH + Tailscale + jangan expose**.

## 3. Contoh beban kerja yang realistis

**Web server ringan**

```bash
sudo apt install -y nginx
sudo mkdir -p /etc/s6/services/nginx
sudo tee /etc/s6/services/nginx/run >/dev/null <<'EOF'
#!/bin/sh
exec /usr/sbin/nginx -g 'daemon off;'
EOF
sudo chmod +x /etc/s6/services/nginx/run
sudo s6-svscanctl -a /etc/s6/services
curl -I localhost
```

**Python app** (PEP 668 — wajib venv)

```bash
sudo apt install -y python3-venv
python3 -m venv ~/app && . ~/app/bin/activate
pip install fastapi uvicorn
```

Jalankan sebagai service s6 dengan `exec /home/admin/app/bin/uvicorn main:app --host 0.0.0.0 --port 8000`.

**Bot / worker Node.js**

```bash
curl -fsSL https://deb.nodesource.com/setup_22.x | sudo -E bash -
sudo apt install -y nodejs
```

**PostgreSQL** (tanpa systemd, jalankan langsung)

```bash
sudo apt install -y postgresql
sudo -u postgres /usr/lib/postgresql/*/bin/pg_ctl -D /var/lib/postgresql/*/main \
  -o "-c config_file=/etc/postgresql/*/main/postgresql.conf" start
```

Atau lebih rapi: bungkus jadi service s6 dengan `pg_ctl ... start -w` di `run`.

**Samba** (file share untuk LAN)

```bash
sudo apt install -y samba
# edit /etc/samba/smb.conf, lalu:
sudo mkdir -p /etc/s6/services/smbd
printf '#!/bin/sh\nexec /usr/sbin/smbd -F --no-process-group\n' | sudo tee /etc/s6/services/smbd/run
sudo chmod +x /etc/s6/services/smbd/run && sudo s6-svscanctl -a /etc/s6/services
```

**Syncthing**

```bash
sudo apt install -y syncthing
syncthing --no-browser --gui-address=0.0.0.0:8384   # bungkus dengan s6
```

## 4. Update sistem

Tidak ada `unattended-upgrades` (butuh systemd timer). Jadwalkan manual:

```bash
sudo apt update && sudo apt -y upgrade
```

Kalau ada kernel/`linux-image` di daftar upgrade: **jangan** dipasang — kernelnya
milik Android, bukan rootfs. Aman untuk paket userland saja.

## 5. Backup

```bash
make backup      # hentikan server → tar ke /sdcard → tarik ke Mac → start lagi
```

Yang ikut ter-backup: seluruh rootfs termasuk `/home`, config, database. Ukurannya
besar (~1 GB) tapi restore-nya sederhana: extract ke `/data/local`.

Backup ringan (hanya data):

```bash
ssh admin@<ip> 'sudo tar czf - /etc /home /var/lib/postgresql' > data-backup.tgz
```

## 6. Cek kesehatan rutin

```bash
ssh admin@<ip> 'uptime; free -m; df -h /; sudo s6-svstat /etc/s6/services/*'
```

`df -h /` penting: rootfs ada di partisi `/data` HP yang juga dipakai Android.
Sisakan minimal 2 GB bebas supaya Android tidak rewel.
