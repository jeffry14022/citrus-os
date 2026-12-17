# Citrus OS 🍊

> Turning a Xiaomi Poco M3 (`citrus`, Snapdragon 662 / bengal, 3.7 GB RAM) into a
> real 24/7 headless Linux server — with a **custom kernel** and, eventually, its
> **own Linux distribution** instead of Android.

*A.k.a. “OS Jeruk” — the orange that runs your containers.*

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![Platform](https://img.shields.io/badge/platform-arm64-lightgrey)
![Device](https://img.shields.io/badge/device-Poco%20M3%20(citrus)-orange)

This is a working lab notebook and toolkit, not a one-click installer. Every
command here has been executed on a real device, and every dead end is documented
so you don't have to rediscover it.

---

## What this project is

Two layers, built in order:

| Layer | What runs | State |
|---|---|---|
| **v1 — Ubuntu server in a chroot** | Stock MIUI kernel + Magisk root + real Ubuntu 24.04 arm64 (`apt`, s6-supervised, no systemd) | ✅ working, survives reboot |
| **v2 — Citrus OS** | Own kernel (4.19.157 rebuilt with namespaces + `BINFMT_MISC`), own Debian-based distro, own `init`; Android UI is not started | 🚧 in progress |

The chroot layer already gives a usable server: SSH (key-only), Tailscale, battery
guard, auto-start after reboot. The v2 layer exists because the phone's kernel is
missing the namespaces and `BINFMT_MISC` needed for containers and Wine/MT5 — and
because replacing Android entirely is the interesting part.

```
v1 (today)                                 v2 (target)
┌───────────────────────────────┐          ┌───────────────────────────────┐
│ Android / MIUI 12             │          │ Citrus OS (our init)          │
│  └─ Magisk → s6 → Ubuntu      │          │  ├─ sshd, tailscaled          │
│     ├─ sshd :22               │          │  ├─ containers (podman/crun)  │
│     └─ tailscaled             │          │  └─ chargeguard               │
└───────────────────────────────┘          ├───────────────────────────────┤
                                           │ custom kernel 4.19.157        │
                                           │ (BINFMT_MISC, PID/IPC/USER_NS │
                                           │  SYSVIPC, CGROUP_PIDS)        │
                                           └───────────────────────────────┘
```

## It boots — and shows it

No X, no Wayland. `citrus-ui` paints the machine's state straight into the
framebuffer, and the QEMU bench (`make vm`) captures it with QEMU's
`screendump`. Same rootfs, same initramfs, same s6 services as the phone:

![kernel and init on screen](docs/img/vm-boot.png)

![Citrus OS screen](docs/img/vm-ui.png)

The screen is not decoration: it is the fastest way to see that init mapped
logical `system` from `super` with device-mapper, `switch_root` worked, sshd
listens, and podman is installed — without a serial cable or adb. The rootfs
lives in the logical `system` partition inside `super` as the read-only base,
with physical `userdata` formatted as the writable overlayfs layer and `/data`.

It is also **usable**: `citrus-ui` reads touchscreens (and USB keyboards)
directly from Linux evdev, no X/Wayland/libinput involved. Tap **WADAH** or
**TERMINAL** on the dock and a real bash PTY opens with an on-screen QWERTY
keyboard — type `docker ps`, `podman ps`, anything you could type over SSH.
**SETELAN** shows the touch device list and last tap coordinates for
calibration; `citrus-ui --tap X Y` lets you drive the screen over SSH.

![Terminal + on-screen keyboard in QEMU](docs/img/vm-term.png)

| Phone layout — terminal + keyboard | Phone layout — touch diagnostics |
|---|---|
| ![Phone terminal](docs/img/ui-term-hp.png) | ![Phone settings](docs/img/ui-settings-hp.png) |

(The two phone-size images are rendered from the same `citrus-ui.c` with
`make ui-preview`; the VM image is a real QEMU `screendump`.)

## Why this device

- Cheap, plentiful, and repairable — a spare phone is the ideal server board.
- 3.7 GB RAM + microSD, charger always connected.
- **Battery protection matters**: a lithium cell held at 100% for months swells.
  `chargeguard` toggles the charger's `input_suspend` sysfs switch to keep the pack
  between 72 % and 80 %.
- The vendor kernel already exposes more than expected (see [Hardware reality](#hardware-reality-on-this-device)).

## Quick start (v1 — Ubuntu chroot)

Requirements: macOS/Linux host, `adb`, `fastboot`, unlocked bootloader, official
ROM for your exact MIUI version, Docker (only for building the rootfs / kernel).

```bash
make tools                 # install adb + fastboot if missing
make check                 # device detected, model = citrus, root available

# 1. root (boot.img only; system stays untouched)
make rom ROM=~/Downloads/citrus_*.zip
make patch
make flash-boot IMG=build/stock/magisk_patched-*.img

# 2. Ubuntu, flashed into the ramdisk so root works without touching the screen
make bootstrap             # pushes rootfs, bakes overlay.d, flashes, reboots
make verify                # SSH from the host
make selftest              # DNS, internet, battery, thermal, services

# 3. daily use
make status
make logs
ssh admin@<phone-ip>
```

v2 adds:

```bash
make kernel                # build kernel (clang-10, in Docker) -> build/kernel/Image
make flash-kernel          # repack boot.img, verify dtb/ramdisk, flash, reboot
make containers            # podman + crun + a `docker` shim
```

## Hardware reality (on this device)

Checked directly on the phone, not assumed from a spec sheet:

| Hardware | Linux node | Consequence |
|---|---|---|
| Display | `/dev/dri/card0` (`msm_drm`, `qcom,sde-kms`) | a Wayland compositor can modeset without Android |
| GPU | `/dev/kgsl-3d0` | Adreno works via kgsl, not DRM — accelerated GL needs libhybris |
| Cameras | `/dev/video0,1,2,32,33` | V4L2 devices are exposed |
| Touch / buttons | `/dev/input/event0..5` | usable directly; `citrus-ui` reads evdev touch + keyboard, with on-screen keyboard and terminal apps |
| Modem | `/dev/smd7,8,11`, `/dev/rmnet_ctrl` | QMI path exists; calls/SMS need a RIL stack |

## Known walls (and how they were broken)

| Wall | Cause | Fix |
|---|---|---|
| Docker 29/20.10 crash | kernel 4.19 lacks `pidfd_open`, `clone3`, new mount API | use Podman + `crun` (no pidfd), or accept containers via `docker` shim |
| `crun: clone: Invalid argument` | MIUI disables `CONFIG_PID_NS`, `CONFIG_IPC_NS`, `CONFIG_SYSVIPC` | rebuild kernel with those enabled |
| Wine/MT5 die with `Exec format error` | `CONFIG_BINFMT_MISC` not set | kernel rebuild + register `box64` handler |
| Vendor Wi-Fi/audio modules refuse to load | `vermagic` must match exactly | force `LOCALVERSION=-perf-g1a6087bc0325-dirty`, keep `MODVERSIONS` |
| Tailscale dies on start | Android netfilter lacks the `nf_tables` backend `iptables` expects | `--netfilter-mode=off` (no subnet router / exit node) |
| Tailscale: `network is unreachable` | tailscaled marks sockets with `fwmark 0x80000`; Android's `main` table has no default route | copy the default route from table 1030 into table `main` at boot |
| Kernel build fails at vDSO | GCC 9 + LTO flags (`ld: bad -plugin-opt option`) | build with clang-10, as Xiaomi does |
| Kernel fails at `wcd-mbhc-v2.c` | vendor guard `#if !LIME \|\| !CITRUS` is inverted (compiles with symbols undefined) | patch to `#if LIME \|\| CITRUS` |
| `llvm-strip-10: unknown argument '-o'` | EFI stub Makefile uses a newer strip flag | disable `CONFIG_EFI` / `EFI_STUB` (Android never boots via EFI) |
| `#if CONFIG_LITTLE_CPU_MASK` fails | captured `.config` has an empty int value | force `0` (means "all CPUs") |
| Kernel build crawls on macOS | bind-mounted source over virtiofs | build inside the container filesystem, copy `Image` out |
| Processes die when adb disconnects | init cgroup kills children on `exec` | start daemons through `su`/`magiskd`, detached with `setsid` |

## Repository layout

| Path | Purpose |
|---|---|
| `Makefile` | all entry points (`make help`) |
| `docs/` | step-by-step notes (Indonesian, from real runs) |
| `scripts/00..17` | host-side tools: check, patch, flash, build rootfs, build kernel |
| `scripts/kernel/` | captured device `.config`, boot.img packer (`repack-boot.py`), clang/shrink builds |
| `scripts/28-vm-os.sh` | QEMU bench: same initramfs, same rootfs, GPT partitions named like the phone |
| `scripts/rootfs/` | Ubuntu rootfs build + `chargeguard`, `tailscaled` services |
| `device/` | on-device scripts (`start.sh`, `status.sh`, the ramdisk bootstrap) |
| `build/` | generated artifacts (git-ignored) |

## Roadmap (v2)

1. ✅ Custom kernel builds with `BINFMT_MISC`, `PID_NS`, `IPC_NS`, `SYSVIPC`, `CGROUP_PIDS`.
2. ⬜ Flash it, confirm Wi-Fi / SSH / battery guard survive.
3. ⬜ Boot straight into Citrus OS: own initramfs `init`, own Debian-based rootfs, Android UI never starts.
4. 🚧 Minimal desktop: `citrus-ui` paints state straight into the framebuffer, with touchscreen/evdev input, an on-screen keyboard, a real bash PTY terminal, and `docker`/`podman` access — all proven end-to-end in QEMU (`make vm`). The phone panel still needs the fbdev/VT/fbcon kernel flashed (`make kernel-layar`, see `docs/11-layar-hp.md`).
5. ⬜ Camera capture over V4L2.
6. ⬜ Modem: QMI data as a backup uplink, then SMS/calls.

Milestone 3 requires an unencrypted `/data` (Android FBE cannot be opened without
`vold` + TEE), i.e. a `fastboot -w`. Keep a full ROM and the stock `boot.img`
around before trying it.

## Safety

- **Anti-rollback**: never flash a MIUI version older than the one currently
  installed. Keep the exact official ROM.
- **A-only device**: there is no inactive slot to fall back to. Recover with
  `fastboot flash boot build/stock/boot.img`.
- Back up `boot.img`, `dtbo.img`, and `vbmeta.img` before flashing anything
  (`make backup`).
- The bootloader is never touched, so a bad kernel is always recoverable with
  fastboot.

## Docs

The detailed write-ups in [`docs/`](docs/) are in Indonesian (they were written
while doing the work). Start with:

- `docs/00-persiapan.md` — checklist before touching the phone
- `docs/02-root-magisk.md` — root without opening the Magisk app
- `docs/07-bootstrap-root.md` — automatic root via ramdisk overlay
- `docs/08-kernel-binfmt.md` — custom kernel: namespaces, `BINFMT_MISC`, container path
- `docs/09-boot-uji.md` — testing a kernel with no console: boot traces, DTB sources, and the fastboot false positive
- `docs/10-vm-uji.md` — QEMU bench that mirrors the phone's partition layout, so the OS layer is tested without flashing
- `docs/11-layar-hp.md` — the phone's own panel: why stock config has no framebuffer, the techpack `DRM_MSM` trick, and the fbdev/VT/fbcon kernel
- `docs/06-rollback.md` — back to clean MIUI

## License

MIT for scripts and documentation (see [LICENSE](LICENSE)). The Linux kernel and
the Xiaomi bengal sources are **GPL-2.0**; this repository does not vendor kernel
sources, it only provides the configuration and the build recipe.
