// Citrus OS — layar awal di framebuffer (/dev/fb0).
//
// Kenapa menggambar sendiri: Citrus OS tidak membawa X/Wayland. Yang dibutuhkan
// layar saat boot hanya satu: bukti bahwa sistem hidup — hostname, IP, SSH
// siap, service s6, podman, dan uptime. Program ini menggambar itu langsung ke
// framebuffer, tanpa pustaka grafis apa pun (hanya libc).
//
// Dipakai dua tempat:
//   * HP   : /dev/fb0 atau /dev/graphics/fb0 (kalau driver DRM/fbdev aktif)
//   * QEMU : /dev/fb0 dari virtio-gpu (uji visual, scripts/28-vm-os.sh)
//
// Kalau framebuffer tidak ada, program tidak error: ia tidur (`--wait N`) lalu
// keluar. Service s6 memakainya supaya tidak restart berulang-ulang.
//
// Bangun: gcc -O2 -static -s -o citrus-ui citrus-ui.c
// Pakai  : citrus-ui [--once] [--wait DETIK] [--dump BERKAS.ppm]

#define _GNU_SOURCE
#include <ctype.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <linux/fb.h>
#include <linux/input.h>
#include <linux/kd.h>
#include <linux/uinput.h>
#include <linux/vt.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <poll.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <sys/time.h>
#include <sys/utsname.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

/* ---------------------------------------------------------------- font 5x7 */
/* Hanya huruf besar, angka, dan tanda baca yang dipakai. Tiap glyph = 7 baris
 * berisi 5 karakter; '#' = titik terang. Dibaca sekali saat start. */
struct glyph {
    char c;
    const char *row[7];
};

static const struct glyph FONT[] = {
    {'A', {" ### ", "#   #", "#   #", "#####", "#   #", "#   #", "#   #"}},
    {'B', {"#### ", "#   #", "#   #", "#### ", "#   #", "#   #", "#### "}},
    {'C', {" ### ", "#   #", "#    ", "#    ", "#    ", "#   #", " ### "}},
    {'D', {"#### ", "#   #", "#   #", "#   #", "#   #", "#   #", "#### "}},
    {'E', {"#####", "#    ", "#    ", "#### ", "#    ", "#    ", "#####"}},
    {'F', {"#####", "#    ", "#    ", "#### ", "#    ", "#    ", "#    "}},
    {'G', {" ### ", "#   #", "#    ", "#  ##", "#   #", "#   #", " ### "}},
    {'H', {"#   #", "#   #", "#   #", "#####", "#   #", "#   #", "#   #"}},
    {'I', {" ### ", "  #  ", "  #  ", "  #  ", "  #  ", "  #  ", " ### "}},
    {'J', {"  ###", "   # ", "   # ", "   # ", "   # ", "#  # ", " ##  "}},
    {'K', {"#   #", "#  # ", "# #  ", "##   ", "# #  ", "#  # ", "#   #"}},
    {'L', {"#    ", "#    ", "#    ", "#    ", "#    ", "#    ", "#####"}},
    {'M', {"#   #", "## ##", "# # #", "# # #", "#   #", "#   #", "#   #"}},
    {'N', {"#   #", "##  #", "##  #", "# # #", "#  ##", "#  ##", "#   #"}},
    {'O', {" ### ", "#   #", "#   #", "#   #", "#   #", "#   #", " ### "}},
    {'P', {"#### ", "#   #", "#   #", "#### ", "#    ", "#    ", "#    "}},
    {'Q', {" ### ", "#   #", "#   #", "#   #", "# # #", "#  # ", " ## #"}},
    {'R', {"#### ", "#   #", "#   #", "#### ", "# #  ", "#  # ", "#   #"}},
    {'S', {" ####", "#    ", "#    ", " ### ", "    #", "    #", "#### "}},
    {'T', {"#####", "  #  ", "  #  ", "  #  ", "  #  ", "  #  ", "  #  "}},
    {'U', {"#   #", "#   #", "#   #", "#   #", "#   #", "#   #", " ### "}},
    {'V', {"#   #", "#   #", "#   #", "#   #", "#   #", " # # ", "  #  "}},
    {'W', {"#   #", "#   #", "#   #", "# # #", "# # #", "## ##", "#   #"}},
    {'X', {"#   #", "#   #", " # # ", "  #  ", " # # ", "#   #", "#   #"}},
    {'Y', {"#   #", "#   #", " # # ", "  #  ", "  #  ", "  #  ", "  #  "}},
    {'Z', {"#####", "    #", "   # ", "  #  ", " #   ", "#    ", "#####"}},
    {'0', {" ### ", "#   #", "#  ##", "# # #", "##  #", "#   #", " ### "}},
    {'1', {"  #  ", " ##  ", "  #  ", "  #  ", "  #  ", "  #  ", " ### "}},
    {'2', {" ### ", "#   #", "    #", "   # ", "  #  ", " #   ", "#####"}},
    {'3', {"#####", "   # ", "  #  ", "   # ", "    #", "#   #", " ### "}},
    {'4', {"   # ", "  ## ", " # # ", "#  # ", "#####", "   # ", "   # "}},
    {'5', {"#####", "#    ", "#### ", "    #", "    #", "#   #", " ### "}},
    {'6', {"  ## ", " #   ", "#    ", "#### ", "#   #", "#   #", " ### "}},
    {'7', {"#####", "    #", "   # ", "  #  ", " #   ", " #   ", " #   "}},
    {'8', {" ### ", "#   #", "#   #", " ### ", "#   #", "#   #", " ### "}},
    {'9', {" ### ", "#   #", "#   #", " ####", "    #", "   # ", " ##  "}},
    {' ', {"     ", "     ", "     ", "     ", "     ", "     ", "     "}},
    {'.', {"     ", "     ", "     ", "     ", "     ", " ##  ", " ##  "}},
    {':', {"     ", " ##  ", " ##  ", "     ", " ##  ", " ##  ", "     "}},
    {'-', {"     ", "     ", "     ", "#####", "     ", "     ", "     "}},
    {'/', {"    #", "    #", "   # ", "  #  ", " #   ", "#    ", "#    "}},
    {'_', {"     ", "     ", "     ", "     ", "     ", "     ", "#####"}},
    {'(', {"   # ", "  #  ", " #   ", " #   ", " #   ", "  #  ", "   # "}},
    {')', {" #   ", "  #  ", "   # ", "   # ", "   # ", "  #  ", " #   "}},
    {'%', {"##  #", "##  #", "   # ", "  #  ", " #   ", "#  ##", "#  ##"}},
    {'+', {"     ", "  #  ", "  #  ", "#####", "  #  ", "  #  ", "     "}},
    {'=', {"     ", "     ", "#####", "     ", "#####", "     ", "     "}},
    {'?', {" ### ", "#   #", "    #", "   # ", "  #  ", "     ", "  #  "}},
    {'!', {"  #  ", "  #  ", "  #  ", "  #  ", "  #  ", "     ", "  #  "}},
    {'>', {"#    ", " #   ", "  #  ", "   # ", "  #  ", " #   ", "#    "}},
    {'<', {"    #", "   # ", "  #  ", " #   ", "  #  ", "   # ", "    #"}},
    {'#', {" # # ", " # # ", "#####", " # # ", "#####", " # # ", " # # "}},
    {',', {"     ", "     ", "     ", "     ", " ##  ", " ##  ", "  #  "}},
    {'*', {"     ", "# # #", " ### ", "#####", " ### ", "# # #", "     "}},
    {'@', {" ### ", "#   #", "# ###", "# # #", "# ###", "#    ", " ### "}},
    {'&', {" ##  ", "#  # ", " ##  ", " ## #", "#  # ", "#   #", " ### "}},
    {';', {"     ", " ##  ", " ##  ", "     ", " ##  ", " ##  ", "  #  "}},
    {'[', {" ### ", " #   ", " #   ", " #   ", " #   ", " #   ", " ### "}},
    {']', {" ### ", "   # ", "   # ", "   # ", "   # ", "   # ", " ### "}},
};

#define FONT_N ((int)(sizeof(FONT) / sizeof(FONT[0])))

static const struct glyph *glyph_for(char c)
{
    c = toupper((unsigned char)c);
    for (int i = 0; i < FONT_N; i++)
        if (FONT[i].c == c)
            return &FONT[i];
    return NULL;
}

/* -------------------------------------------------------------- framebuffer */
struct screen {
    int fd;
    int tty;          /* /dev/tty0 untuk mode grafis, -1 kalau tidak ada */
    int w, h;
    int bypp;         /* byte per pixel: 2, 3, atau 4 */
    int line;
    size_t size;
    unsigned char *mem;
};

static struct screen fb;

static int screen_open(const char *path)
{
    memset(&fb, 0, sizeof(fb));
    fb.tty = -1;
    fb.fd = open(path, O_RDWR);
    if (fb.fd < 0)
        return -1;

    struct fb_var_screeninfo v;
    struct fb_fix_screeninfo f;
    if (ioctl(fb.fd, FBIOGET_VSCREENINFO, &v) < 0 ||
        ioctl(fb.fd, FBIOGET_FSCREENINFO, &f) < 0) {
        close(fb.fd);
        return -1;
    }
    fb.w = v.xres;
    fb.h = v.yres;
    fb.bypp = v.bits_per_pixel / 8;
    fb.line = f.line_length;
    if (fb.bypp < 2 || fb.bypp > 4 || fb.w <= 0 || fb.h <= 0) {
        close(fb.fd);
        return -1;
    }
    fb.size = (size_t)fb.line * fb.h;
    fb.mem = mmap(NULL, fb.size, PROT_READ | PROT_WRITE, MAP_SHARED, fb.fd, 0);
    if (fb.mem == MAP_FAILED) {
        fb.mem = NULL;
        close(fb.fd);
        return -1;
    }
    return 0;
}

/* Berhentikan fbcon supaya log kernel tidak menimpa gambar kita. Gagal di HP
 * (tidak ada VT) bukan masalah: di sana framebuffer tidak dipakai fbcon. */
static void screen_graphics(int on)
{
    if (fb.tty < 0) {
        fb.tty = open("/dev/tty0", O_RDWR | O_NOCTTY);
        if (fb.tty < 0)
            fb.tty = -2;
    }
    if (fb.tty < 0)
        return;
    ioctl(fb.tty, KDSETMODE, on ? KD_GRAPHICS : KD_TEXT);
}

static void screen_close(int restore_text)
{
    if (restore_text)
        screen_graphics(0);
    if (fb.mem)
        munmap(fb.mem, fb.size);
    if (fb.fd >= 0)
        close(fb.fd);
    if (fb.tty >= 0)
        close(fb.tty);
}

/* Simpan isi framebuffer sebagai PPM (P6) supaya layar HP bisa "difoto" lewat
 * SSH: `citrus-ui --dump /tmp/s.ppm`, lalu PPM ditarik ke Mac dan diubah jadi
 * PNG oleh scripts/ppm2png.py. Berguna saat adb mati dan tidak ada cara lain
 * melihat layar. Format PPM dipilih karena tidak butuh zlib. */
static int dump_ppm(const char *path)
{
    FILE *f = fopen(path, "wb");
    if (!f)
        return -1;
    if (fprintf(f, "P6\n%d %d\n255\n", fb.w, fb.h) < 0) {
        fclose(f);
        return -1;
    }
    unsigned char *row = malloc((size_t)fb.w * 3);
    if (!row) {
        fclose(f);
        return -1;
    }
    for (int y = 0; y < fb.h; y++) {
        unsigned char *p = fb.mem + (size_t)y * fb.line;
        for (int x = 0; x < fb.w; x++) {
            unsigned r, g, b;
            if (fb.bypp == 4) {
                b = p[x * 4]; g = p[x * 4 + 1]; r = p[x * 4 + 2];
            } else if (fb.bypp == 3) {
                b = p[x * 3]; g = p[x * 3 + 1]; r = p[x * 3 + 2];
            } else {
                unsigned short v;
                memcpy(&v, p + x * 2, 2);
                r = (unsigned)((v >> 11) & 0x1f) << 3;
                g = (unsigned)((v >> 5) & 0x3f) << 2;
                b = (unsigned)(v & 0x1f) << 3;
            }
            row[x * 3] = (unsigned char)r;
            row[x * 3 + 1] = (unsigned char)g;
            row[x * 3 + 2] = (unsigned char)b;
        }
        if (fwrite(row, 1, (size_t)fb.w * 3, f) != (size_t)fb.w * 3) {
            free(row);
            fclose(f);
            return -1;
        }
    }
    free(row);
    return fclose(f) == 0 ? 0 : -1;
}

static void px(int x, int y, unsigned rgb){
    if (x < 0 || y < 0 || x >= fb.w || y >= fb.h)
        return;
    unsigned char *p = fb.mem + (size_t)y * fb.line + (size_t)x * fb.bypp;
    unsigned r = (rgb >> 16) & 0xff, g = (rgb >> 8) & 0xff, b = rgb & 0xff;
    if (fb.bypp == 4) {
        p[0] = b; p[1] = g; p[2] = r; p[3] = 0xff;
    } else if (fb.bypp == 3) {
        p[0] = b; p[1] = g; p[2] = r;
    } else {
        unsigned short v = (unsigned short)(((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3));
        memcpy(p, &v, 2);
    }
}

/* Isi satu baris piksel dengan cepat: tanpa pemeriksaan/percabangan per
 * piksel. Di QEMU TCG (emulasi penuh) 1280x800 = 1 juta piksel; versi px()
 * per piksel membuat satu kali gambar bisa memakan sampai beberapa detik dan
 * event sentuh yang datang saat menggambar jadi terlewat. */
static void fill_span(int x, int y, int w, unsigned rgb)
{
    if (y < 0 || y >= fb.h || w <= 0)
        return;
    if (x < 0) {
        w += x;
        x = 0;
    }
    if (x + w > fb.w)
        w = fb.w - x;
    if (w <= 0)
        return;
    unsigned char *p = fb.mem + (size_t)y * fb.line + (size_t)x * fb.bypp;
    unsigned r = (rgb >> 16) & 0xff, g = (rgb >> 8) & 0xff, b = rgb & 0xff;
    if (fb.bypp == 4) {
        unsigned v = 0xff000000u | ((r << 16) | (g << 8) | b);
        for (int i = 0; i < w; i++)
            ((unsigned *)p)[i] = v;
    } else if (fb.bypp == 3) {
        for (int i = 0; i < w; i++) {
            p[0] = (unsigned char)b;
            p[1] = (unsigned char)g;
            p[2] = (unsigned char)r;
            p += 3;
        }
    } else {
        unsigned short v =
            (unsigned short)(((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3));
        for (int i = 0; i < w; i++)
            ((unsigned short *)p)[i] = v;
    }
}

static void rect(int x, int y, int w, int h, unsigned rgb)
{
    if (w <= 0 || h <= 0)
        return;
    if (y < 0) {
        h += y;
        y = 0;
    }
    if (y + h > fb.h)
        h = fb.h - y;
    for (int j = 0; j < h; j++)
        fill_span(x, y + j, w, rgb);
}

static void circle(int cx, int cy, int r, unsigned rgb)
{
    for (int y = -r; y <= r; y++)
        for (int x = -r; x <= r; x++)
            if (x * x + y * y <= r * r)
                px(cx + x, cy + y, rgb);
}

static void text(int x, int y, int scale, unsigned rgb, const char *s)
{
    for (; *s; s++) {
        const struct glyph *g = glyph_for(*s);
        if (g) {
            for (int row = 0; row < 7; row++)
                for (int col = 0; col < 5; col++)
                    if (g->row[row][col] == '#')
                        rect(x + col * scale, y + row * scale, scale, scale, rgb);
        }
        x += 6 * scale;
    }
}

static int text_width(const char *s, int scale)
{
    return (int)strlen(s) * 6 * scale;
}

/* Seperti text(), tapi memotong dengan ".." kalau kepanjangan. Dipakai untuk
 * nilai (kernel bisa 30+ karakter) supaya tidak pernah menabrak kartu lain. */
static void text_fit(int x, int y, int scale, unsigned rgb, const char *s,
                     int maxw)
{
    int maxchars = maxw / (6 * scale);
    int len = (int)strlen(s);
    if (maxchars < 1)
        return;
    if (len <= maxchars) {
        text(x, y, scale, rgb, s);
        return;
    }
    char buf[128];
    int keep = maxchars - 2;
    if (keep < 1)
        keep = 1;
    if (keep > (int)sizeof(buf) - 3)
        keep = (int)sizeof(buf) - 3;
    memcpy(buf, s, (size_t)keep);
    buf[keep] = '.';
    buf[keep + 1] = '.';
    buf[keep + 2] = '\0';
    text(x, y, scale, rgb, buf);
}

/* ------------------------------------------------------------------ informasi */
static void read_file(const char *path, char *buf, size_t n)
{
    buf[0] = '\0';
    FILE *f = fopen(path, "r");
    if (!f)
        return;
    if (!fgets(buf, (int)n, f))
        buf[0] = '\0';
    fclose(f);
    size_t l = strlen(buf);
    while (l && (buf[l - 1] == '\n' || buf[l - 1] == '\r' || buf[l - 1] == ' '))
        buf[--l] = '\0';
}

static void iface_ip(char *out, size_t n)
{
    out[0] = '\0';
    struct ifaddrs *ifs = NULL;
    if (getifaddrs(&ifs) != 0)
        return;
    const char *prefer[] = {"wlan0", "eth0", NULL};
    for (int p = 0; prefer[p]; p++) {
        for (struct ifaddrs *i = ifs; i; i = i->ifa_next) {
            if (!i->ifa_addr || i->ifa_addr->sa_family != AF_INET)
                continue;
            if (strcmp(i->ifa_name, prefer[p]) != 0)
                continue;
            struct sockaddr_in *a = (struct sockaddr_in *)i->ifa_addr;
            inet_ntop(AF_INET, &a->sin_addr, out, n);
            freeifaddrs(ifs);
            return;
        }
    }
    freeifaddrs(ifs);
}

static int ssh_listening(void)
{
    FILE *f = fopen("/proc/net/tcp", "r");
    if (!f)
        return 0;
    char line[512];
    int found = 0;
    if (!fgets(line, sizeof(line), f)) { /* header */ }
    while (fgets(line, sizeof(line), f)) {
        unsigned port = 0, state = 0;
        if (sscanf(line, " %*d: %*[0-9A-Fa-f]:%x %*[0-9A-Fa-f]:%*x %x",
                   &port, &state) == 2) {
            if (port == 22 && state == 0x0A) {
                found = 1;
                break;
            }
        }
    }
    fclose(f);
    return found;
}

static int count_services(void)
{
    /* Hitung direktori di /etc/s6/services tanpa popen: di QEMU TCG, fork/exec
     * kecil pun terasa lama dan bisa memblokir pembacaan sentuh. */
    int n = 0;
    DIR *d = opendir("/etc/s6/services");
    if (!d)
        return 0;
    struct dirent *de;
    while ((de = readdir(d)) != NULL) {
        if (de->d_name[0] == '.')
            continue;
        n++;
    }
    closedir(d);
    return n;
}

static void podman_version(char *out, size_t n)
{
    out[0] = '\0';
    /* Baca versi dari database dpkg: tidak perlu fork/exec podman (di QEMU TCG
     * menjalankan binary Go sekali bisa memblokir UI puluhan detik). */
    FILE *f = fopen("/var/lib/dpkg/status", "r");
    if (f) {
        char line[256];
        int in_pkg = 0;
        while (fgets(line, sizeof(line), f)) {
            if (strncmp(line, "Package: ", 9) == 0) {
                size_t l = strlen(line);
                while (l && (line[l - 1] == '\n' || line[l - 1] == '\r'))
                    line[--l] = '\0';
                in_pkg = strcmp(line + 9, "podman") == 0;
            } else if (in_pkg && strncmp(line, "Version: ", 9) == 0) {
                char *v = line + 9;
                char *colon = strchr(v, ':');
                if (colon)
                    v = colon + 1;
                size_t j = 0;
                while (v[j] && v[j] != '+' && v[j] != '-' && v[j] != '\n' &&
                       v[j] != '\r' && j + 1 < n)
                    j++;
                memcpy(out, v, j);
                out[j] = '\0';
                break;
            }
        }
        fclose(f);
    }
    if (out[0])
        return;
    /* Cadangan (mis. pratinjau di container): panggil podman sekali. */
    FILE *p = popen("podman --version 2>/dev/null", "r");
    if (!p)
        return;
    if (!fgets(out, (int)n, p))
        out[0] = '\0';
    pclose(p);
    size_t l = strlen(out);
    while (l && (out[l - 1] == '\n' || out[l - 1] == ' '))
        out[--l] = '\0';
    /* "podman version 4.3.1" -> "4.3.1" */
    char *sp = strrchr(out, ' ');
    if (sp)
        memmove(out, sp + 1, strlen(sp + 1) + 1);
}

/* Jumlah container yang sedang jalan: hitung direktori runtime podman
 * (/run/containers/storage/overlay-containers) tanpa memanggil podman. */
static long count_running_containers(void)
{
    DIR *d = opendir("/run/containers/storage/overlay-containers");
    if (!d)
        return 0;
    long n = 0;
    struct dirent *de;
    while ((de = readdir(d)) != NULL) {
        if (de->d_name[0] == '.')
            continue;
        n++;
    }
    closedir(d);
    return n;
}

/* Versi podman tidak berubah selama sistem hidup: ambil sekali, jangan panggil
 * popen di setiap gambar ulang desktop (di QEMU TCG popen bisa memblokir UI
 * beberapa detik dan membuat event sentuh terlewat). */
static char podver[32];
static int podver_loaded;
static const char *podman_cached(void)
{
    if (!podver_loaded) {
        podver_loaded = 1;
        podman_version(podver, sizeof(podver));
    }
    return podver;
}
static void podman_refresh(void)
{
    podman_version(podver, sizeof(podver));
    podver_loaded = 1;
}

static void uptime_str(char *out, size_t n)
{
    char buf[64];
    read_file("/proc/uptime", buf, sizeof(buf));
    double up = atof(buf);
    long s = (long)up;
    if (s >= 3600)
        snprintf(out, n, "%ldJ %02ldM %02ldD", s / 3600, (s / 60) % 60, s % 60);
    else if (s >= 60)
        snprintf(out, n, "%ldM %02ldD", s / 60, s % 60);
    else
        snprintf(out, n, "%ldD", s);
}

/* -------------------------------------------------------------------- render */
/* Palet Citrus: hijau gelap (daun) + oranye (buah). Semua warna di sini yang
 * dipakai layar; tidak ada tema lain supaya identitasnya konsisten dari layar
 * boot sampai desktop. */
#define BG_TOP      0x081512
#define BG_BOT      0x0d221a
#define BAR_BG      0x0a1a14
#define CARD_BG     0x10241c
#define CARD_EDGE   0x1b3a2c
#define GREEN       0x7ee787
#define GREEN_DIM   0x4f9e5a
#define DIM         0x8b9a8f
#define WHITE       0xf0f6f0
#define ORANGE      0xffb15c
#define ORANGE_DEEP 0xe8792f
#define RED         0xff6b6b
#define KEY_BG      0x143026
#define KEY_SPECIAL 0x1c3a2e
#define TERM_BG     0x06110c

/* ------------------------------------------------------------ area sentuh */
/* Setiap layar menggambar dirinya sendiri lalu mendaftarkan kotak yang bisa
 * disentuh (dock, tombol kembali, tombol keyboard). Tidak ada pustaka GUI:
 * cukup satu daftar kotak dan pencocokan koordinat saat jari diangkat. */
struct hit {
    int x, y, w, h;
    int id;
};
#define MAX_HITS 64
static struct hit hits[MAX_HITS];
static int nhits;

static void hit_clear(void)
{
    nhits = 0;
}

static void hit_add(int x, int y, int w, int h, int id)
{
    if (nhits >= MAX_HITS)
        return;
    hits[nhits].x = x;
    hits[nhits].y = y;
    hits[nhits].w = w;
    hits[nhits].h = h;
    hits[nhits].id = id;
    nhits++;
}

static int hit_find(int x, int y)
{
    for (int i = 0; i < nhits; i++)
        if (x >= hits[i].x && x < hits[i].x + hits[i].w &&
            y >= hits[i].y && y < hits[i].y + hits[i].h)
            return hits[i].id;
    return 0;
}

#define HIT_DOCK_TERMINAL 1
#define HIT_DOCK_FILES    2
#define HIT_DOCK_WADAH    3
#define HIT_DOCK_SETELAN  4
#define HIT_BACK          5

static int ui_scale(void)
{
    /* Ukuran layar HP (1080x2340) dan QEMU (1280x800) jauh berbeda: skala ikut
     * tinggi DAN lebar supaya tidak ada yang keluar layar. */
    int S = fb.h / 210;
    int sw = fb.w / 130;
    if (sw < S)
        S = sw;
    if (S < 2)
        S = 2;
    return S;
}

static void gradient_v(int y0, int y1, unsigned top, unsigned bot)
{
    if (y1 <= y0)
        return;
    int n = y1 - y0;
    int tr = (top >> 16) & 255, tg = (top >> 8) & 255, tb = top & 255;
    int br = (bot >> 16) & 255, bg = (bot >> 8) & 255, bb = bot & 255;
    for (int y = y0; y < y1; y++) {
        int r = tr + (br - tr) * (y - y0) / n;
        int g = tg + (bg - tg) * (y - y0) / n;
        int b = tb + (bb - tb) * (y - y0) / n;
        fill_span(0, y, fb.w, (unsigned)((r << 16) | (g << 8) | b));
    }
}

static void round_rect(int x, int y, int w, int h, int r, unsigned rgb)
{
    if (w <= 0 || h <= 0)
        return;
    if (r < 1) {
        rect(x, y, w, h, rgb);
        return;
    }
    if (r * 2 > w)
        r = w / 2;
    if (r * 2 > h)
        r = h / 2;
    rect(x + r, y, w - 2 * r, h, rgb);
    rect(x, y + r, r, h - 2 * r, rgb);
    rect(x + w - r, y + r, r, h - 2 * r, rgb);
    circle(x + r, y + r, r, rgb);
    circle(x + w - r - 1, y + r, r, rgb);
    circle(x + r, y + h - r - 1, r, rgb);
    circle(x + w - r - 1, y + h - r - 1, r, rgb);
}

static void ring(int cx, int cy, int r, int t, unsigned rgb)
{
    for (int y = -r; y <= r; y++)
        for (int x = -r; x <= r; x++) {
            int d2 = x * x + y * y;
            if (d2 <= r * r && d2 >= (r - t) * (r - t))
                px(cx + x, cy + y, rgb);
        }
}

/* Logo: buah jeruk (dua lapis oranye) + daun hijau. Digambar dengan lingkaran,
 * jadi tetap tajam di layar sekecil apa pun tanpa berkas gambar. */
static void logo(int cx, int cy, int r)
{
    circle(cx, cy, r, ORANGE_DEEP);
    circle(cx - r / 5, cy - r / 5, r * 3 / 5, ORANGE);
    circle(cx - r / 3, cy - r / 3, r / 4, 0xffd7a3);
    circle(cx + r * 2 / 3, cy - r * 4 / 5, r / 2, GREEN_DIM);
    circle(cx + r * 9 / 10, cy - r * 4 / 5, r / 3, GREEN);
}

static int battery_level(void)
{
    char b[16];
    read_file("/sys/class/power_supply/battery/capacity", b, sizeof(b));
    return atoi(b);
}

static void battery_icon(int x, int y, int w, int h, int pct)
{
    round_rect(x, y, w, h, 2, CARD_EDGE);
    if (pct > 0)
        round_rect(x + 2, y + 2, (w - 4) * pct / 100, h - 4, 1,
                   pct < 20 ? RED : GREEN);
    rect(x + w, y + h / 3, 2, h / 3, CARD_EDGE);
}

/* Ikon dock. Semua ukuran turunan dari `s` (sisi tile) supaya proporsional. */
static void icon_terminal(int x, int y, int s)
{
    round_rect(x + s / 8, y + s / 5, s * 3 / 4, s * 3 / 5, 2, CARD_EDGE);
    int is = s / 16;
    if (is < 1)
        is = 1;
    text(x + s / 4, y + s / 3, is, GREEN, ">_");
}

static void icon_files(int x, int y, int s)
{
    rect(x + s / 6, y + s / 3, s / 3, s / 8, ORANGE);
    round_rect(x + s / 6, y + s / 3 + s / 12, s * 2 / 3, s / 3, 2, ORANGE);
}

static void icon_boxes(int x, int y, int s)
{
    for (int i = 0; i < 3; i++)
        round_rect(x + s / 5, y + s / 5 + i * s / 5, s * 3 / 5, s / 8, 1,
                   i == 1 ? GREEN : GREEN_DIM);
}

static void icon_gear(int x, int y, int s)
{
    int cx = x + s / 2, cy = y + s / 2, r = s / 5;
    ring(cx, cy, r, r / 3, DIM);
    rect(cx - 1, cy - r - s / 10, 2, s / 10, DIM);
    rect(cx - 1, cy + r, 2, s / 10, DIM);
    rect(cx - r - s / 10, cy - 1, s / 10, 2, DIM);
    rect(cx + r, cy - 1, s / 10, 2, DIM);
}

/* --------------------------------------------------------------- boot splash */
/* Dipanggil initramfs (lewat `--boot`) selagi rootfs disiapkan, lalu service
 * `ui` menggantinya dengan desktop. Latar dan logo sama, jadi transisinya tidak
 * terasa seperti dua program berbeda. */
static void draw_boot(const char *stage, int pct)
{
    if (pct < 0)
        pct = 0;
    if (pct > 100)
        pct = 100;

    int bs = fb.h / 200;
    if (fb.w / 170 < bs)
        bs = fb.w / 170;
    if (bs < 2)
        bs = 2;

    gradient_v(0, fb.h, BG_TOP, BG_BOT);

    int cx = fb.w / 2;
    int lr = 8 * bs;
    int ly = fb.h * 36 / 100;
    logo(cx, ly, lr);

    const char *title = "CITRUS OS";
    text(cx - text_width(title, bs) / 2, ly + lr + 4 * bs, bs, WHITE, title);

    const char *sub = "LINUX HOME SERVER";
    int ss = bs > 1 ? bs - 1 : 1;
    text(cx - text_width(sub, ss) / 2, ly + lr + 4 * bs + 9 * bs, ss, DIM, sub);

    int bw = fb.w * 3 / 4;
    if (bw > 90 * bs)
        bw = 90 * bs;
    if (bw < 30 * bs)
        bw = 30 * bs;
    int bh = 2 * bs;
    if (bh < 4)
        bh = 4;
    int bx = cx - bw / 2;
    int by = fb.h * 70 / 100;

    int st = bs > 1 ? bs - 1 : 1;
    text(cx - text_width(stage, st) / 2, by - 7 * st, st, WHITE, stage);

    round_rect(bx, by, bw, bh, bh / 2, CARD_BG);
    if (pct > 0)
        round_rect(bx, by, bw * pct / 100, bh, bh / 2, ORANGE_DEEP);

    char pt[8];
    snprintf(pt, sizeof(pt), "%d%%", pct);
    text(bx + bw - text_width(pt, st), by + bh + 3 * st, st, DIM, pt);

    struct utsname u;
    if (uname(&u) == 0) {
        char kern[128];
        snprintf(kern, sizeof(kern), "KERNEL %s", u.release);
        text(cx - text_width(kern, 1) / 2, fb.h - 6 * bs, 1, DIM, kern);
    }
}

/* ------------------------------------------------------------------- desktop */
static void draw_desktop(long *nsvc_cache)
{
    char host[64], ip[64], pod[64], up[64], kern[160], tmp[128], s6buf[32], wbuf[32];
    struct utsname u;
    int ssh_ok;
    static long ncont_cache = 0;

    hit_clear();

    read_file("/etc/hostname", host, sizeof(host));
    if (!host[0])
        snprintf(host, sizeof(host), "citrusos");
    iface_ip(ip, sizeof(ip));
    uptime_str(up, sizeof(up));
    if (uname(&u) == 0)
        snprintf(kern, sizeof(kern), "%s %s", u.sysname, u.release);
    else
        snprintf(kern, sizeof(kern), "LINUX");
    ssh_ok = ssh_listening();

    /* Info mahal hanya disegarkan berkala, dengan waktu diambil setelah
     * menggambar (lihat main). Di sini semuanya baca file/direktori, tanpa
     * fork/exec, supaya UI tetap responsif di QEMU TCG maupun HP. */
    if (*nsvc_cache < 0) {
        *nsvc_cache = count_services();
        ncont_cache = count_running_containers();
        podman_refresh();
    }
    snprintf(pod, sizeof(pod), "%s", podman_cached());

    int S = ui_scale();
    int m = 3 * S;
    int bar_h = 9 * S;
    if (bar_h < 20)
        bar_h = 20;
    int pad = 4 * S;
    int head_h = 10 * S;
    int gap = 3 * S;
    int portrait = fb.h > fb.w;
    int dock_w = 40 * S;
    int tile, ls, dock_y;
    int cx0, cw0, cy0, cbot;

    gradient_v(0, fb.h, BG_TOP, BG_BOT);
    /* Dua bulatan tipis di kanan atas: bukan hiasan acak, tapi pembeda halus
     * antara "layar gelap" dan "desktop yang hidup". */
    circle(fb.w - 4 * S, 1 * S, 16 * S, 0x0f2a20);
    circle(fb.w - 12 * S, 5 * S, 9 * S, 0x123025);

    /* --- bilah atas ------------------------------------------------------- */
    rect(0, 0, fb.w, bar_h, BAR_BG);
    rect(0, bar_h - 1, fb.w, 1, CARD_EDGE);
    int cy = bar_h / 2;
    int lr = 2 * S;
    if (lr < 6)
        lr = 6;
    logo(m + lr, cy, lr);
    int ty = cy - 7 * S / 2;
    int title_x = m + 2 * lr + 2 * S;
    text(title_x, ty, S, WHITE, "CITRUS OS");
    int title_end = title_x + text_width("CITRUS OS", S);

    time_t t = time(NULL);
    struct tm tm;
    localtime_r(&t, &tm);
    char clock[16];
    snprintf(clock, sizeof(clock), "%02d:%02d:%02d",
             tm.tm_hour, tm.tm_min, tm.tm_sec);
    int clock_w = text_width(clock, S);
    int clock_x = fb.w - m - clock_w;
    text(clock_x, ty, S, WHITE, clock);

    /* Nama host di tengah bar hanya kalau memang ada ruang; di layar sempit
     * ia disembunyikan daripada menabrak judul/jam. */
    int hs = S > 3 ? S - 2 : 1;
    int hw = text_width(host, hs);
    if (clock_x - title_end > hw + 6 * S) {
        int hx = title_end + (clock_x - title_end - hw) / 2;
        text(hx, cy - 7 * hs / 2, hs, DIM, host);
    }

    int bl = battery_level();
    if (bl > 0) {
        int bw = 7 * S, bh = 4 * S;
        int bx = fb.w - m - clock_w - 4 * S - bw;
        battery_icon(bx, cy - bh / 2, bw, bh, bl);
    }

    /* --- dock: samping kalau lebar, bawah kalau tegak ---------------------- */
    const char *labels[4] = {"TERMINAL", "BERKAS", "WADAH", "SETELAN"};
    if (portrait) {
        int avail_w = fb.w - 2 * m;
        int g = 3 * S;
        tile = (avail_w - 3 * g) / 4;
        if (tile > 18 * S)
            tile = 18 * S;
        ls = tile / (8 * 6);
        if (ls < 1)
            ls = 1;
        if (ls > S / 2)
            ls = S / 2;
        if (ls < 1)
            ls = 1;
        dock_y = fb.h - 12 * S - (tile + 2 * S + 7 * ls);
        for (int i = 0; i < 4; i++) {
            int tx = m + i * (tile + g);
            round_rect(tx, dock_y, tile, tile, 3 * S, CARD_BG);
            switch (i) {
            case 0: icon_terminal(tx, dock_y, tile); break;
            case 1: icon_files(tx, dock_y, tile); break;
            case 2: icon_boxes(tx, dock_y, tile); break;
            default: icon_gear(tx, dock_y, tile); break;
            }
            int lw = text_width(labels[i], ls);
            text(tx + (tile - lw) / 2, dock_y + tile + 2 * S, ls, DIM,
                 labels[i]);
            hit_add(tx, dock_y, tile, tile + 2 * S + 7 * ls,
                    HIT_DOCK_TERMINAL + i);
        }
        cx0 = m;
        cw0 = fb.w - 2 * m;
        cy0 = bar_h + 3 * S;
        cbot = dock_y - 3 * S;
    } else {
        tile = dock_w - 8 * S;
        ls = tile / (8 * 6);
        if (ls < 1)
            ls = 1;
        if (ls > S)
            ls = S;
        int dx = m;
        int dy = bar_h + 3 * S;
        int step = tile + 2 * S + 7 * ls + 3 * S;
        for (int i = 0; i < 4; i++) {
            int ty2 = dy + i * step;
            round_rect(dx + 4 * S, ty2, tile, tile, 3 * S, CARD_BG);
            switch (i) {
            case 0: icon_terminal(dx + 4 * S, ty2, tile); break;
            case 1: icon_files(dx + 4 * S, ty2, tile); break;
            case 2: icon_boxes(dx + 4 * S, ty2, tile); break;
            default: icon_gear(dx + 4 * S, ty2, tile); break;
            }
            int lw = text_width(labels[i], ls);
            text(dx + 4 * S + (tile - lw) / 2, ty2 + tile + 2 * S, ls, DIM,
                 labels[i]);
            hit_add(dx + 4 * S, ty2, tile, tile + 2 * S + 7 * ls,
                    HIT_DOCK_TERMINAL + i);
        }
        cx0 = m + dock_w + 4 * S;
        cw0 = fb.w - cx0 - m;
        cy0 = bar_h + 3 * S;
        cbot = fb.h - 7 * S;
    }

    /* --- kartu: ukuran mengikuti ruang yang ada, bukan angka mati --------- */
    int stacked = portrait || cw0 < 60 * S;
    int card_w = stacked ? cw0 : (cw0 - gap) / 2;
    int avail_h = cbot - cy0;
    if (avail_h < 20 * S)
        avail_h = 20 * S;
    int con_h = avail_h * 30 / 100;
    int card_h = stacked ? (avail_h - con_h - 2 * gap) / 2
                         : (avail_h - con_h - gap);
    int ts = S;
    /* Lebar kolom: label (7 huruf) + nilai (~16 huruf) harus muat. */
    int ts_w = (card_w - 2 * pad) / (23 * 6);
    int ts_h = (card_h - 2 * pad - head_h) / (4 * 9);
    if (ts_w < ts)
        ts = ts_w;
    if (ts_h < ts)
        ts = ts_h;
    if (ts < 1)
        ts = 1;
    int row_h = (card_h - 2 * pad - head_h) / 4;

    struct { const char *k; const char *v; unsigned warna; } sys[4], srv[4];
    sys[0].k = "HOST";   sys[0].v = host; sys[0].warna = WHITE;
    sys[1].k = "KERNEL"; sys[1].v = kern; sys[1].warna = WHITE;
    sys[2].k = "IP";     sys[2].v = ip[0] ? ip : "BELUM ADA";
    sys[2].warna = ip[0] ? WHITE : RED;
    sys[3].k = "UPTIME"; sys[3].v = up; sys[3].warna = WHITE;

    srv[0].k = "SSH";
    srv[0].v = (ip[0] && ssh_ok) ? "SIAP" : (ip[0] ? "MENUNGGU" : "TANPA IP");
    srv[0].warna = (ip[0] && ssh_ok) ? GREEN : RED;
    snprintf(s6buf, sizeof(s6buf), "%ld SERVICE", *nsvc_cache);
    srv[1].k = "S6";     srv[1].v = s6buf; srv[1].warna = WHITE;
    srv[2].k = "PODMAN"; srv[2].v = pod[0] ? pod : "TIDAK ADA";
    srv[2].warna = pod[0] ? WHITE : DIM;
    snprintf(wbuf, sizeof(wbuf), "%ld JALAN", ncont_cache);
    srv[3].k = "WADAH";  srv[3].v = wbuf; srv[3].warna = WHITE;

    const char *heads[2] = {"SISTEM", "LAYANAN"};
    for (int c = 0; c < 2; c++) {
        int x = stacked ? cx0 : cx0 + c * (card_w + gap);
        int y = stacked ? cy0 + c * (card_h + gap) : cy0;
        round_rect(x, y, card_w, card_h, 3 * S, CARD_BG);
        rect(x + 2 * S, y, card_w - 4 * S, 1, CARD_EDGE);
        text(x + pad, y + pad, S, GREEN, heads[c]);
        int ry = y + pad + head_h;
        int lx = x + pad;
        int vx = lx + 7 * 6 * ts;
        for (int i = 0; i < 4; i++) {
            text(lx, ry, ts, DIM, c == 0 ? sys[i].k : srv[i].k);
            text_fit(vx, ry, ts, c == 0 ? sys[i].warna : srv[i].warna,
                     c == 0 ? sys[i].v : srv[i].v,
                     card_w - pad - (vx - x));
            ry += row_h;
        }
    }

    /* --- kartu konsol ----------------------------------------------------- */
    int con_x = cx0;
    int con_w = cw0;
    int con_y = stacked ? cy0 + 2 * card_h + 2 * gap : cy0 + card_h + gap;
    if (con_y + con_h <= cbot + gap) {
        round_rect(con_x, con_y, con_w, con_h, 3 * S, CARD_BG);
        rect(con_x + 2 * S, con_y, con_w - 4 * S, 1, CARD_EDGE);
        text(con_x + pad, con_y + pad, S, GREEN, "KONSOL");
        int ry = con_y + pad + head_h;
        int rh = (con_h - 2 * pad - head_h) / 3;
        int ctw = con_w - 2 * pad;
        snprintf(tmp, sizeof(tmp), "SSH ROOT@%s", ip[0] ? ip : "IP");
        text_fit(con_x + pad, ry, ts, WHITE, tmp, ctw);
        ry += rh;
        text_fit(con_x + pad, ry, ts, DIM, "DOCKER PS   ATAU   PODMAN PS", ctw);
        ry += rh;
        text_fit(con_x + pad, ry, ts, DIM, "S6-SVSTAT /ETC/S6/SERVICES/UI", ctw);
    }

    /* --- status bawah ----------------------------------------------------- */
    int fy = fb.h - 3 * S - 7 * ts;
    if (fy < fb.h - 12 * S)
        fy = fb.h - 12 * S;
    rect(m, fy - 2 * S, fb.w - 2 * m, 1, CARD_EDGE);
    int fw = fb.w - 2 * m - text_width("CITRUS OS", ls) - 2 * S;
    if (ssh_ok && ip[0])
        text_fit(m, fy, ts, GREEN, "SIAP DIPAKAI - SSH MASUK SEBAGAI ROOT", fw);
    else if (ip[0])
        text_fit(m, fy, ts, ORANGE, "IP ADA - SSHD BELUM SIAP", fw);
    else
        text_fit(m, fy, ts, RED, "MENUNGGU JARINGAN", fw);
    text(fb.w - m - text_width("CITRUS OS", ls), fy, ls, DIM, "CITRUS OS");
}

/* ============================================================ interaksi ==== */
/* Bagian ini menambahkan tiga hal di atas desktop statis:
 *   1. pembaca sentuh (/dev/input/event*) langsung lewat evdev, tanpa libinput;
 *   2. keyboard layar + terminal PTY sungguhan (bash) untuk `docker`, `podman`;
 *   3. layar SETELAN yang menampilkan perangkat sentuh dan koordinat tap
 *      terakhir — penting untuk kalibrasi di HP tanpa adb.
 * Semua tetap satu berkas C statis, jadi tidak ada X/Wayland di HP. */

enum { VIEW_DESKTOP = 0, VIEW_TERMINAL = 1, VIEW_SETTINGS = 2 };
static int view = VIEW_DESKTOP;
static int ui_dirty = 1;
static int last_tap_x = -1, last_tap_y = -1;
static int tap_count = 0;
static int key_count = 0;
static void ui_write_state(void);

struct idev {
    int fd;
    char path[96];
    char name[80];
    int is_touch;
    int is_kbd;
    int minx, maxx, miny, maxy;
    int raw_x, raw_y;
    int down, started, moved;
    int tap_x, tap_y;
    int kbd_shift, kbd_ctrl;
};
#define MAX_IDEVS 12
static struct idev idevs[MAX_IDEVS];
static int ninputs = 0;
/* Bertambah tiap perangkat input baru dibuka. Dipakai `--tap` untuk tahu
 * kapan UI benar-benar sudah membuka /dev/input/eventN uinput kita sebelum
 * mengirim event (di QEMU TCG UI bisa sibuk menggambar beberapa detik; event
 * yang dikirim sebelum fd dibuka hilang dan tidak diantrikan evdev). */
static int input_seq = 0;
static struct { int swap, invx, invy; } touch_cal;

struct term_layout {
    int S, m, bar_h, pad, gap, row_h;
    int kb_y, kb_h, ts;
    int term_x, term_y, term_w, term_h;
    int cols, rows;
};

static void term_layout_get(struct term_layout *L)
{
    memset(L, 0, sizeof(*L));
    int S = ui_scale();
    L->S = S;
    L->m = 3 * S;
    L->bar_h = 9 * S;
    if (L->bar_h < 20)
        L->bar_h = 20;
    L->pad = 3 * S;
    L->gap = 2 * S;
    L->row_h = 13 * S;
    L->kb_h = 2 * L->pad + 5 * L->row_h + 4 * L->gap;
    L->kb_y = fb.h - L->kb_h;
    L->ts = S / 2;
    if (L->ts < 2)
        L->ts = 2;
    L->term_x = L->m;
    L->term_y = L->bar_h + 3 * S;
    L->term_w = fb.w - 2 * L->m;
    L->term_h = L->kb_y - L->term_y - 2 * S;
    L->cols = (L->term_w - 2 * S) / (6 * L->ts);
    if (L->cols < 20)
        L->cols = 20;
    if (L->cols > 140)
        L->cols = 140;
    L->rows = (L->term_h - 2 * S) / (8 * L->ts);
    if (L->rows < 5)
        L->rows = 5;
    if (L->rows > 70)
        L->rows = 70;
}

/* --------------------------------------------------------------- terminal */
static struct {
    int master;
    pid_t pid;
    int alive;
    char title[32];
    int cols, rows;
    unsigned char *grid;
    int cx, cy;
    int esc;          /* 0 normal, 1 setelah ESC, 2 CSI, 3 OSC */
    char csi[32];
    int csi_len;
} term = { .master = -1 };

static void term_clear_screen(void)
{
    if (!term.grid)
        return;
    memset(term.grid, ' ', (size_t)term.cols * term.rows);
    term.cx = 0;
    term.cy = 0;
}

static int term_resize_grid(int cols, int rows)
{
    if (cols < 1)
        cols = 1;
    if (rows < 1)
        rows = 1;
    if (cols > 160)
        cols = 160;
    if (rows > 80)
        rows = 80;
    if (term.grid && term.cols == cols && term.rows == rows)
        return 0;
    unsigned char *g = malloc((size_t)cols * rows);
    if (!g)
        return -1;
    memset(g, ' ', (size_t)cols * rows);
    free(term.grid);
    term.grid = g;
    term.cols = cols;
    term.rows = rows;
    term.cx = 0;
    term.cy = 0;
    return 1;
}

static void term_scroll_up(void)
{
    if (term.rows < 2)
        return;
    memmove(term.grid, term.grid + term.cols,
            (size_t)(term.rows - 1) * term.cols);
    memset(term.grid + (size_t)(term.rows - 1) * term.cols, ' ', term.cols);
}

static void term_newline(void)
{
    term.cy++;
    if (term.cy >= term.rows) {
        term_scroll_up();
        term.cy = term.rows - 1;
    }
}

static void term_putc(unsigned char ch)
{
    if (!term.grid)
        return;
    if (ch == '\r') {
        term.cx = 0;
    } else if (ch == '\n') {
        term.cx = 0;
        term_newline();
    } else if (ch == '\b') {
        if (term.cx > 0)
            term.cx--;
    } else if (ch == '\t') {
        term.cx = (term.cx + 8) & ~7;
        if (term.cx >= term.cols) {
            term.cx = 0;
            term_newline();
        }
    } else if (ch >= 0x20 && ch < 0x7f) {
        if (term.cx >= term.cols) {
            term.cx = 0;
            term_newline();
        }
        term.grid[(size_t)term.cy * term.cols + term.cx] = ch;
        term.cx++;
    }
}

static int csi_get(const char *s, int idx, int def)
{
    int cur = 0, n = 0, have = 0;
    for (const char *p = s; ; p++) {
        if (*p >= '0' && *p <= '9') {
            cur = cur * 10 + (*p - '0');
            have = 1;
        } else if (*p == ';' || *p == '\0' || *p == '?') {
            if (n == idx)
                return have ? cur : def;
            n++;
            cur = 0;
            have = 0;
            if (*p == '\0')
                break;
        }
    }
    return def;
}

static void term_csi(const char *params, int final)
{
    if (!term.grid)
        return;
    int n = csi_get(params, 0, 0);
    switch (final) {
    case 'K':
        if (n == 0)
            memset(term.grid + (size_t)term.cy * term.cols + term.cx, ' ',
                   (size_t)(term.cols - term.cx));
        else if (n == 1)
            memset(term.grid + (size_t)term.cy * term.cols, ' ', term.cx + 1);
        else
            memset(term.grid + (size_t)term.cy * term.cols, ' ', term.cols);
        break;
    case 'J':
        if (n == 2 || n == 3) {
            term_clear_screen();
        } else if (n == 0) {
            memset(term.grid + (size_t)term.cy * term.cols + term.cx, ' ',
                   (size_t)(term.cols - term.cx));
            if (term.cy + 1 < term.rows)
                memset(term.grid + (size_t)(term.cy + 1) * term.cols, ' ',
                       (size_t)(term.rows - term.cy - 1) * term.cols);
        }
        break;
    case 'H':
    case 'f': {
        int r = csi_get(params, 0, 1);
        int c = csi_get(params, 1, 1);
        term.cy = r < 1 ? 0 : r - 1;
        term.cx = c < 1 ? 0 : c - 1;
        if (term.cy >= term.rows)
            term.cy = term.rows - 1;
        if (term.cx >= term.cols)
            term.cx = term.cols - 1;
        break;
    }
    case 'A': term.cy -= n ? n : 1; if (term.cy < 0) term.cy = 0; break;
    case 'B': term.cy += n ? n : 1; if (term.cy >= term.rows) term.cy = term.rows - 1; break;
    case 'C': term.cx += n ? n : 1; if (term.cx >= term.cols) term.cx = term.cols - 1; break;
    case 'D': term.cx -= n ? n : 1; if (term.cx < 0) term.cx = 0; break;
    case 'G': term.cx = (n ? n : 1) - 1; if (term.cx >= term.cols) term.cx = term.cols - 1; if (term.cx < 0) term.cx = 0; break;
    case 'P': {
        int k = n ? n : 1;
        if (k > term.cols - term.cx)
            k = term.cols - term.cx;
        unsigned char *row = term.grid + (size_t)term.cy * term.cols;
        memmove(row + term.cx, row + term.cx + k, (size_t)(term.cols - term.cx - k));
        memset(row + term.cols - k, ' ', (size_t)k);
        break;
    }
    case 'X': {
        int k = n ? n : 1;
        if (k > term.cols - term.cx)
            k = term.cols - term.cx;
        memset(term.grid + (size_t)term.cy * term.cols + term.cx, ' ', (size_t)k);
        break;
    }
    case '@': {
        int k = n ? n : 1;
        if (k > term.cols - term.cx)
            k = term.cols - term.cx;
        unsigned char *row = term.grid + (size_t)term.cy * term.cols;
        memmove(row + term.cx + k, row + term.cx, (size_t)(term.cols - term.cx - k));
        memset(row + term.cx, ' ', (size_t)k);
        break;
    }
    default:
        break; /* warna, mode, dan lainnya diabaikan */
    }
}

static void term_feed(const unsigned char *buf, int n)
{
    for (int i = 0; i < n; i++) {
        unsigned char ch = buf[i];
        if (term.esc == 0) {
            if (ch == 0x1b) {
                term.esc = 1;
            } else if (ch == 0x07) {
                /* bel diabaikan */
            } else if (ch < 0x80) {
                term_putc(ch);
            } else if (ch >= 0xc0) {
                /* multibyte UTF-8: ganti jadi '?' supaya tidak hilang tanpa jejak */
                term_putc('?');
            }
        } else if (term.esc == 1) {
            if (ch == '[') {
                term.esc = 2;
                term.csi_len = 0;
                term.csi[0] = '\0';
            } else if (ch == ']') {
                term.esc = 3;
            } else if (ch == '(' || ch == ')' || ch == '#') {
                term.esc = 1; /* tunggu satu karakter lagi */
                /* tetap di state 1; karakter berikut mudah-mudahan final */
            } else {
                term.esc = 0;
            }
        } else if (term.esc == 2) {
            if (ch >= 0x40 && ch <= 0x7e) {
                term_csi(term.csi, ch);
                term.esc = 0;
            } else if (ch == 0x1b) {
                term.esc = 1;
            } else if (term.csi_len < (int)sizeof(term.csi) - 1) {
                term.csi[term.csi_len++] = (char)ch;
                term.csi[term.csi_len] = '\0';
            }
        } else if (term.esc == 3) {
            if (ch == 0x07 || ch == 0x1b)
                term.esc = (ch == 0x1b) ? 1 : 0;
        }
    }
}

static void term_write_raw(const char *s, int n)
{
    if (term.master < 0 || !term.alive || n <= 0)
        return;
    int off = 0;
    while (off < n) {
        ssize_t w = write(term.master, s + off, (size_t)(n - off));
        if (w > 0) {
            off += (int)w;
        } else if (w < 0 && errno == EINTR) {
            continue;
        } else {
            break;
        }
    }
}

static void term_write_str(const char *s)
{
    term_write_raw(s, (int)strlen(s));
}

static int term_pump(void)
{
    if (term.master < 0)
        return 0;
    int changed = 0;
    unsigned char buf[2048];
    for (;;) {
        ssize_t n = read(term.master, buf, sizeof(buf));
        if (n > 0) {
            term_feed(buf, (int)n);
            changed = 1;
        } else if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            break;
        } else if (n < 0 && errno == EINTR) {
            continue;
        } else {
            /* shell keluar */
            close(term.master);
            term.master = -1;
            term.alive = 0;
            if (term.pid > 0) {
                waitpid(term.pid, NULL, WNOHANG);
                term.pid = 0;
            }
            term_putc('\n');
            const char *msg = "[shell berakhir - tekan KEMBALI lalu buka lagi]";
            for (const char *p = msg; *p; p++)
                term_putc((unsigned char)*p);
            changed = 1;
            break;
        }
    }
    if (changed && view == VIEW_TERMINAL)
        ui_dirty = 1;
    return changed;
}

static void term_kill(void)
{
    if (term.master >= 0) {
        close(term.master);
        term.master = -1;
    }
    if (term.pid > 0) {
        kill(term.pid, SIGHUP);
        waitpid(term.pid, NULL, WNOHANG);
        term.pid = 0;
    }
    term.alive = 0;
}

static void term_spawn(const char *title, const char *initial_cmd)
{
    term_kill();
    struct term_layout L;
    term_layout_get(&L);
    term_resize_grid(L.cols, L.rows);

    int m = posix_openpt(O_RDWR | O_NOCTTY);
    if (m < 0)
        return;
    if (grantpt(m) < 0 || unlockpt(m) < 0) {
        close(m);
        return;
    }
    char *slave_name = ptsname(m);
    if (!slave_name) {
        close(m);
        return;
    }
    struct winsize ws;
    memset(&ws, 0, sizeof(ws));
    ws.ws_row = (unsigned short)term.rows;
    ws.ws_col = (unsigned short)term.cols;
    ioctl(m, TIOCSWINSZ, &ws);

    pid_t pid = fork();
    if (pid < 0) {
        close(m);
        return;
    }
    if (pid == 0) {
        setsid();
        int s = open(slave_name, O_RDWR);
        if (s < 0)
            _exit(127);
        ioctl(s, TIOCSCTTY, 0);
        dup2(s, 0);
        dup2(s, 1);
        dup2(s, 2);
        if (s > 2)
            close(s);
        close(m);
        setenv("TERM", "dumb", 1);
        setenv("PS1", "citrus# ", 1);
        setenv("LANG", "C", 1);
        setenv("LC_ALL", "C", 1);
        setenv("HOME", "/root", 1);
        setenv("PATH",
               "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin",
               1);
        execl("/bin/bash", "bash", "--norc", "-i", (char *)0);
        _exit(127);
    }
    int fl = fcntl(m, F_GETFL, 0);
    if (fl >= 0)
        fcntl(m, F_SETFL, fl | O_NONBLOCK);
    term.master = m;
    term.pid = pid;
    term.alive = 1;
    term.esc = 0;
    snprintf(term.title, sizeof(term.title), "%s", title ? title : "TERMINAL");
    term_clear_screen();
    if (initial_cmd && initial_cmd[0])
        term_write_str(initial_cmd);
}

/* ----------------------------------------------------------- keyboard layar */
enum {
    KA_CHAR = 1,
    KA_SHIFT,
    KA_SYM,
    KA_CTRL,
    KA_TAB,
    KA_ENTER,
    KA_BACKSPACE
};

struct keydef {
    const char *label;
    const char *low;
    const char *high;
    int action;
    int weight;
};

struct keyhit {
    int x, y, w, h;
    int action;
    const char *low;
    const char *high;
};
#define MAX_KEYHITS 128
static struct keyhit keyhits[MAX_KEYHITS];
static int nkeyhits = 0;
static int kb_shift = 0, kb_sym = 0, kb_ctrl = 0;

#define KCHAR(l, lo, hi) { l, lo, hi, KA_CHAR, 10 }
#define KACT(l, a, w)    { l, "", "", a, w }

/* Baris 0..3 masing-masing 11 tombol (kecuali baris simbol ke-3 = 10) supaya
 * ukuran tombol rata dan mudah dihitung saat menguji tap. */
static const struct keydef kb_norm[4][11] = {
    {
        KCHAR("1", "1", "!"), KCHAR("2", "2", "@"), KCHAR("3", "3", "#"),
        KCHAR("4", "4", "$"), KCHAR("5", "5", "%"), KCHAR("6", "6", "^"),
        KCHAR("7", "7", "&"), KCHAR("8", "8", "*"), KCHAR("9", "9", "("),
        KCHAR("0", "0", ")"), KCHAR("-", "-", "_"),
    },
    {
        KCHAR("Q", "q", "Q"), KCHAR("W", "w", "W"), KCHAR("E", "e", "E"),
        KCHAR("R", "r", "R"), KCHAR("T", "t", "T"), KCHAR("Y", "y", "Y"),
        KCHAR("U", "u", "U"), KCHAR("I", "i", "I"), KCHAR("O", "o", "O"),
        KCHAR("P", "p", "P"), KCHAR("/", "/", "?"),
    },
    {
        KCHAR("A", "a", "A"), KCHAR("S", "s", "S"), KCHAR("D", "d", "D"),
        KCHAR("F", "f", "F"), KCHAR("G", "g", "G"), KCHAR("H", "h", "H"),
        KCHAR("J", "j", "J"), KCHAR("K", "k", "K"), KCHAR("L", "l", "L"),
        KCHAR(";", ";", ":"), KCHAR(".", ".", "."),
    },
    {
        KACT("SHIFT", KA_SHIFT, 14), KCHAR("Z", "z", "Z"),
        KCHAR("X", "x", "X"), KCHAR("C", "c", "C"), KCHAR("V", "v", "V"),
        KCHAR("B", "b", "B"), KCHAR("N", "n", "N"), KCHAR("M", "m", "M"),
        KCHAR(",", ",", "<"), KCHAR("?", "?", "?"), KCHAR("@", "@", "@"),
    },
};

static const struct keydef kb_sym0[11] = {
    KCHAR("~", "~", "~"), KCHAR("!", "!", "!"), KCHAR("@", "@", "@"),
    KCHAR("#", "#", "#"), KCHAR("$", "$", "$"), KCHAR("%", "%", "%"),
    KCHAR("^", "^", "^"), KCHAR("&", "&", "&"), KCHAR("*", "*", "*"),
    KCHAR("(", "(", "("), KCHAR(")", ")", ")"),
};
static const struct keydef kb_sym1[11] = {
    KCHAR("[", "[", "["), KCHAR("]", "]", "]"), KCHAR("{", "{", "{"),
    KCHAR("}", "}", "}"), KCHAR("|", "|", "|"), KCHAR("\\", "\\", "\\"),
    KCHAR("<", "<", "<"), KCHAR(">", ">", ">"), KCHAR("=", "=", "="),
    KCHAR("+", "+", "+"), KCHAR("_", "_", "_"),
};
static const struct keydef kb_sym2[10] = {
    KCHAR(";", ";", ";"), KCHAR(":", ":", ":"), KCHAR("'", "'", "'"),
    KCHAR("\"", "\"", "\""), KCHAR("`", "`", "`"), KCHAR(",", ",", ","),
    KCHAR(".", ".", "."), KCHAR("/", "/", "/"), KCHAR("?", "?", "?"),
    KCHAR("-", "-", "-"),
};
static const struct keydef kb_bottom[6] = {
    KACT("CTRL", KA_CTRL, 12), KACT("?123", KA_SYM, 12),
    KACT("TAB", KA_TAB, 12), KACT("SPASI", KA_CHAR, 35),
    KACT("ENTER", KA_ENTER, 16), KACT("HAPUS", KA_BACKSPACE, 13),
};
/* SPASI perlu low string sendiri; ditangani khusus lewat action KA_CHAR di
 * draw_keyboard (lihat kb_bottom[3].low di bawah ini lewat tabel terpisah). */
static const char *kb_space = " ";

static void draw_keyboard(const struct term_layout *L)
{
    int S = L->S;
    int m = L->m;
    int pad = L->pad, gap = L->gap, row_h = L->row_h;
    int y0 = L->kb_y + pad;
    int avail = fb.w - 2 * m;

    rect(0, L->kb_y, fb.w, L->kb_h, BAR_BG);
    rect(0, L->kb_y, fb.w, 1, CARD_EDGE);

    for (int r = 0; r < 4; r++) {
        const struct keydef *row = kb_norm[r];
        int n = 11;
        if (kb_sym) {
            if (r == 0) row = kb_sym0;
            else if (r == 1) row = kb_sym1;
            else if (r == 2) { row = kb_sym2; n = 10; }
            else row = kb_norm[3];
        }
        int total = 0;
        for (int i = 0; i < n; i++)
            total += row[i].weight;
        int usable = avail - gap * (n - 1);
        int y = y0 + r * (row_h + gap);
        int cum = 0;
        for (int i = 0; i < n; i++) {
            int before = cum;
            cum += row[i].weight;
            int xl = m + (int)((long)usable * before / total) + gap * i;
            int xr = m + (int)((long)usable * cum / total) + gap * i;
            int kw = xr - xl;
            int action = row[i].action;
            unsigned fill = action == KA_CHAR ? KEY_BG : KEY_SPECIAL;
            if (action == KA_ENTER || action == KA_BACKSPACE)
                fill = ORANGE_DEEP;
            if (action == KA_SHIFT && kb_shift)
                fill = ORANGE_DEEP;
            if (action == KA_CTRL && kb_ctrl)
                fill = ORANGE_DEEP;
            if (action == KA_SYM && kb_sym)
                fill = ORANGE_DEEP;
            if (action == KA_CHAR && row[i].low[0] == ' ' && row[i].low[1] == '\0')
                fill = KEY_BG;
            round_rect(xl, y, kw, row_h, 2 * S, fill);
            const char *lab = row[i].label;
            int len = (int)strlen(lab);
            int ls = S;
            int fit = (kw - 2 * S) / (6 * len > 0 ? 6 * len : 1);
            if (fit < ls)
                ls = fit;
            if (ls < 1)
                ls = 1;
            int lw = text_width(lab, ls);
            int lh = 7 * ls;
            text(xl + (kw - lw) / 2, y + (row_h - lh) / 2, ls, WHITE, lab);
            if (nkeyhits < MAX_KEYHITS) {
                struct keyhit *k = &keyhits[nkeyhits++];
                k->x = xl; k->y = y; k->w = kw; k->h = row_h;
                k->action = action;
                k->low = row[i].low;
                k->high = row[i].high;
            }
        }
    }

    /* Baris bawah: berat tombol berbeda (SPASI lebar). */
    {
        int n = 6;
        int total = 0;
        for (int i = 0; i < n; i++)
            total += kb_bottom[i].weight;
        int usable = avail - gap * (n - 1);
        int y = y0 + 4 * (row_h + gap);
        int cum = 0;
        for (int i = 0; i < n; i++) {
            int before = cum;
            cum += kb_bottom[i].weight;
            int xl = m + (int)((long)usable * before / total) + gap * i;
            int xr = m + (int)((long)usable * cum / total) + gap * i;
            int kw = xr - xl;
            int action = kb_bottom[i].action;
            const char *lab = kb_bottom[i].label;
            const char *low = kb_bottom[i].low;
            if (i == 3) { /* SPASI */
                lab = "SPASI";
                low = kb_space;
            }
            if (action == KA_SYM)
                lab = kb_sym ? "ABC" : "?123";
            unsigned fill = action == KA_CHAR ? KEY_BG : KEY_SPECIAL;
            if (action == KA_ENTER || action == KA_BACKSPACE)
                fill = ORANGE_DEEP;
            if (action == KA_CTRL && kb_ctrl)
                fill = ORANGE_DEEP;
            if (action == KA_SYM && kb_sym)
                fill = ORANGE_DEEP;
            round_rect(xl, y, kw, row_h, 2 * S, fill);
            int len = (int)strlen(lab);
            int ls = S;
            int fit = (kw - 2 * S) / (6 * len > 0 ? 6 * len : 1);
            if (fit < ls)
                ls = fit;
            if (ls < 1)
                ls = 1;
            int lw = text_width(lab, ls);
            int lh = 7 * ls;
            text(xl + (kw - lw) / 2, y + (row_h - lh) / 2, ls, WHITE, lab);
            if (nkeyhits < MAX_KEYHITS) {
                struct keyhit *k = &keyhits[nkeyhits++];
                k->x = xl; k->y = y; k->w = kw; k->h = row_h;
                k->action = action;
                k->low = low;
                k->high = kb_bottom[i].high;
            }
        }
    }
}

static void term_write_byte(char c)
{
    term_write_raw(&c, 1);
}

static void key_apply(const struct keyhit *k)
{
    if (view != VIEW_TERMINAL)
        return;
    key_count++;
    if (!term.alive) {
        /* buka shell baru kalau yang lama sudah mati */
        term_spawn(term.title, NULL);
    }
    switch (k->action) {
    case KA_SHIFT:
        kb_shift = !kb_shift;
        break;
    case KA_SYM:
        kb_sym = !kb_sym;
        break;
    case KA_CTRL:
        kb_ctrl = !kb_ctrl;
        break;
    case KA_TAB:
        term_write_str("\t");
        break;
    case KA_ENTER:
        term_write_str("\r");
        kb_ctrl = 0;
        break;
    case KA_BACKSPACE:
        term_write_byte(0x7f);
        break;
    case KA_CHAR: {
        const char *s = (kb_shift && k->high && k->high[0] ? k->high : k->low);
        if (!s || !s[0])
            break;
        if (kb_ctrl) {
            unsigned char c = (unsigned char)s[0];
            if (c >= 'a' && c <= 'z')
                c = (unsigned char)(c - 'a' + 1);
            else if (c >= 'A' && c <= 'Z')
                c = (unsigned char)(c - 'A' + 1);
            else if (c == '@')
                c = 0;
            else
                c = (unsigned char)(toupper(c) & 0x1f);
            if (c)
                term_write_byte((char)c);
            kb_ctrl = 0;
        } else {
            term_write_str(s);
        }
        if (kb_shift)
            kb_shift = 0;
        break;
    }
    default:
        break;
    }
    ui_dirty = 1;
    ui_write_state();
}

/* ------------------------------------------------------------- layar aplikasi */
static void draw_app_bar(const char *title)
{
    int S = ui_scale();
    int m = 3 * S;
    int bar_h = 9 * S;
    if (bar_h < 20)
        bar_h = 20;
    rect(0, 0, fb.w, bar_h, BAR_BG);
    rect(0, bar_h - 1, fb.w, 1, CARD_EDGE);
    int cy = bar_h / 2;
    int lr = 2 * S;
    if (lr < 6)
        lr = 6;
    logo(m + lr, cy, lr);
    int tx = m + 2 * lr + 2 * S;
    int ty = cy - 7 * S / 2;
    text(tx, ty, S, WHITE, title);

    const char *bl = "KEMBALI";
    int bw = text_width(bl, S) + 4 * S;
    int bh = bar_h - 2 * S;
    if (bh < 7 * S)
        bh = 7 * S + 2;
    int bx = fb.w - m - bw;
    int by = (bar_h - bh) / 2;
    round_rect(bx, by, bw, bh, 2 * S, CARD_EDGE);
    text(bx + 2 * S, by + (bh - 7 * S) / 2, S, WHITE, bl);
    hit_add(bx, by, bw, bh, HIT_BACK);
}

static void draw_terminal(void)
{
    struct term_layout L;
    term_layout_get(&L);
    hit_clear();
    nkeyhits = 0;
    if (term.grid && (term.cols != L.cols || term.rows != L.rows)) {
        /* layar berubah ukuran (mis. rotasi): sesuaikan grid */
        term_resize_grid(L.cols, L.rows);
    }
    gradient_v(0, fb.h, BG_TOP, BG_BOT);
    draw_app_bar(term.title[0] ? term.title : "TERMINAL");

    int ts = L.ts;
    int gw = L.cols * 6 * ts;
    int gh = L.rows * 8 * ts;
    int gx = L.term_x + (L.term_w - gw) / 2;
    int gy = L.term_y + (L.term_h - gh) / 2;
    round_rect(gx - 2 * L.S, gy - 2 * L.S, gw + 4 * L.S, gh + 4 * L.S,
               3 * L.S, TERM_BG);
    rect(gx - 2 * L.S, gy - 2 * L.S, gw + 4 * L.S, 1, CARD_EDGE);

    if (term.grid) {
        for (int r = 0; r < term.rows; r++) {
            for (int c = 0; c < term.cols; c++) {
                unsigned char ch = term.grid[(size_t)r * term.cols + c];
                if (ch > ' ')
                    text(gx + c * 6 * ts, gy + r * 8 * ts, ts,
                         0xd6e6d8, (char[]){ (char)ch, 0 });
            }
        }
        /* kursor blok oranye */
        int cx = gx + term.cx * 6 * ts;
        int cyy = gy + term.cy * 8 * ts + 7 * ts;
        rect(cx, cyy, 5 * ts, ts, ORANGE);
        if (term.cx < term.cols && term.cy < term.rows) {
            unsigned char ch = term.grid[(size_t)term.cy * term.cols + term.cx];
            if (ch > ' ')
                rect(cx, cyy, 5 * ts, ts, ORANGE_DEEP);
        }
    }
    draw_keyboard(&L);
}

static const char *input_name_or_path(const struct idev *d)
{
    return d->name[0] ? d->name : d->path;
}

static void touch_summary(char *out, size_t n)
{
    int ct = 0;
    const char *first = NULL;
    for (int i = 0; i < ninputs; i++) {
        if (idevs[i].is_touch) {
            ct++;
            if (!first)
                first = input_name_or_path(&idevs[i]);
        }
    }
    if (ct == 0)
        snprintf(out, n, "TIDAK ADA PERANGKAT SENTUH");
    else
        snprintf(out, n, "%d: %s", ct, first);
}

static void draw_settings(void)
{
    hit_clear();
    nkeyhits = 0;
    gradient_v(0, fb.h, BG_TOP, BG_BOT);
    draw_app_bar("SETELAN");
    int S = ui_scale();
    int m = 3 * S;
    int pad = 3 * S;
    int bar_h = 9 * S;
    if (bar_h < 20)
        bar_h = 20;
    int y0 = bar_h + 3 * S;
    int card_w = fb.w - 2 * m;
    int ts = (card_w - 2 * pad) / (50 * 6);
    if (ts > S)
        ts = S;
    if (ts < 1)
        ts = 1;
    int head_s = (card_w - 2 * pad) / (22 * 6);
    if (head_s > S)
        head_s = S;
    if (head_s < 2)
        head_s = 2;
    int rh = 11 * ts;
    int rows = 9;
    int card_h = pad + 7 * head_s + 3 * S + rows * rh + pad;
    if (card_h > fb.h - y0 - 3 * S)
        card_h = fb.h - y0 - 3 * S;
    round_rect(m, y0, card_w, card_h, 3 * S, CARD_BG);
    rect(m + 2 * S, y0, card_w - 4 * S, 1, CARD_EDGE);

    char host[64], ip[64], pod[64], kern[160], touch[160], last[64];
    struct utsname u;
    read_file("/etc/hostname", host, sizeof(host));
    if (!host[0])
        snprintf(host, sizeof(host), "citrusos");
    iface_ip(ip, sizeof(ip));
    snprintf(pod, sizeof(pod), "%s", podman_cached());
    if (uname(&u) == 0)
        snprintf(kern, sizeof(kern), "%s", u.release);
    else
        snprintf(kern, sizeof(kern), "LINUX");
    touch_summary(touch, sizeof(touch));
    if (last_tap_x >= 0)
        snprintf(last, sizeof(last), "%d,%d (%d TAP)", last_tap_x, last_tap_y, tap_count);
    else
        snprintf(last, sizeof(last), "BELUM ADA");

    text(m + pad, y0 + pad, head_s, GREEN, "SETELAN & UJI SENTUH");
    int ry = y0 + pad + 7 * head_s + 3 * S;
    int lx = m + pad;
    int vx = lx + 10 * 6 * ts;
    int maxw = m + card_w - pad - vx;
    const char *keys[9] = {
        "HOST", "KERNEL", "IP", "SSH", "PODMAN",
        "SENTUH", "TERAKHIR", "KEYBOARD", "CATATAN"
    };
    const char *vals[9] = {
        host, kern, ip[0] ? ip : "BELUM ADA",
        (ip[0] && ssh_listening()) ? "SIAP" : "BELUM SIAP",
        pod[0] ? pod : "TIDAK ADA", touch, last,
        "LAYAR: AKTIF DI TERMINAL",
        "TAP DI MANA SAJA UNTUK UJI KOORDINAT"
    };
    unsigned cols[9] = {
        WHITE, WHITE, ip[0] ? WHITE : RED,
        (ip[0] && ssh_listening()) ? GREEN : RED,
        pod[0] ? WHITE : DIM, WHITE, ORANGE, DIM, DIM
    };
    for (int i = 0; i < 9; i++) {
        text(lx, ry, ts, DIM, keys[i]);
        text_fit(vx, ry, ts, cols[i], vals[i], maxw);
        ry += rh;
    }
}

/* ------------------------------------------------------------- aksi tap */
static void open_terminal(const char *title, const char *cmd)
{
    view = VIEW_TERMINAL;
    if (term.alive && term.master >= 0) {
        snprintf(term.title, sizeof(term.title), "%s", title);
        if (cmd && cmd[0])
            term_write_str(cmd);
    } else {
        term_spawn(title, cmd);
    }
    ui_dirty = 1;
}

static void handle_tap(int x, int y)
{
    last_tap_x = x;
    last_tap_y = y;
    tap_count++;
    if (view == VIEW_TERMINAL) {
        for (int i = 0; i < nkeyhits; i++) {
            struct keyhit *k = &keyhits[i];
            if (x >= k->x && x < k->x + k->w &&
                y >= k->y && y < k->y + k->h) {
                key_apply(k);
                return;
            }
        }
    }
    int id = hit_find(x, y);
    if (id == HIT_BACK) {
        view = VIEW_DESKTOP;
    } else if (id == HIT_DOCK_TERMINAL) {
        open_terminal("TERMINAL", NULL);
    } else if (id == HIT_DOCK_FILES) {
        open_terminal("BERKAS",
                      "ls -la /; echo; echo 'ketik: cd /root untuk direktori rumah'\n");
    } else if (id == HIT_DOCK_WADAH) {
        open_terminal("WADAH",
                      "echo '== WADAH JALAN =='; docker ps -a 2>&1; echo; "
                      "echo '== IMAGE =='; docker images 2>&1\n");
    } else if (id == HIT_DOCK_SETELAN) {
        view = VIEW_SETTINGS;
    }
    ui_dirty = 1; /* di SETELAN: tap di mana saja memperbarui koordinat */
    ui_write_state();
}

/* ------------------------------------------------------ input evdev mentah */
static int bit_isset(const unsigned long *bits, int n)
{
    size_t per = 8 * sizeof(unsigned long);
    return (int)((bits[n / (int)per] >> (n % (int)per)) & 1UL);
}

static void load_touch_calib(void)
{
    memset(&touch_cal, 0, sizeof(touch_cal));
    FILE *f = fopen("/etc/citrus-touch.conf", "r");
    if (!f)
        return;
    char line[128];
    while (fgets(line, sizeof(line), f)) {
        char *p = line;
        while (*p == ' ' || *p == '\t')
            p++;
        if (strncmp(p, "swap", 4) == 0)
            touch_cal.swap = 1;
        else if (strncmp(p, "invx", 4) == 0)
            touch_cal.invx = 1;
        else if (strncmp(p, "invy", 4) == 0)
            touch_cal.invy = 1;
    }
    fclose(f);
}

static void map_touch(const struct idev *d, int *ox, int *oy)
{
    long dx = (long)d->maxx - d->minx;
    long dy = (long)d->maxy - d->miny;
    if (dx <= 0)
        dx = 1;
    if (dy <= 0)
        dy = 1;
    long rx = (long)d->raw_x - d->minx;
    long ry = (long)d->raw_y - d->miny;
    if (rx < 0) rx = 0;
    if (rx > dx) rx = dx;
    if (ry < 0) ry = 0;
    if (ry > dy) ry = dy;
    /* Kalau rentang mentah sumbu panjang berbeda dari orientasi layar, tukar
     * otomatis. Di HP 1080x2340 ini biasanya sudah cocok; file kalibrasi
     * /etc/citrus-touch.conf bisa memaksa swap/invx/invy bila panel terbalik. */
    int auto_swap = (fb.h > fb.w && dx > dy) || (fb.w > fb.h && dy > dx);
    int sw = touch_cal.swap ^ auto_swap;
    int sx, sy;
    if (sw) {
        sx = (int)(ry * (fb.w - 1) / dy);
        sy = (int)(rx * (fb.h - 1) / dx);
    } else {
        sx = (int)(rx * (fb.w - 1) / dx);
        sy = (int)(ry * (fb.h - 1) / dy);
    }
    if (touch_cal.invx)
        sx = fb.w - 1 - sx;
    if (touch_cal.invy)
        sy = fb.h - 1 - sy;
    if (sx < 0) sx = 0;
    if (sx >= fb.w) sx = fb.w - 1;
    if (sy < 0) sy = 0;
    if (sy >= fb.h) sy = fb.h - 1;
    *ox = sx;
    *oy = sy;
}

static char key_to_char(int code, int shift)
{
    switch (code) {
    case KEY_A: return shift ? 'A' : 'a';
    case KEY_B: return shift ? 'B' : 'b';
    case KEY_C: return shift ? 'C' : 'c';
    case KEY_D: return shift ? 'D' : 'd';
    case KEY_E: return shift ? 'E' : 'e';
    case KEY_F: return shift ? 'F' : 'f';
    case KEY_G: return shift ? 'G' : 'g';
    case KEY_H: return shift ? 'H' : 'h';
    case KEY_I: return shift ? 'I' : 'i';
    case KEY_J: return shift ? 'J' : 'j';
    case KEY_K: return shift ? 'K' : 'k';
    case KEY_L: return shift ? 'L' : 'l';
    case KEY_M: return shift ? 'M' : 'm';
    case KEY_N: return shift ? 'N' : 'n';
    case KEY_O: return shift ? 'O' : 'o';
    case KEY_P: return shift ? 'P' : 'p';
    case KEY_Q: return shift ? 'Q' : 'q';
    case KEY_R: return shift ? 'R' : 'r';
    case KEY_S: return shift ? 'S' : 's';
    case KEY_T: return shift ? 'T' : 't';
    case KEY_U: return shift ? 'U' : 'u';
    case KEY_V: return shift ? 'V' : 'v';
    case KEY_W: return shift ? 'W' : 'w';
    case KEY_X: return shift ? 'X' : 'x';
    case KEY_Y: return shift ? 'Y' : 'y';
    case KEY_Z: return shift ? 'Z' : 'z';
    case KEY_1: return shift ? '!' : '1';
    case KEY_2: return shift ? '@' : '2';
    case KEY_3: return shift ? '#' : '3';
    case KEY_4: return shift ? '$' : '4';
    case KEY_5: return shift ? '%' : '5';
    case KEY_6: return shift ? '^' : '6';
    case KEY_7: return shift ? '&' : '7';
    case KEY_8: return shift ? '*' : '8';
    case KEY_9: return shift ? '(' : '9';
    case KEY_0: return shift ? ')' : '0';
    case KEY_SPACE: return ' ';
    case KEY_MINUS: return shift ? '_' : '-';
    case KEY_EQUAL: return shift ? '+' : '=';
    case KEY_LEFTBRACE: return shift ? '{' : '[';
    case KEY_RIGHTBRACE: return shift ? '}' : ']';
    case KEY_BACKSLASH: return shift ? '|' : '\\';
    case KEY_SEMICOLON: return shift ? ':' : ';';
    case KEY_APOSTROPHE: return shift ? '"' : '\'';
    case KEY_GRAVE: return shift ? '~' : '`';
    case KEY_COMMA: return shift ? '<' : ',';
    case KEY_DOT: return shift ? '>' : '.';
    case KEY_SLASH: return shift ? '?' : '/';
    default: return 0;
    }
}

static void handle_kbd_key(struct idev *d, int code, int value)
{
    if (code == KEY_LEFTSHIFT || code == KEY_RIGHTSHIFT) {
        d->kbd_shift = value ? 1 : 0;
        return;
    }
    if (code == KEY_LEFTCTRL || code == KEY_RIGHTCTRL) {
        d->kbd_ctrl = value ? 1 : 0;
        return;
    }
    if (value == 0 || view != VIEW_TERMINAL)
        return;
    if (!term.alive) {
        term_spawn(term.title, NULL);
        if (!term.alive)
            return;
    }
    switch (code) {
    case KEY_ENTER:
    case KEY_KPENTER:
        term_write_str("\r");
        ui_dirty = 1;
        return;
    case KEY_BACKSPACE:
        term_write_byte(0x7f);
        ui_dirty = 1;
        return;
    case KEY_TAB:
        term_write_str("\t");
        ui_dirty = 1;
        return;
    case KEY_ESC:
        term_write_byte(0x1b);
        ui_dirty = 1;
        return;
    case KEY_UP:
        term_write_str("\x1b[A");
        ui_dirty = 1;
        return;
    case KEY_DOWN:
        term_write_str("\x1b[B");
        ui_dirty = 1;
        return;
    case KEY_RIGHT:
        term_write_str("\x1b[C");
        ui_dirty = 1;
        return;
    case KEY_LEFT:
        term_write_str("\x1b[D");
        ui_dirty = 1;
        return;
    default:
        break;
    }
    char c = key_to_char(code, d->kbd_shift);
    if (!c)
        return;
    if (d->kbd_ctrl) {
        unsigned char u = (unsigned char)c;
        if (u >= 'a' && u <= 'z')
            u = (unsigned char)(u - 'a' + 1);
        else if (u >= 'A' && u <= 'Z')
            u = (unsigned char)(u - 'A' + 1);
        else if (u == '@')
            u = 0;
        else
            u = (unsigned char)(toupper(u) & 0x1f);
        if (u)
            term_write_byte((char)u);
        d->kbd_ctrl = 0;
    } else {
        term_write_byte(c);
    }
    if (d->kbd_shift)
        d->kbd_shift = 0;
    ui_dirty = 1;
}

static int ui_debug(void)
{
    static int on = -1;
    if (on < 0)
        on = access("/run/citrus-ui.debug", F_OK) == 0;
    return on;
}

static void input_event_one(struct idev *d, const struct input_event *ev)
{
    if (ui_debug())
        fprintf(stderr, "citrus-ui: ev type=%u code=%u value=%d\n",
                ev->type, ev->code, ev->value);
    int tap_threshold = (fb.w < fb.h ? fb.w : fb.h) / 20;
    if (tap_threshold < 24)
        tap_threshold = 24;
    if (ev->type == EV_ABS) {
        if (ev->code == ABS_X || ev->code == ABS_MT_POSITION_X)
            d->raw_x = ev->value;
        else if (ev->code == ABS_Y || ev->code == ABS_MT_POSITION_Y)
            d->raw_y = ev->value;
        else if (ev->code == ABS_MT_TRACKING_ID) {
            if (ev->value < 0)
                d->down = 0;
            else if (!d->down)
                d->down = 1;
        }
    } else if (ev->type == EV_KEY) {
        if (d->is_touch && (ev->code == BTN_TOUCH || ev->code == BTN_LEFT)) {
            if (ev->value == 1) {
                d->down = 1;
            } else if (ev->value == 0) {
                d->down = 0;
            }
        } else if (d->is_kbd) {
            handle_kbd_key(d, ev->code, ev->value);
        }
    } else if (ev->type == EV_SYN && ev->code == SYN_REPORT && d->is_touch) {
        int x, y;
        map_touch(d, &x, &y);
        if (d->down) {
            if (!d->started) {
                d->started = 1;
                d->moved = 0;
                d->tap_x = x;
                d->tap_y = y;
            } else if (abs(x - d->tap_x) > tap_threshold ||
                       abs(y - d->tap_y) > tap_threshold) {
                d->moved = 1;
            }
        } else if (d->started) {
            d->started = 0;
            if (!d->moved)
                handle_tap(d->tap_x, d->tap_y);
            ui_dirty = 1;
        }
    }
}

static void input_remove(int idx)
{
    if (idx < 0 || idx >= ninputs)
        return;
    if (idevs[idx].fd >= 0)
        close(idevs[idx].fd);
    for (int i = idx; i < ninputs - 1; i++)
        idevs[i] = idevs[i + 1];
    ninputs--;
}

static void input_scan(void)
{
    DIR *dir = opendir("/dev/input");
    if (!dir)
        return;
    struct dirent *de;
    while ((de = readdir(dir)) != NULL) {
        if (strncmp(de->d_name, "event", 5) != 0)
            continue;
        char path[96];
        if (strlen(de->d_name) > 50)
            continue;
        snprintf(path, sizeof(path), "/dev/input/%.50s", de->d_name);
        int dup = 0;
        for (int i = 0; i < ninputs; i++)
            if (strcmp(idevs[i].path, path) == 0) {
                dup = 1;
                break;
            }
        if (dup || ninputs >= MAX_IDEVS)
            continue;
        int fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
        if (fd < 0)
            continue;

        unsigned long evb[8];
        unsigned long kbits[(KEY_MAX / (8 * sizeof(unsigned long))) + 2];
        unsigned long abits[(ABS_MAX / (8 * sizeof(unsigned long))) + 2];
        memset(evb, 0, sizeof(evb));
        memset(kbits, 0, sizeof(kbits));
        memset(abits, 0, sizeof(abits));
        if (ioctl(fd, EVIOCGBIT(0, sizeof(evb)), evb) < 0) {
            close(fd);
            continue;
        }
        ioctl(fd, EVIOCGBIT(EV_KEY, sizeof(kbits)), kbits);
        ioctl(fd, EVIOCGBIT(EV_ABS, sizeof(abits)), abits);

        int is_kbd = bit_isset(evb, EV_KEY) &&
                     (bit_isset(kbits, KEY_A) || bit_isset(kbits, KEY_ENTER));
        int has_abs = bit_isset(evb, EV_ABS) &&
                      (bit_isset(abits, ABS_MT_POSITION_X) ||
                       bit_isset(abits, ABS_X));
        int has_press = bit_isset(kbits, BTN_TOUCH) || bit_isset(kbits, BTN_LEFT);
        int is_touch = has_abs && has_press;
        if (!is_kbd && !is_touch) {
            close(fd);
            continue;
        }

        struct idev *d = &idevs[ninputs];
        memset(d, 0, sizeof(*d));
        d->fd = fd;
        snprintf(d->path, sizeof(d->path), "%.95s", path);
        ioctl(fd, EVIOCGNAME(sizeof(d->name)), d->name);
        d->name[sizeof(d->name) - 1] = '\0';
        d->is_kbd = is_kbd;
        d->is_touch = is_touch;
        if (is_touch) {
            struct input_absinfo ai;
            memset(&ai, 0, sizeof(ai));
            int codex = bit_isset(abits, ABS_MT_POSITION_X) ?
                        ABS_MT_POSITION_X : ABS_X;
            int codey = bit_isset(abits, ABS_MT_POSITION_Y) ?
                        ABS_MT_POSITION_Y : ABS_Y;
            if (ioctl(fd, EVIOCGABS(codex), &ai) == 0) {
                d->minx = ai.minimum;
                d->maxx = ai.maximum;
            }
            if (ioctl(fd, EVIOCGABS(codey), &ai) == 0) {
                d->miny = ai.minimum;
                d->maxy = ai.maximum;
            }
            if (d->maxx <= d->minx) {
                d->minx = 0;
                d->maxx = fb.w - 1;
            }
            if (d->maxy <= d->miny) {
                d->miny = 0;
                d->maxy = fb.h - 1;
            }
        }
        fprintf(stderr, "citrus-ui: input %s %s %s\n", d->path,
                d->is_touch ? "SENTUH" : "TOMBOL",
                d->name[0] ? d->name : "(tanpa nama)");
        ninputs++;
        input_seq++;
        ui_write_state();
    }
    closedir(dir);
    ui_write_state();
}

/* Ringkasan keadaan UI untuk uji QEMU / verifikasi SSH (bukan pengganti
 * gambar layar, hanya memudahkan skrip memastikan tap benar-benar diproses). */
static void ui_write_state(void)
{
    static const char *vnames[] = {"desktop", "terminal", "settings"};
    const char *vn = (view >= 0 && view <= 2) ? vnames[view] : "?";
    char tmp[256];
    int n = snprintf(tmp, sizeof(tmp),
                     "view=%s\ntitle=%s\ntaps=%d\nkeys=%d\nlast=%d,%d\n"
                     "term=%s\ninputs=%d\ninputseq=%d\n",
                     vn, term.title[0] ? term.title : "-", tap_count,
                     key_count, last_tap_x, last_tap_y,
                     term.alive ? "alive" : "dead", ninputs, input_seq);
    if (n <= 0)
        return;
    const char *p = "/run/citrus-ui.state";
    FILE *f = fopen("/run/citrus-ui.state.tmp", "w");
    if (!f)
        return;
    fwrite(tmp, 1, (size_t)n, f);
    fclose(f);
    rename("/run/citrus-ui.state.tmp", p);
}

/* Buat node /dev/input/eventN untuk perangkat uinput bernama citrus-tap.
 * Kernel generik VM tidak punya devtmpfs/uevent helper, jadi node harus
 * dibuat manual dari sysfs; di HP mdev biasanya sudah melakukannya. */
static int make_tap_node(void)
{
    int made = 0;
    mkdir("/dev/input", 0755);
    DIR *dir = opendir("/sys/class/input");
    if (!dir)
        return 0;
    struct dirent *de;
    while ((de = readdir(dir)) != NULL) {
        if (strncmp(de->d_name, "event", 5) != 0)
            continue;
        char np[128], dp[160], dev[64];
        snprintf(np, sizeof(np), "/sys/class/input/%.40s/device/name",
                 de->d_name);
        FILE *f = fopen(np, "r");
        if (!f)
            continue;
        char nm[64] = {0};
        if (!fgets(nm, sizeof(nm), f)) {
            fclose(f);
            continue;
        }
        fclose(f);
        if (strncmp(nm, "citrus-tap", 10) != 0)
            continue;
        snprintf(dp, sizeof(dp), "/sys/class/input/%.40s/dev", de->d_name);
        f = fopen(dp, "r");
        if (!f)
            continue;
        if (!fgets(dev, sizeof(dev), f)) {
            fclose(f);
            continue;
        }
        fclose(f);
        unsigned maj = 0, min = 0;
        if (sscanf(dev, "%u:%u", &maj, &min) != 2)
            continue;
        char path[128];
        snprintf(path, sizeof(path), "/dev/input/%.60s", de->d_name);
        unlink(path);
        if (mknod(path, S_IFCHR | 0666, makedev(maj, min)) == 0) {
            fprintf(stderr, "citrus-ui: node uji %s (%u:%u)\n", path, maj,
                    min);
            made++;
        }
    }
    closedir(dir);
    return made;
}

/* Tunggu event input atau output terminal. Mengembalikan 1 kalau ada yang
 * berubah (pemanggil menggambar ulang). */
static int input_poll_once(int timeout_ms)
{
    struct pollfd pfds[MAX_IDEVS + 1];
    int map[MAX_IDEVS + 1];
    int n = 0;
    for (int i = 0; i < ninputs; i++) {
        pfds[n].fd = idevs[i].fd;
        pfds[n].events = POLLIN;
        pfds[n].revents = 0;
        map[n] = i;
        n++;
    }
    int term_idx = -1;
    if (term.master >= 0) {
        term_idx = n;
        pfds[n].fd = term.master;
        pfds[n].events = POLLIN;
        pfds[n].revents = 0;
        map[n] = -1;
        n++;
    }
    int rc = poll(pfds, (nfds_t)n, timeout_ms);
    if (rc <= 0)
        return 0;
    int changed = 0;
    /* Proses dari indeks terbesar supaya input_remove tidak menggeser yang
     * belum diproses. */
    for (int pi = n - 1; pi >= 0; pi--) {
        if (!(pfds[pi].revents & (POLLIN | POLLERR | POLLHUP | POLLNVAL)))
            continue;
        if (pi == term_idx) {
            if (term_pump())
                changed = 1;
            continue;
        }
        int idx = map[pi];
        if (idx < 0 || idx >= ninputs)
            continue;
        struct input_event evs[64];
        int dead = 0;
        for (;;) {
            ssize_t rd = read(idevs[idx].fd, evs, sizeof(evs));
            if (rd > 0) {
                if (ui_debug())
                    fprintf(stderr, "citrus-ui: read %d byte\n", (int)rd);
                int cnt = (int)(rd / (ssize_t)sizeof(struct input_event));
                for (int k = 0; k < cnt; k++)
                    input_event_one(&idevs[idx], &evs[k]);
            } else if (rd < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
                break;
            } else if (rd < 0 && errno == EINTR) {
                continue;
            } else {
                dead = 1;
                break;
            }
        }
        if (dead)
            input_remove(idx);
    }
    return changed;
}

/* ------------------------------------------------------ injeksi tap (uji) */
/* `citrus-ui --tap X Y [X Y ...]` membuat perangkat sentuh virtual lewat
 * /dev/uinput lalu mengetuk koordinat layar. Dipakai untuk menguji alur
 * sentuh di QEMU dan untuk kendali jarak jauh lewat SSH di HP. */
/* Baca satu angka dari /run/citrus-ui.state (mis. "taps" atau "inputseq"). */
static int state_int(const char *key, int *out)
{
    FILE *f = fopen("/run/citrus-ui.state", "r");
    if (!f)
        return -1;
    size_t kl = strlen(key);
    char line[256];
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, key, kl) == 0 && line[kl] == '=') {
            fclose(f);
            *out = atoi(line + kl + 1);
            return 0;
        }
    }
    fclose(f);
    return -1;
}

/* Tunggu sampai state UI memenuhi: key >= target (timeout ms).
 * Mengembalikan 0 kalau tercapai, -1 kalau habis waktu. */
static int wait_state_ge(const char *key, int target, int timeout_ms)
{
    int steps = timeout_ms / 100;
    if (steps < 1)
        steps = 1;
    for (int i = 0; i < steps; i++) {
        int v = 0;
        if (state_int(key, &v) == 0 && v >= target)
            return 0;
        usleep(100000);
    }
    return -1;
}

static int inject_taps(int w, int h, int (*pts)[2], int npts)
{
    int taps0 = 0, seq0 = 0;
    if (state_int("taps", &taps0) < 0) {
        fprintf(stderr, "citrus-ui: --tap butuh UI yang berjalan "
                        "(state /run/citrus-ui.state tidak ada)\n");
        return -1;
    }
    if (state_int("inputseq", &seq0) < 0)
        seq0 = 0;

    int fd = open("/dev/uinput", O_WRONLY | O_NONBLOCK);
    if (fd < 0 && errno == ENOENT) {
        /* Di VM tanpa devtmpfs node bisa belum dibuat; uinput selalu 10:223. */
        if (mknod("/dev/uinput", S_IFCHR | 0666, makedev(10, 223)) == 0)
            fd = open("/dev/uinput", O_WRONLY | O_NONBLOCK);
    }
    if (fd < 0) {
        fprintf(stderr, "citrus-ui: /dev/uinput tidak bisa dibuka: %s\n",
                strerror(errno));
        return -1;
    }
    ioctl(fd, UI_SET_EVBIT, EV_SYN);
    ioctl(fd, UI_SET_EVBIT, EV_KEY);
    ioctl(fd, UI_SET_EVBIT, EV_ABS);
    ioctl(fd, UI_SET_KEYBIT, BTN_TOUCH);
    ioctl(fd, UI_SET_KEYBIT, BTN_LEFT);
    ioctl(fd, UI_SET_ABSBIT, ABS_X);
    ioctl(fd, UI_SET_ABSBIT, ABS_Y);
    ioctl(fd, UI_SET_ABSBIT, ABS_MT_POSITION_X);
    ioctl(fd, UI_SET_ABSBIT, ABS_MT_POSITION_Y);

    struct uinput_user_dev uidev;
    memset(&uidev, 0, sizeof(uidev));
    snprintf(uidev.name, UINPUT_MAX_NAME_SIZE, "citrus-tap");
    uidev.id.bustype = BUS_USB;
    uidev.id.vendor = 0x1;
    uidev.id.product = 0x1;
    uidev.id.version = 1;
    uidev.absmin[ABS_X] = 0;
    uidev.absmax[ABS_X] = w - 1;
    uidev.absmin[ABS_Y] = 0;
    uidev.absmax[ABS_Y] = h - 1;
    uidev.absmin[ABS_MT_POSITION_X] = 0;
    uidev.absmax[ABS_MT_POSITION_X] = w - 1;
    uidev.absmin[ABS_MT_POSITION_Y] = 0;
    uidev.absmax[ABS_MT_POSITION_Y] = h - 1;
    if (write(fd, &uidev, sizeof(uidev)) != (ssize_t)sizeof(uidev)) {
        close(fd);
        return -1;
    }
    if (ioctl(fd, UI_DEV_CREATE) < 0) {
        close(fd);
        return -1;
    }
    /* Buat node /dev/input/eventN manual (kernel generik VM tidak punya
     * devtmpfs/uevent-helper; di HP mdev yang melakukannya). */
    int made = 0;
    for (int try = 0; try < 30 && !made; try++) {
        made = make_tap_node();
        if (!made)
            usleep(50000);
    }
    if (!made)
        fprintf(stderr, "citrus-ui: node /dev/input untuk citrus-tap tidak "
                        "dibuat\n");

    /* Jangan menebak waktu: tunggu UI benar-benar membuka perangkat ini
     * (inputseq naik) baru kirim event. Event yang dikirim sebelum fd dibuka
     * memang hilang di evdev. Di QEMU TCG UI bisa sibuk menggambar beberapa
     * detik, jadi perangkat uinput ditahan hidup sampai tap diproses. */
    if (wait_state_ge("inputseq", seq0 + 1, 30000) < 0) {
        fprintf(stderr, "citrus-ui: UI tidak membuka perangkat uji dalam 30s\n");
        ioctl(fd, UI_DEV_DESTROY);
        close(fd);
        return -1;
    }
    usleep(100000); /* pastikan fd UI sudah aktif sebelum event pertama */

    for (int i = 0; i < npts; i++) {
        int x = pts[i][0], y = pts[i][1];
        if (x < 0) x = 0;
        if (x >= w) x = w - 1;
        if (y < 0) y = 0;
        if (y >= h) y = h - 1;
        struct input_event ev;
        struct timeval tv;
        gettimeofday(&tv, NULL);
#define EMIT(t, c, v) do { \
            memset(&ev, 0, sizeof(ev)); \
            ev.time = tv; ev.type = (t); ev.code = (c); ev.value = (v); \
            if (write(fd, &ev, sizeof(ev)) < 0) { /* ignore */ } \
        } while (0)
        EMIT(EV_ABS, ABS_X, x);
        EMIT(EV_ABS, ABS_Y, y);
        EMIT(EV_ABS, ABS_MT_POSITION_X, x);
        EMIT(EV_ABS, ABS_MT_POSITION_Y, y);
        EMIT(EV_KEY, BTN_TOUCH, 1);
        EMIT(EV_SYN, SYN_REPORT, 0);
        usleep(120000);
        EMIT(EV_KEY, BTN_TOUCH, 0);
        EMIT(EV_SYN, SYN_REPORT, 0);
#undef EMIT
        /* Tunggu tap ini benar-benar diproses UI sebelum lanjut/menutup
         * perangkat; event yang masih antre bisa terbuang saat disconnect. */
        if (wait_state_ge("taps", taps0 + i + 1, 30000) < 0) {
            fprintf(stderr, "citrus-ui: tap %d,%d tidak diproses dalam 30s\n",
                    x, y);
            ioctl(fd, UI_DEV_DESTROY);
            close(fd);
            return -1;
        }
    }
    usleep(150000);
    ioctl(fd, UI_DEV_DESTROY);
    close(fd);
    return 0;
}

int main(int argc, char **argv)
{
    int once = 0;
    int wait_s = 0;
    const char *dump = NULL;
    const char *boot = NULL;
    int boot_pct = 0;
    int taps[32][2];
    int ntaps = 0;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--once") == 0)
            once = 1;
        else if (strcmp(argv[i], "--dump") == 0 && i + 1 < argc)
            dump = argv[++i];
        else if (strcmp(argv[i], "--wait") == 0 && i + 1 < argc)
            wait_s = atoi(argv[++i]);
        else if (strcmp(argv[i], "--boot") == 0 && i + 1 < argc) {
            boot = argv[++i];
            if (i + 1 < argc && isdigit((unsigned char)argv[i + 1][0]))
                boot_pct = atoi(argv[++i]);
        } else if (strcmp(argv[i], "--tap") == 0) {
            while (i + 2 < argc &&
                   isdigit((unsigned char)argv[i + 1][0]) &&
                   isdigit((unsigned char)argv[i + 2][0]) &&
                   ntaps < 32) {
                taps[ntaps][0] = atoi(argv[i + 1]);
                taps[ntaps][1] = atoi(argv[i + 2]);
                ntaps++;
                i += 2;
            }
        }
    }

    signal(SIGPIPE, SIG_IGN);

    const char *paths[] = {"/dev/fb0", "/dev/graphics/fb0", NULL};
    int ok = -1;
    for (int i = 0; paths[i]; i++) {
        if (access(paths[i], F_OK) == 0 && screen_open(paths[i]) == 0) {
            ok = i;
            break;
        }
    }
    if (ok < 0) {
        fprintf(stderr, "citrus-ui: framebuffer tidak ditemukan\n");
        if (wait_s > 0)
            sleep((unsigned)wait_s);
        return 0; /* bukan error: s6 tidak perlu mengulang cepat */
    }
    fprintf(stderr, "citrus-ui: %s %dx%d %dbpp\n",
            paths[ok], fb.w, fb.h, fb.bypp * 8);

    if (dump) {
        int rc = dump_ppm(dump);
        screen_close(0);
        if (rc != 0)
            fprintf(stderr, "citrus-ui: gagal menulis %s\n", dump);
        return rc == 0 ? 0 : 1;
    }

    if (boot) {
        draw_boot(boot, boot_pct);
        screen_close(0); /* layar boot tidak perlu VT: tidak ada teks lain */
        return 0;
    }

    if (ntaps > 0) {
        int rc = inject_taps(fb.w, fb.h, taps, ntaps);
        screen_close(0);
        return rc == 0 ? 0 : 1;
    }

    screen_graphics(1);

    if (once) {
        long cache = -1;
        draw_desktop(&cache);
        screen_close(0); /* biarkan mode grafis: service lain yang menggambar */
        return 0;
    }

    load_touch_calib();
    input_scan();
    ui_write_state();
    long cache = -1;
    time_t last_scan = time(NULL);
    time_t last_slow = time(NULL);
    time_t last_draw = 0;
    for (;;) {
        input_poll_once(250);
        time_t now = time(NULL);
        /* Perangkat input bisa muncul belakangan (touchscreen probe setelah
         * firmware termuat, atau keyboard USB dicolok). Pindai tiap detik. */
        if (now != last_scan) {
            input_scan();
            last_scan = now;
        }
        /* Data mahal (popen) diperbarui tiap 5 menit. PENTING: waktu diambil
         * SETELAH gambar selesai — di QEMU TCG satu gambar/popen bisa lebih
         * lama dari interval, dan kalau memakai `now` sebelum menggambar UI
         * akan menggambar/popen terus-menerus tanpa pernah membaca sentuh. */
        if (now - last_slow >= 300)
            cache = -1;
        if (ui_dirty || now - last_draw >= 5) {
            int slow = cache < 0;
            if (view == VIEW_DESKTOP)
                draw_desktop(&cache);
            else if (view == VIEW_TERMINAL)
                draw_terminal();
            else
                draw_settings();
            fflush(NULL);
            ui_dirty = 0;
            last_draw = time(NULL);
            if (slow)
                last_slow = time(NULL);
        }
    }
}
