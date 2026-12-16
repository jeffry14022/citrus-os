# 10 — Meja uji QEMU: menguji Citrus OS tanpa menyentuh HP

Sebelum dokumen ini ada, setiap kegagalan boot berarti: flash HP → lihat layar →
pulihkan Android → tebak penyebab. Satu putaran bisa 10 menit dan hasilnya cuma
satu bit informasi ("hidup" / "tidak").

Sekarang lapisan OS diuji dulu di QEMU. HP hanya dipakai untuk hal yang memang
tidak bisa ditiru mesin: **binary kernel Qualcomm** dan **driver Wi-Fi**.

## Yang ditiru, dan yang tidak

| Bagian | Di QEMU | Keterangan |
|---|---|---|
| Pencarian partisi | **sama** | disk GPT dengan partisi bernama `userdata`, `cache`, `persist`; init mencari `PARTNAME=` di sysfs, persis seperti di HP |
| Initramfs | **sama** | `os/initramfs/init` + busybox statis yang sama |
| Rootfs | **sama** | `build/os/userdata-citrus.img` (ext4, `/citrus/rootfs`) |
| PID 1 / service | **sama** | `os/overlay/usr/sbin/init` → s6 → sshd, chargeguard |
| Container | **sama** | podman + crun + overlay di dalam VM |
| Kernel | **beda** | kernel arm64 generik Debian 6.1; kernel Qualcomm (stok maupun kita) tidak bisa boot di mesin `virt` |
| Wi-Fi | **tidak diuji** | butuh driver + firmware + wlan0; service `wifi` akan gagal dengan sopan |

Artinya: kalau QEMU gagal, itu bug **skrip/rootfs** kita dan tidak perlu
menyentuh HP. Kalau QEMU lolos tetapi HP diam, tersangka menyempit ke binary
kernel / DTB / cmdline.

## Pemakaian

```bash
bash scripts/28-vm-os.sh              # boot, uji, matikan sendiri
bash scripts/28-vm-os.sh --rebuild    # rakit ulang disk VM (setelah rootfs baru)
bash scripts/28-vm-os.sh --disk-only  # hanya rakit disk, tidak boot
WAIT=900 bash scripts/28-vm-os.sh     # batas waktu boot
```

Hasil bisa dibaca langsung di terminal; log lengkap di `build/vm/serial.log`.

## Apa yang dicetak service uji

Service `vmtest` (hanya ada di VM, lihat `os/vm/vmtest/run`) mencetak ke console
serial:

```
########## CITRUS-VM-MULAI ##########
uname   : Linux 6.1.0-58-arm64
hostname: citrusos
pid1    : s6-svscan
rootfs  : /dev/vda1 ext4
services: chargeguard sshd vmnet vmtest wifi
docker  : ...
podman  : podman version ...
net     : eth0=10.0.2.15/24
sshd    : LISTEN
cgroup  : v1 (cpu cpuacct ...)
--- uji container (podman) ---
CITRUS-CONTAINER-OK
--- uji shim docker ---
CITRUS-DOCKER-SHIM-OK
########## CITRUS-VM-SELESAI ##########
```

`scripts/28-vm-os.sh` membaca log itu dan mencetak tabel OK/GAGAL, sehingga satu
perintah menjawab: initramfs jalan? rootfs ter-mount? s6 hidup? sshd listen?
podman bisa menarik dan menjalankan image?

## SSH dari host

QEMU meneruskan port host 2222 ke port 22 di VM:

```bash
ssh -p 2222 -i ~/.ssh/id_ed25519_poco root@127.0.0.1
```

Jadi bug di service bisa dijelajahi interaktif, bukan cuma dari log.

## Kernel VM

`build/vm/vmlinuz` diambil dari paket Debian (`linux-image-*-arm64`):

```bash
docker run --rm -v "$PWD/build/vm":/out --platform linux/amd64 debian:bookworm bash -c '
apt-get update -qq; dpkg --add-architecture arm64; apt-get update -qq
P=$(apt-cache depends linux-image-arm64 | sed -n "s/.*Depends: //p" | head -1 | tr -d " ")
cd /out && apt-get download "$P"
dpkg-deb -x linux-image-*.deb /tmp/k && cp /tmp/k/boot/vmlinuz-* /out/vmlinuz'
```

## Batas kejujuran

QEMU tidak membuktikan kernel kita boot. Yang dibuktikan: **userspace Citrus OS
lengkap dan benar**. Untuk kernel, satu-satunya alat ukur tetap HP, dan di sana
pembeda hasilnya sudah dicatat di `docs/09-boot-uji.md` (ABL menolak < 15 s,
mati, atau jejak `CITRUS-BOOT` di ekor `cache`).
