/* Pratinjau layar Citrus TANPA QEMU: kompilasi sumber asli (citrus-ui.c)
 * dengan `main` diganti nama, lalu gambar ke buffer memori dan tulis PPM.
 * Dipakai untuk iterasi desain cepat; hasil akhirnya tetap diverifikasi di VM
 * (`make vm`) dan, untuk HP, dengan `citrus-ui --dump` lewat SSH.
 *
 *   bash scripts/ui-preview.sh
 */
#define main citrus_ui_main
#include "citrus-ui.c"
#undef main

static unsigned char *buf;
static int W, H;

static void siap(int w, int h)
{
    W = w;
    H = h;
    buf = calloc((size_t)w * h, 4);
    if (!buf)
        exit(1);
    memset(&fb, 0, sizeof(fb));
    fb.fd = -1;
    fb.tty = -2;
    fb.w = w;
    fb.h = h;
    fb.bypp = 4;
    fb.line = w * 4;
    fb.size = (size_t)fb.line * h;
    fb.mem = buf;
}

int main(int argc, char **argv)
{
    int w = 1280, h = 800;
    const char *out = "preview.ppm";
    if (argc > 2) {
        w = atoi(argv[1]);
        h = atoi(argv[2]);
    }
    if (argc > 3)
        out = argv[3];

    siap(w, h);
    if (argc > 4 && strcmp(argv[4], "boot") == 0) {
        int pct = argc > 5 ? atoi(argv[5]) : 45;
        draw_boot(argc > 6 ? argv[6] : "MENYIAPKAN ROOTFS", pct);
    } else if (argc > 4 && strcmp(argv[4], "term") == 0) {
        view = VIEW_TERMINAL;
        struct term_layout L;
        term_layout_get(&L);
        term_resize_grid(L.cols, L.rows);
        snprintf(term.title, sizeof(term.title), "WADAH");
        const char *sample =
            "citrus# docker ps -a\r\n"
            "CONTAINER ID   IMAGE          COMMAND   CREATED   STATUS\r\n"
            "a1b2c3d4e5f6   redis:7        redis     2 hari    Up 2 hari\r\n"
            "b2c3d4e5f6a7   postgres:16    postgres  2 hari    Up 2 hari\r\n"
            "citrus# docker images\r\n"
            "REPOSITORY   TAG       IMAGE ID       SIZE\r\n"
            "redis        7         7614ae9453d1   113MB\r\n"
            "postgres     16        7a5f6d5f0f75   412MB\r\n"
            "citrus# ";
        term_feed((const unsigned char *)sample, (int)strlen(sample));
        draw_terminal();
    } else if (argc > 4 && strcmp(argv[4], "settings") == 0) {
        view = VIEW_SETTINGS;
        strcpy(idevs[0].name, "NVT-ts");
        idevs[0].is_touch = 1;
        ninputs = 1;
        last_tap_x = 512;
        last_tap_y = 1900;
        tap_count = 1;
        draw_settings();
    } else {
        long cache = 3; /* pura-pura 3 service supaya kartu tidak kosong */
        draw_desktop(&cache);
    }
    if (dump_ppm(out) != 0)
        return 1;
    free(buf);
    return 0;
}
