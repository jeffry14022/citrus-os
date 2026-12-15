# 08 — Kernel kustom: `BINFMT_MISC` (prasyarat Wine / MT5)

Kernel MIUI di Poco M3 ini **mematikan `CONFIG_BINFMT_MISC`**. Akibatnya kernel
tidak bisa "menitipkan" eksekusi biner x86_64 ke `box64`, sehingga Wine tidak
mampu membuat proses tambahan (`wineserver`, `services.exe`, installer MT5) —
semuanya mati dengan `Exec format error`.

Docker juga gagal, tapi **bukan karena ini**: Docker 29 butuh syscall 5.3
(`pidfd_open`, `clone3`, mount API baru) yang tidak ada di 4.19. Menyalakan
`BINFMT_MISC` tidak mengubah itu. Untuk Docker lihat catatan di bagian akhir.

## Yang diubah

| Item | Stok MIUI | Build ini |
|---|---|---|
| Sumber | Xiaomi bengal 4.19.157 | `javashin/android_kernel_xiaomi_bengal` (versi sama) |
| `.config` | — | **disalin dari `/proc/config.gz` HP** |
| `CONFIG_BINFMT_MISC` | tidak diset | `y` |
| `CONFIG_USER_NS` | tidak diset | `y` |
| `CONFIG_PID_NS` / `CONFIG_IPC_NS` / `CONFIG_SYSVIPC` | tidak diset | `y` |
| `CONFIG_CGROUP_PIDS` / `CONFIG_CGROUP_DEVICE` | tidak diset | `y` |
| `CONFIG_MODULE_SIG*` | `y` + `FORCE` | **dimatikan** (modul vendor bertanda tangan Xiaomi) |
| `LOCALVERSION` | `-perf` + auto | dipaksa `-perf-g1a6087bc0325-dirty` |

`LOCALVERSION` dipaksa supaya `vermagic` identik dengan modul vendor:

```
4.19.157-perf-g1a6087bc0325-dirty SMP preempt mod_unload modversions aarch64
```

Kalau string ini berbeda, `/vendor/lib/modules/*.ko` (Wi-Fi `qca_cld3_wlan`,
audio, exfat, …) menolak dimuat.

## Build

```bash
bash scripts/15-build-kernel.sh        # Docker + clang-10, hasil: build/kernel/Image
```

Build memakai image `citrus-kernel-builder` (Ubuntu 20.04 + clang-10 + cross
gcc). GCC 9 gagal di tahap vDSO (`ld: bad -plugin-opt option`), clang tidak.

**Linker: GNU ld, bukan LLD.** Build resmi Xiaomi adalah
`clang version 10.0.7 for Android NDK, GNU ld (binutils-2.27) ... 2023`.
Image yang ditautkan dengan `ld.lld-10` berhenti di logo POCO tanpa panic yang
bisa dibaca (pstore hanya berisi log boot sebelumnya). Aturan ini juga berlaku
untuk `OBJCOPY`/`NM`/`AR`/`STRIP`: pakai `aarch64-linux-gnu-*`.

### Cacat yang harus ditambal di tree vendor

Tree `javashin/android_kernel_xiaomi_bengal` tidak bisa dikompilasi apa adanya.
Skrip build menambal empat hal; semuanya tercatat supaya bisa diaudit:

| Gejala | Sebab | Tambalan |
|---|---|---|
| `ld: bad -plugin-opt option` | GCC 9 + flag LTO untuk vDSO | kompilasi dengan clang-10 seperti Xiaomi |
| `#if CONFIG_LITTLE_CPU_MASK` gagal | nilai config kosong hasil tangkapan `/proc/config.gz` | dipaksa `0` (= semua CPU) |
| `boost_write_wrapper` undeclared | `STUNE_ASSIST` mati padahal `ANDROID=y` | dinyalakan |
| `fs/exfat/xattr.c` signature mismatch | API exfat di tree ini beda generasi | `EXFAT_FS` dimatikan (kita pakai ext4) |
| `wcd-mbhc-v2.c`: `accdet_data` undeclared | guard vendor `#if !LIME \|\| !CITRUS` salah logika | diganti `#if LIME \|\| CITRUS` |
| `llvm-strip-10: unknown argument '-o'` | Makefile EFI stub minta flag strip versi baru | `CONFIG_EFI`/`EFI_STUB` dimatikan (Android tidak boot via EFI) |
| `cam_trace.h: 'cam_req_mgr_core.h' not found` | `cam_req_mgr/Makefile` lupa `-I` ke direktorinya sendiri | `scripts/kernel/patch-tree.sh` menambahkan `-I` untuk semua Makefile kamera |
| `cam_sensor_i2c.h: 'cam_cci_dev.h' not found` | kelas bug yang sama di `cam_cci/Makefile` | patcher generik yang sama |
| `pll_trace.h: './pll_trace.h' file not found` | `TRACE_INCLUDE_PATH .` di-resolve relatif ke `include/trace` | patcher mengganti jadi `../../<dir>` |
| `cam_irq_controller.occflags-y` | Makefile vendor tidak diakhiri newline, tempelan menempel | patcher menambah newline sebelum menempel |
| `No rule to make target 'net/netfilter/xt_DSCP.o'` | Makefile menyebut `xt_DSCP.o`, file aslinya `xt_dscp.c` | `CONFIG_NETFILTER_XT_TARGET_DSCP` dimatikan |
| `No rule to make target 'net/netfilter/xt_TCPMSS.o'` | hal yang sama: file-nya `xt_tcpmss.c` | `CONFIG_NETFILTER_XT_TARGET_TCPMSS` dimatikan |
| HP berhenti di logo POCO, adb/fastboot tidak muncul | Image ditautkan `ld.lld-10` (Xiaomi memakai GNU ld) | build ulang dengan `LD=aarch64-linux-gnu-ld` |

## Flash

```bash
bash scripts/16-flash-kernel.sh              # pack + verifikasi + flash + reboot
bash scripts/16-flash-kernel.sh --no-flash   # bikin image saja
```

Skrip memakai `build/stock/magisk_patched-bootstrap.img` sebagai dasar, mengganti
**hanya** bagian `kernel`, lalu memverifikasi:

- kernel di image = file lokal (sha1),
- magic kernel `4d 5a` (ARM64 Image),
- `dtb` tidak berubah,
- ramdisk (Magisk + overlay bootstrap) tidak berubah.

## Rollback

```bash
make flash-boot IMG=build/stock/magisk_patched-bootstrap.img   # balik ke kernel stok + Magisk + bootstrap
make flash-boot IMG=build/stock/boot.img                       # 100% stok
```

Bootloader (fastboot) tidak tersentuh, jadi HP tetap bisa diperbaiki walau
kernel gagal boot.

## Setelah boot: handler box64

`start.sh` melakukan dua hal otomatis:

```sh
mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc
printf ':box64:M::\x7fELF\x02\x01\x01\x00...\x02\x00\x3e\x00:...:/usr/bin/box64:P' \
  > /proc/sys/fs/binfmt_misc/register
```

Cek:

```bash
adb shell '/debug_ramdisk/su -c "cat /proc/sys/fs/binfmt_misc/box64"'
# enabled
# interpreter /usr/bin/box64
```

## Docker: jalur yang realistis

Docker modern (20.10, 29.x) **tidak bisa** di kernel 4.19. Buktinya dari HP ini:

```
level=error msg="failed to ensure the kernel supports pidfd"
failed to start daemon: failed to dial containerd.sock: unknown service
containerd.services.namespaces.v1.Namespaces: not implemented
```

Itu bukan soal versi Docker, tapi systcall 5.3+ yang tidak ada di 4.19
(`pidfd_open`, `clone3`, mount API baru). Yang **tidak** butuh pidfd adalah
`crun` (runtime Podman), dan Podman sudah terbukti sampai tahap:

- image `alpine:3.20` berhasil ditarik,
- cgroup v1 terdeteksi,
- tinggal satu hambatan: `crun: clone: Invalid argument` karena MIUI
  mematikan `CONFIG_PID_NS` / `CONFIG_IPC_NS`.

Karena itu build ini menyalakan `PID_NS`, `IPC_NS`, `SYSVIPC`, dan
`CGROUP_PIDS` — semuanya dibutuhkan container, tidak dibutuhkan Wine.

Setelah kernel baru terpasang:

```bash
make containers     # podman + crun + shim `docker`
```

Skrip itu memasang `podman`, `crun`, dan membuat `/usr/local/bin/docker` yang
menjalankan Podman di dalam private mount namespace dengan tampilan cgroup v1
(dari `/dev/cpuctl`, `/dev/memcg`, `/dev/blkio`, `/dev/cpuset`). Contoh:

```bash
docker run --rm --network host alpine uname -m     # aarch64
```

Batasan yang tetap ada:

| Hal | Status |
|---|---|
| `--network host` | **didukung** (paling aman di Android) |
| bridge network + iptables | tidak, netfilter Android tidak kompatibel |
| `docker compose` | bisa, pakai `podman-compose` |
| Docker API socket | bisa, `podman system service` (belum diuji) |
| image amd64 | butuh box64/binfmt, jalankan `--platform linux/amd64` |

Jadi: **MT5 butuh `BINFMT_MISC`; container butuh namespace + cgroup. Satu kernel
kustom memenuhi keduanya.**

