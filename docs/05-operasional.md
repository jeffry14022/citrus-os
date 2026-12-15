# 05 — Operasional 24/7: baterai, thermal, jaringan

HP sebagai server punya tiga musuh: **baterai kembung**, **panas**, dan **Wi-Fi tidur**.
Ketiganya bisa dikendalikan.

## 1. Baterai: jangan charge 100% terus-menerus

Ini penyebab kematian paling umum untuk "HP jadi server". Baterai Li-ion yang ditahan
di 100% sambil terus di-charge akan menggelembung dalam hitungan bulan.

**Solusi yang dipakai kit ini: service `chargeguard`** (sudah terpasang, jalan
otomatis lewat s6). Ia menjaga kapasitas di jendela **72–80%** dengan memakai saklar
input charging milik driver baterai:

```sh
/sys/class/power_supply/battery/input_suspend
# 1 = arus masuk diputus (HP jalan dari baterai), 0 = mengisi lagi
```

Logika di `scripts/rootfs/payload/etc/s6/services/chargeguard/run`:

| Kapasitas | Aksi |
|---|---|
| ≥ 80% | `input_suspend=1` → berhenti mengisi |
| ≤ 72% | `input_suspend=0` → mengisi lagi |
| service dihentikan | `finish` mengembalikan `input_suspend=0` |

Cek dari Mac:

```bash
adb shell '/debug_ramdisk/su -c "S=/sys/class/power_supply/battery; echo cap=$(cat $S/capacity) susp=$(cat $S/input_suspend) status=$(cat $S/status)"'
# contoh: cap=80 susp=1 status=Discharging   <- benar, sedang menahan charge
adb shell '/debug_ramdisk/su -c "tail -5 /data/local/ubuntu/logs/server.log"'
```

Kalau nanti ingin kontrol lebih halus (arus, suhu, jadwal), modul Magisk **ACC**
bisa dipakai sebagai pengganti — ACC memakai mekanisme `input_suspend` yang sama di
perangkat ini:

```bash
adb shell '/debug_ramdisk/su -c acc -s pause=80 resume=70'
```

Alternatif kalau tidak mau otomatis:

- Cabut charger setiap kali sudah 80% (manual, tapi efektif)
- Pakai charger daya kecil (5V/1A) agar arus masuk minimal
- Jangan simpan HP di atas kasur/bantal saat charging

Tanda baterai bermasalah: punggung HP menggembung, layar terangkat, kapasitas drop
drastis. Kalau sudah begitu, ganti baterai **sebelum** dipakai 24/7 lagi.

Catatan: baterai 6000 mAh + konsumsi 3–8 W membuat HP ini berfungsi sebagai **UPS** —
listrik mati, server tetap hidup 1–2 hari.

## 2. Thermal: jangan pasang GUI

Tanpa kipas, SD662 akan throttle. Strateginya: beban ringan & konstan.

- Tidak ada desktop/GUI di rootfs (kit ini memang headless)
- Hindari kompilasi besar (`gcc` proyek besar) — kerjakan di Mac, deploy hasilnya
- Kalau perlu beban berat sementara: taruh HP di permukaan keras, jangan di kasur
- Cek suhu:
  ```bash
  adb shell 'cat /sys/class/thermal/thermal_zone0/temp'
  ```
  (nilai dalam milli-°C; 40000 = 40 °C. Di atas 60 °C mulai throttle.)
- Batasi proses berat ke core efisien:
  ```bash
  taskset -c 0-3 <perintah>     # 4 core Silver, lebih dingin
  ```

## 3. Wi-Fi: matikan power save & jaga tetap nyala

Latency SSH yang naik-turun biasanya karena Wi-Fi power save.

```bash
adb shell '/debug_ramdisk/su -c "iw dev wlan0 set power_save off"'   # hilang setelah reboot
```

Agar tetap mati saat boot, tambahkan ke `/data/local/ubuntu/bin/start.sh` (baris setelah
penulisan `resolv.conf`):

```sh
iw dev wlan0 set power_save off 2>/dev/null || true
```

Juga:

```bash
adb shell settings put global wifi_sleep_policy 2     # Wi-Fi tetap aktif saat layar mati
adb shell settings put global stay_on_while_plugged_in 3
adb shell svc power stayon true                        # layar boleh mati, CPU tidak tidur
```

Pastikan Wi-Fi router memberi **IP statis / DHCP reservation** untuk HP ini, supaya
`ssh admin@<ip>` tidak berubah-ubah. Di router, cari MAC HP lewat:

```bash
adb shell 'ip link show wlan0 | grep link/ether'
```

## 3b. Akses dari luar rumah: Tailscale

IP `192.168.18.x` hanya berlaku di rumah. Untuk akses dari mana saja, chroot ini
menjalankan **Tailscale** sebagai service s6 (`/etc/s6/services/tailscaled`).

```bash
# status & IP tailscale
adb shell '/debug_ramdisk/su -c "chroot /data/local/ubuntu/rootfs /opt/tailscale/tailscale status"'

# login pertama (sekali saja): buka URL yang muncul di browser, setujui node "poco-ubuntu"
adb shell '/debug_ramdisk/su -c "chroot /data/local/ubuntu/rootfs /opt/tailscale/tailscale up --accept-dns=false --hostname=poco-ubuntu --netfilter-mode=off"'
```

`--netfilter-mode=off` **wajib** di Android: kernel MIUI tidak punya backend
`nf_tables` yang cocok dengan `iptables` di Ubuntu, sehingga tailscaled gagal
`Could not fetch rule set generation id: Invalid argument` lalu berhenti. Kita
tidak memakai subnet router / exit node, jadi aturan netfilter memang tidak perlu.

Dua jebakan yang sudah dipecahkan dan **jangan dihapus**:

1. **`CONFIG_BINFMT_MISC` mati di kernel MIUI** — tidak ada hubungannya dengan Tailscale,
   tapi ini sebabnya Wine/box64 (dan Docker) tidak bisa menjalankan proses x86_64.
2. **fwmark `0x80000`**: tailscaled menandai socket control-nya dengan mark itu. Di
   Android, tabel routing `main` sengaja dibiarkan tanpa default route, sehingga
   tailscaled menjawab `network is unreachable`. `start.sh` menambahkan default route
   dari tabel `wlan0` (1030) ke `main` setiap boot:

   ```sh
   GW=$(ip route show table 1030 | awk '/^default/{print $3; exit}')
   ip route replace default via "$GW" dev wlan0 table main
   ```

Setelah login, dari Mac:

```bash
ssh admin@100.x.y.z     # IP tailscale node poco-ubuntu
```

`--accept-dns=false` dipakai supaya tailscaled tidak menimpa `/etc/resolv.conf` yang
sudah diisi DNS Android oleh `start.sh`.

## 4. Tambah swap (opsional, membantu 4 GB RAM)

```bash
adb shell '/debug_ramdisk/su -c "dd if=/dev/zero of=/data/local/ubuntu/swapfile bs=1M count=2048"'
adb shell '/debug_ramdisk/su -c "mkswap /data/local/ubuntu/swapfile"'
adb shell '/debug_ramdisk/su -c "swapon /data/local/ubuntu/swapfile"'
```

Tambahkan baris `swapon` yang sama ke `start.sh` agar aktif setiap boot. Jangan lebih
dari 2 GB: flash HP tidak suka write berlebihan.

## 5. Pastikan auto-start bekerja

```bash
adb reboot
# tunggu ~60 detik
make verify
```

Kalau gagal, cek:

```bash
adb shell '/debug_ramdisk/su -c "cat /data/local/ubuntu/logs/boot.log"'
adb shell '/debug_ramdisk/su -c "ls /data/adb/modules/ubuntu-server"'
```

`service.sh` harus ada dan executable. Kalau Magisk menandai module bermasalah, akan ada
file `disable` di folder module — hapus lalu reboot.

## 6. Rutinitas perawatan

| Frekuensi | Aksi |
|---|---|
| Harian | `make status` (atau `uptime` via SSH) |
| Mingguan | `sudo apt update && sudo apt -y upgrade` |
| Mingguan | cek suhu & `df -h /` |
| Bulanan | `make backup`, cek fisik baterai (jangan menggembung) |
| Bulanan | reboot HP (bersihkan state, uji auto-start) |

## 7. Kapan berhenti memakai HP ini

Kalau salah satu muncul, pindah ke mini PC / Raspberry Pi:

- Butuh Docker atau Kubernetes
- Butuh RAM > 6 GB (build, database besar)
- Butuh Ethernet / uptime di atas 99,9%
- Baterai sudah tidak bisa diandalkan dan sulit diganti
