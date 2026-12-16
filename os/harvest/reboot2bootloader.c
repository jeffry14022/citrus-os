/* Citrus OS - reboot ke fastboot dari userspace.
 *
 * Kenapa ada: menulis BCB "bootonce-bootloader" ke partisi `misc` TIDAK
 * membuat ABL masuk fastboot (sudah diuji di HP ini: hasilnya bootloop).
 * Yang benar-benar dipakai `adb reboot bootloader` adalah reboot(2) dengan
 * perintah "bootloader": syscall reboot(RESTART2, "bootloader") -> kernel
 * Qualcomm menulis alasan reboot (RESTART_REASON_BOOTLOADER) ke IMEM ->
 * ABL membacanya dan masuk fastboot sekali.
 *
 * Binari ini statis, ~10 KB, dipanggil initramfs pemanen setelah log disimpan.
 * Tanpa ini, setiap uji kernel butuh tombol Vol Bawah + Power.
 */
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <sys/reboot.h>
#include <sys/syscall.h>
#include <linux/reboot.h>

#ifndef SYS_reboot
#define SYS_reboot __NR_reboot
#endif

int main(int argc, char **argv)
{
	const char *reason = (argc > 1) ? argv[1] : "bootloader";

	sync();
	/* Argumen ke-4 adalah pointer string; kernel menyalinnya. */
	syscall(SYS_reboot, LINUX_REBOOT_MAGIC1, LINUX_REBOOT_MAGIC2,
		LINUX_REBOOT_CMD_RESTART2, reason);

	/* Kalau syscall ditolak, coba cara generik. */
	syscall(SYS_reboot, LINUX_REBOOT_MAGIC1, LINUX_REBOOT_MAGIC2,
		LINUX_REBOOT_CMD_RESTART, NULL);

	perror("reboot");
	return 1;
}
