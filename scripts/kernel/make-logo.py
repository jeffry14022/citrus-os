#!/usr/bin/env python3
"""Logo boot Citrus untuk kernel (pengganti Tux di drivers/video/logo).

Menulis PPM ASCII (P3) berukuran 240x240 dengan 6 warna: latar hitam (indeks
0, diperlakukan transparan oleh fbcon) + oranye/hijau daun. Gambarnya sama
dengan logo yang digambar citrus-ui (circle bertumpuk), jadi layar boot kernel
dan layar boot initramfs terlihat satu keluarga.

P3 (bukan P6 biner) wajib: `pnmtologo` bawaan kernel menolak "Binary PNM is
not supported" dan build berhenti di drivers/video/logo.

  python3 scripts/kernel/make-logo.py build/kernel/logo-citrus.ppm
"""
import sys

W = H = 240
BG = (0, 0, 0)
DEEP = (232, 121, 47)
ORANGE = (255, 177, 92)
LIGHT = (255, 215, 163)
GREEN_DIM = (79, 158, 90)
GREEN = (126, 231, 135)

px = bytearray(W * H * 3)


def circle(cx, cy, r, col):
    r2 = r * r
    for y in range(max(0, cy - r), min(H, cy + r + 1)):
        for x in range(max(0, cx - r), min(W, cx + r + 1)):
            if (x - cx) ** 2 + (y - cy) ** 2 <= r2:
                o = (y * W + x) * 3
                px[o] = col[0]
                px[o + 1] = col[1]
                px[o + 2] = col[2]


cx, cy, r = 120, 128, 84
circle(cx, cy, r, DEEP)
circle(cx - r // 5, cy - r // 5, r * 3 // 5, ORANGE)
circle(cx - r // 3, cy - r // 3, r // 4, LIGHT)
circle(cx + r * 2 // 3, cy - r * 4 // 5, r // 2, GREEN_DIM)
circle(cx + r * 9 // 10, cy - r * 4 // 5, r // 3, GREEN)

out = sys.argv[1] if len(sys.argv) > 1 else "logo-citrus.ppm"
with open(out, "w") as f:
    f.write(f"P3\n{W} {H}\n255\n")
    for y in range(H):
        row = px[y * W * 3:(y + 1) * W * 3]
        f.write(" ".join(str(v) for v in row))
        f.write("\n")

colors = {bytes(px[i:i + 3]) for i in range(0, len(px), 3)}
print(f"{out}: {W}x{H}, {len(colors)} warna (maks 224)")
assert len(colors) <= 224
