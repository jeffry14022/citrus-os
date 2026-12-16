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
// Pakai  : citrus-ui [--once] [--wait DETIK]

#define _GNU_SOURCE
#include <ctype.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <linux/fb.h>
#include <linux/kd.h>
#include <linux/vt.h>
#include <netinet/in.h>
#include <arpa/inet.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/utsname.h>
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

static void px(int x, int y, unsigned rgb)
{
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

static void rect(int x, int y, int w, int h, unsigned rgb)
{
    if (w <= 0 || h <= 0)
        return;
    for (int j = 0; j < h; j++)
        for (int i = 0; i < w; i++)
            px(x + i, y + j, rgb);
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
    int n = 0;
    FILE *p = popen("ls /etc/s6/services 2>/dev/null | wc -l", "r");
    if (!p)
        return 0;
    if (fscanf(p, "%d", &n) != 1)
        n = 0;
    pclose(p);
    return n;
}

static void podman_version(char *out, size_t n)
{
    out[0] = '\0';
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
#define BG      0x0a1512
#define PANEL   0x10231b
#define GREEN   0x7ee787
#define DIM     0x8b9a8f
#define WHITE   0xf0f6f0
#define ORANGE  0xffb86b
#define RED     0xff6b6b

static void draw(long *nsvc_cache)
{
    char host[64], ip[64], pod[64], up[64], kern[160], tmp[128];
    struct utsname u;
    int ssh_ok;

    read_file("/etc/hostname", host, sizeof(host));
    if (!host[0])
        snprintf(host, sizeof(host), "citrusos");
    iface_ip(ip, sizeof(ip));
    podman_version(pod, sizeof(pod));
    uptime_str(up, sizeof(up));
    if (uname(&u) == 0)
        snprintf(kern, sizeof(kern), "%s %s", u.sysname, u.release);
    else
        snprintf(kern, sizeof(kern), "LINUX");
    ssh_ok = ssh_listening();
    if (*nsvc_cache < 0)
        *nsvc_cache = count_services();

    /* Ukuran layar HP (1080x2340) dan QEMU (1024x768) jauh berbeda: skala ikut
     * tinggi DAN lebar supaya judul tidak pernah keluar layar. */
    int S = fb.h / 210;
    int sw = fb.w / 130;
    if (sw < S)
        S = sw;
    if (S < 2)
        S = 2;
    int m = 20 * S;
    int title_s = S + 1;
    int label_s = S;
    int value_s = S + 1;

    rect(0, 0, fb.w, fb.h, BG);
    rect(0, 0, fb.w, 3 * S, GREEN);
    circle(m + 20 * S, 46 * S, 20 * S, GREEN);
    circle(m + 20 * S, 46 * S, 13 * S, BG);
    circle(m + 20 * S, 46 * S, 6 * S, GREEN);

    text(m + 52 * S, 24 * S, title_s, GREEN, "CITRUS OS");
    text(m + 52 * S, 24 * S + 9 * title_s, S, DIM, "LINUX HOME SERVER - BOOT OK");

    int y = 88 * S;
    rect(m, y, fb.w - 2 * m, 2, PANEL);
    y += 18 * S;

    struct { const char *k; const char *v; unsigned warna; } rows[8];
    int n = 0;
    rows[n].k = "HOST";     rows[n].v = host;    rows[n].warna = WHITE; n++;
    rows[n].k = "KERNEL";   rows[n].v = kern;    rows[n].warna = WHITE; n++;
    rows[n].k = "IP";       rows[n].v = ip[0] ? ip : "BELUM ADA";
    rows[n].warna = ip[0] ? WHITE : RED; n++;
    rows[n].k = "SSH";      rows[n].v = ip[0] ? "ROOT@IP SIAP" : "MENUNGGU IP";
    rows[n].warna = (ip[0] && ssh_ok) ? ORANGE : RED; n++;
    snprintf(tmp, sizeof(tmp), "%ld SERVICE%s", *nsvc_cache,
             *nsvc_cache == 1 ? "" : "S");
    rows[n].k = "S6";       rows[n].v = tmp;     rows[n].warna = WHITE; n++;
    rows[n].k = "PODMAN";   rows[n].v = pod[0] ? pod : "TIDAK ADA";
    rows[n].warna = pod[0] ? WHITE : DIM; n++;
    rows[n].k = "UPTIME";   rows[n].v = up;      rows[n].warna = WHITE; n++;

    int lx = m;
    /* Kolom nilai diberi jarak 8 karakter supaya label terpanjang (KERNEL,
     * PODMAN, UPTIME) tidak menabrak nilainya. */
    int vx = m + 8 * 6 * label_s;
    for (int i = 0; i < n; i++) {
        text(lx, y, label_s, DIM, rows[i].k);
        text(vx, y, value_s, rows[i].warna, rows[i].v);
        y += 15 * S;
    }

    /* status bawah */
    int by = fb.h - 30 * S;
    rect(m, by - 10 * S, fb.w - 2 * m, 2, PANEL);
    if (ssh_ok && ip[0])
        text(lx, by, value_s, GREEN, "SSHD SIAP - SILAKAN SSH MASUK");
    else if (ip[0])
        text(lx, by, value_s, ORANGE, "IP ADA - SSHD BELUM SIAP");
    else
        text(lx, by, value_s, RED, "MENUNGGU JARINGAN");

    /* jam kanan atas */
    time_t t = time(NULL);
    struct tm tm;
    localtime_r(&t, &tm);
    char clock[16];
    snprintf(clock, sizeof(clock), "%02d:%02d:%02d", tm.tm_hour, tm.tm_min, tm.tm_sec);
    text(fb.w - m - text_width(clock, S), m / 2 + 4 * S, S, DIM, clock);
}

int main(int argc, char **argv)
{
    int once = 0;
    int wait_s = 0;

    for (int i = 1; i < argc; i++) {
        if (strcmp(argv[i], "--once") == 0)
            once = 1;
        else if (strcmp(argv[i], "--wait") == 0 && i + 1 < argc)
            wait_s = atoi(argv[++i]);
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

    screen_graphics(1);

    if (once) {
        long cache = -1;
        draw(&cache);
        screen_close(0); /* biarkan mode grafis: service lain yang menggambar */
        return 0;
    }
    long cache = -1;
    long tick = 0;
    for (;;) {
        /* Informasi yang mahal (popen) diambil ulang tiap 60 detik saja. */
        if (tick % 12 == 0)
            cache = -1;
        draw(&cache);
        fflush(NULL);
        sleep(5);
        tick++;
    }
}
