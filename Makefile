SHELL := /bin/bash
.DEFAULT_GOAL := help

UBUNTU_VERSION ?= 24.04
ADMIN_USER     ?= admin
SERVER_HOST    ?= ubuntuserver
TZ_NAME        ?= Asia/Jakarta

export UBUNTU_VERSION ADMIN_USER SERVER_HOST TZ_NAME

help: ## Tampilkan daftar perintah
	@grep -hE '^[a-z-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[36m%-10s\033[0m %s\n", $$1, $$2}'

tools: ## Pasang adb + fastboot (pakai SDK lokal, Homebrew, atau unduh Google)
	@bash scripts/00-install-tools.sh

check: ## Cek HP: terdeteksi, model citrus, bootloader, root
	@bash scripts/10-check-device.sh

rom: ## Ekstrak boot.img dari ROM resmi Xiaomi (ROM=/path/file.tgz|.zip)
	@bash scripts/12-extract-rom.sh "$(ROM)"

patch: ## Patch boot.img dengan Magisk via adb, tanpa buka aplikasi di HP
	@bash scripts/11-patch-boot.sh $(BOOT)

flash-boot: ## Flash boot.img hasil patch Magisk (IMG=/path/patched.img)
	@bash scripts/13-flash-boot.sh "$(IMG)"

bootstrap: ## Tanam bootstrap root ke ramdisk (su otomatis) lalu flash + reboot
	@bash scripts/14-boot-bootstrap.sh $(ARGS)

rootfs: ## Build rootfs Ubuntu arm64 ke build/dist/
	@bash scripts/20-build-rootfs.sh

test: ## Boot rootfs di Docker & pastikan sshd melayani
	@bash scripts/25-test-rootfs.sh

deploy: ## Kirim rootfs + Magisk module ke HP
	@bash scripts/30-deploy.sh

start: ## Nyalakan Ubuntu di HP sekarang (tanpa reboot)
	@bash scripts/device-su.sh '/data/local/ubuntu/bin/start.sh'

stop: ## Hentikan Ubuntu (Android tetap jalan)
	@bash scripts/device-su.sh '/data/local/ubuntu/bin/stop.sh'

status: ## Status proses & port di dalam chroot
	@bash scripts/device-su.sh '/data/local/ubuntu/bin/status.sh'

verify: ## Tes SSH dari Mac ke HP
	@bash scripts/40-verify.sh

selftest: ## Cek DNS, internet, charging, suhu, service (setelah deploy)
	@bash scripts/45-selftest.sh

kernel: ## Build kernel kustom (BINFMT_MISC + namespace) -> build/kernel/Image
	@bash scripts/15-build-kernel.sh

flash-kernel: ## Tanam kernel kustom ke boot.img + flash + reboot
	@bash scripts/16-flash-kernel.sh

kernel-layar: ## Build kernel dengan layar (fbdev + VT + fbcon) -> build/kernel-layar/Image
	@bash scripts/kernel/build-layar.sh

containers: ## Pasang Podman/crun + shim `docker` di chroot
	@adb shell '/debug_ramdisk/su -c "chroot /data/local/ubuntu/rootfs /usr/bin/env -i HOME=/root PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin /bin/sh -s"' < scripts/17-podman-setup.sh

os: ## Build rootfs Citrus OS (Debian minimal) -> build/dist/citrus-os-rootfs.tar.gz
	@bash os/build.sh

os-deploy: ## DEPRECATED (v1): kirim rootfs ke /data lewat su/Magisk
	@bash os/deploy.sh

os-image: ## Bikin boot.img Citrus OS (kernel + initramfs kita), tanpa HP
	@bash os/build-bootimg.sh $(ARGS)

os-image-stok: ## boot.img Citrus OS dengan kernel STOK (initramfs + layar diuji dulu)
	@IMAGE="$(CURDIR)/build/stock/Image-stock" OUT_IMG="$(CURDIR)/build/os/boot-citrusos-stock.img" bash os/build-bootimg.sh

os-vendor: ## Ambil modul + firmware Wi-Fi dari HP (perlu Android hidup)
	@bash os/fetch-vendor.sh

os-rootfsimg: ## Bikin image logical system berisi rootfs Citrus (/) untuk fastbootd
	@bash os/mkimage.sh

os-flash: ## Flash Citrus OS ke HP (logical system + boot), userdata utuh
	@bash os/flash.sh $(ARGS)

os-verify: ## Cek Citrus OS lewat SSH (kernel, s6, wifi, container)
	@bash os/verify.sh $(ARGS)

vm: ## Uji lapisan OS di QEMU + tangkapan layar (boot -> s6 -> sshd -> podman -> UI), tanpa HP
	@bash scripts/28-vm-os.sh

vm-disk: ## Rakit ulang disk uji QEMU (setelah rootfs berubah)
	@bash scripts/28-vm-os.sh --rebuild --disk-only

ui-preview: ## Render pratinjau desktop, boot, terminal+keyboard, setelan (PNG) tanpa QEMU
	@bash scripts/ui-preview.sh

backup: ## Backup rootfs ke /sdcard lalu tarik ke Mac
	@bash scripts/50-backup.sh

logs: ## Lihat log server di HP
	@bash scripts/device-su.sh 'tail -n 80 /data/local/ubuntu/logs/server.log'

clean: ## Hapus artefak build lokal (rootfs di HP tidak disentuh)
	rm -rf build/rootfs build/dist

.PHONY: help tools check rom patch flash-boot bootstrap rootfs test deploy start stop status verify selftest kernel flash-kernel containers os os-deploy os-image os-vendor os-rootfsimg os-flash os-verify vm vm-disk backup logs clean
