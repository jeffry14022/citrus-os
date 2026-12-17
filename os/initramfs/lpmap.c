/*
 * lpmap — petakan satu partisi logical Android (LP metadata, format
 * `super`) menjadi device-mapper linear di initramfs Citrus OS.
 *
 *   lpmap /dev/block/vda13 system
 *
 * Hasil: /dev/block/mapper/system (block device) yang isinya persis partisi
 * logical `system` di dalam partisi fisik `super`. Tidak butuh udev/dmsetup;
 * cukup ioctl device-mapper. Di HP Poco M3 dm-linear sudah menyatu di kernel;
 * di QEMU dimuat sebagai modul lewat /vmpre.
 *
 * Format metadata: LpMetadata v10.x (Android 10–12), little-endian.
 */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/dm-ioctl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <sys/types.h>
#include <unistd.h>

#define LP_GEOMETRY_MAGIC 0x616c4467u
#define LP_HEADER_MAGIC 0x414c5030u
#define LP_RESERVED 4096u
#define LP_GEOMETRY_SIZE 4096u
#define LP_TARGET_LINEAR 0u
#define LP_TARGET_ZERO 1u

static uint32_t rd32(const unsigned char *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint64_t rd64(const unsigned char *p) {
    return (uint64_t)rd32(p) | ((uint64_t)rd32(p + 4) << 32);
}

struct extent {
    uint64_t num_sectors;
    uint32_t target_type;
    uint64_t target_data;
    uint32_t target_source;
};

static int ensure_node(const char *path, mode_t mode, dev_t dev) {
    struct stat st;
    if (stat(path, &st) == 0)
        return 0;
    if (mknod(path, mode, dev) == 0)
        return 0;
    return errno == EEXIST ? 0 : -1;
}

static void mkdirs(const char *a, const char *b) {
    mkdir(a, 0755);
    if (b) {
        char p[256];
        snprintf(p, sizeof(p), "%s/%s", a, b);
        mkdir(p, 0755);
    }
}

/*
 * Baca metadata dari offset tertentu dan ambil extent partisi `want`.
 * Mengembalikan 0 dan mengisi out/n_out kalau partisi ditemukan.
 */
static int read_metadata_at(int fd, off_t meta_off, uint32_t meta_max,
                            const char *want, struct extent **out,
                            uint32_t *n_out) {
    unsigned char hdr[512];
    memset(hdr, 0, sizeof(hdr));
    if (pread(fd, hdr, 256, meta_off) != 256)
        return -1;
    if (rd32(hdr) != LP_HEADER_MAGIC)
        return -1;
    if (((unsigned)hdr[4] | ((unsigned)hdr[5] << 8)) != 10u)
        return -1;
    unsigned minor = (unsigned)hdr[6] | ((unsigned)hdr[7] << 8);
    if (minor > 2)
        return -1;
    uint32_t header_size = rd32(hdr + 8);
    if (header_size < 92 || header_size > meta_max || header_size > sizeof(hdr))
        return -1;
    uint32_t tables_size = rd32(hdr + 44);
    if (tables_size == 0 || tables_size > meta_max - header_size)
        return -1;

    unsigned char *tbl = malloc(tables_size);
    if (!tbl)
        return -1;
    if (pread(fd, tbl, tables_size, meta_off + header_size) !=
        (ssize_t)tables_size) {
        free(tbl);
        return -1;
    }

    /* descriptor tabel: partitions@80, extents@92 (masing-masing offset,
       num_entries, entry_size; relatif terhadap akhir header) */
    uint32_t p_off = rd32(hdr + 80), p_num = rd32(hdr + 84), p_esz = rd32(hdr + 88);
    uint32_t e_off = rd32(hdr + 92), e_num = rd32(hdr + 96), e_esz = rd32(hdr + 100);
    if (p_esz < 52 || e_esz < 24)
        goto fail;
    if ((uint64_t)p_off + (uint64_t)p_num * p_esz > tables_size ||
        (uint64_t)e_off + (uint64_t)e_num * e_esz > tables_size)
        goto fail;

    int found = 0;
    uint32_t first = 0, count = 0;
    for (uint32_t i = 0; i < p_num; i++) {
        unsigned char *e = tbl + p_off + (uint64_t)i * p_esz;
        char name[37];
        memcpy(name, e, 36);
        name[36] = 0;
        if (strcmp(name, want) != 0)
            continue;
        first = rd32(e + 40);
        count = rd32(e + 44);
        found = 1;
        break;
    }
    if (!found || count == 0 || (uint64_t)first + count > e_num)
        goto fail;

    struct extent *ex = calloc(count, sizeof(*ex));
    if (!ex)
        goto fail;
    for (uint32_t i = 0; i < count; i++) {
        unsigned char *e = tbl + e_off + (uint64_t)(first + i) * e_esz;
        ex[i].num_sectors = rd64(e);
        ex[i].target_type = rd32(e + 8);
        ex[i].target_data = rd64(e + 12);
        ex[i].target_source = rd32(e + 20);
        if (ex[i].num_sectors == 0 ||
            (ex[i].target_type != LP_TARGET_LINEAR &&
             ex[i].target_type != LP_TARGET_ZERO)) {
            free(ex);
            goto fail;
        }
    }
    free(tbl);
    *out = ex;
    *n_out = count;
    return 0;

fail:
    free(tbl);
    return -1;
}

static int dm_ioctl_simple(int ctl, unsigned long cmd, const char *name,
                           uint32_t flags) {
    struct dm_ioctl io;
    memset(&io, 0, sizeof(io));
    io.version[0] = 4; /* major; minor 0 cukup untuk semua perintah di sini */
    io.version[1] = 0;
    io.version[2] = 0;
    io.data_size = sizeof(io);
    io.data_start = sizeof(io);
    io.flags = flags;
    snprintf(io.name, sizeof(io.name), "%s", name);
    return ioctl(ctl, cmd, &io);
}

static int dm_table_load(int ctl, const char *name, struct extent *ex,
                         uint32_t n, unsigned super_maj, unsigned super_min) {
    size_t hdr = sizeof(struct dm_ioctl);
    size_t cap = hdr + (size_t)n * (sizeof(struct dm_target_spec) + 80);
    unsigned char *buf = calloc(1, cap);
    if (!buf)
        return -1;
    struct dm_ioctl *io = (struct dm_ioctl *)buf;
    io->version[0] = 4;
    io->version[1] = 0;
    io->version[2] = 0;
    io->data_start = hdr;
    io->target_count = n;
    snprintf(io->name, sizeof(io->name), "%s", name);

    size_t off = hdr;
    uint64_t sector = 0;
    for (uint32_t i = 0; i < n; i++) {
        if (off + sizeof(struct dm_target_spec) + 64 > cap) {
            free(buf);
            return -1;
        }
        struct dm_target_spec *sp = (struct dm_target_spec *)(buf + off);
        sp->sector_start = sector;
        sp->length = ex[i].num_sectors;
        sp->status = 0;
        char *params = (char *)(sp + 1);
        if (ex[i].target_type == LP_TARGET_LINEAR) {
            if (ex[i].target_source != 0) {
                free(buf);
                return -1;
            }
            snprintf(sp->target_type, sizeof(sp->target_type), "linear");
            snprintf(params, 64, "%u:%u %llu", super_maj, super_min,
                     (unsigned long long)ex[i].target_data);
        } else {
            snprintf(sp->target_type, sizeof(sp->target_type), "zero");
            params[0] = 0;
        }
        size_t raw = sizeof(struct dm_target_spec) + strlen(params) + 1;
        size_t next = (raw + 7u) & ~7u;
        sp->next = (i + 1 < n) ? (uint32_t)next : 0;
        off += next;
        sector += ex[i].num_sectors;
    }
    io->data_size = (uint32_t)off;
    int rc = ioctl(ctl, DM_TABLE_LOAD, io);
    free(buf);
    return rc;
}

/* Cari /sys/class/block/dm-N dengan dm/name == name; buat node-nya. */
static int find_and_node(const char *name, char *out_dev, size_t out_sz) {
    DIR *d = opendir("/sys/class/block");
    if (!d)
        return -1;
    struct dirent *de;
    int ok = -1;
    while ((de = readdir(d)) != NULL) {
        if (strncmp(de->d_name, "dm-", 3) != 0)
            continue;
        char path[256], val[128];
        snprintf(path, sizeof(path), "/sys/class/block/%s/dm/name", de->d_name);
        int f = open(path, O_RDONLY);
        if (f < 0)
            continue;
        ssize_t r = read(f, val, sizeof(val) - 1);
        close(f);
        if (r <= 0)
            continue;
        val[r] = 0;
        while (r > 0 && (val[r - 1] == '\n' || val[r - 1] == '\r'))
            val[--r] = 0;
        if (strcmp(val, name) != 0)
            continue;
        snprintf(path, sizeof(path), "/sys/class/block/%s/dev", de->d_name);
        f = open(path, O_RDONLY);
        if (f < 0)
            continue;
        r = read(f, val, sizeof(val) - 1);
        close(f);
        if (r <= 0)
            continue;
        val[r] = 0;
        unsigned maj, min;
        if (sscanf(val, "%u:%u", &maj, &min) != 2)
            continue;
        mkdirs("/dev/block", "mapper");
        mkdirs("/dev", "mapper");
        char node[128];
        snprintf(node, sizeof(node), "/dev/block/%s", de->d_name);
        if (ensure_node(node, S_IFBLK | 0600, makedev(maj, min)) < 0)
            continue;
        snprintf(node, sizeof(node), "/dev/block/mapper/%s", name);
        unlink(node);
        if (ensure_node(node, S_IFBLK | 0600, makedev(maj, min)) < 0)
            continue;
        if (out_dev)
            snprintf(out_dev, out_sz, "/dev/block/mapper/%s", name);
        ok = 0;
        break;
    }
    closedir(d);
    return ok;
}

int main(int argc, char **argv) {
    if (argc != 3) {
        fprintf(stderr, "pakai: %s DEV_SUPER NAMA_PARTISI\n", argv[0]);
        return 2;
    }
    const char *super_path = argv[1];
    const char *want = argv[2];

    int fd = open(super_path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
        fprintf(stderr, "lpmap: tidak bisa buka %s: %s\n", super_path,
                strerror(errno));
        return 1;
    }
    struct stat st;
    if (fstat(fd, &st) < 0 || !S_ISBLK(st.st_mode)) {
        fprintf(stderr, "lpmap: %s bukan block device\n", super_path);
        close(fd);
        return 1;
    }
    unsigned super_maj = major(st.st_rdev);
    unsigned super_min = minor(st.st_rdev);

    unsigned char geo[52];
    if (pread(fd, geo, sizeof(geo), LP_RESERVED) != (ssize_t)sizeof(geo) ||
        rd32(geo) != LP_GEOMETRY_MAGIC || rd32(geo + 4) < 52) {
        fprintf(stderr, "lpmap: geometry super tidak valid\n");
        close(fd);
        return 1;
    }
    uint32_t meta_max = rd32(geo + 40);
    uint32_t slots = rd32(geo + 44);
    if (meta_max < 1024 || meta_max % 512 != 0 || slots == 0 || slots > 8) {
        fprintf(stderr, "lpmap: geometry aneh (max=%u slot=%u)\n", meta_max, slots);
        close(fd);
        return 1;
    }

    struct extent *ex = NULL;
    uint32_t n = 0;
    /* coba semua slot primary lalu semua backup */
    for (int pass = 0; pass < 2 && !ex; pass++) {
        for (uint32_t s = 0; s < slots && !ex; s++) {
            off_t off = LP_RESERVED + LP_GEOMETRY_SIZE * 2;
            if (pass == 0)
                off += (off_t)meta_max * s;
            else
                off += (off_t)meta_max * slots + (off_t)meta_max * s;
            if (read_metadata_at(fd, off, meta_max, want, &ex, &n) == 0)
                break;
        }
    }
    close(fd);
    if (!ex) {
        fprintf(stderr, "lpmap: partisi logical '%s' tidak ditemukan di metadata\n", want);
        return 1;
    }

    mkdirs("/dev", "mapper");
    /* device-mapper control: misc minor 236 */
    if (ensure_node("/dev/mapper/control", S_IFCHR | 0600, makedev(10, 236)) < 0) {
        fprintf(stderr, "lpmap: gagal membuat /dev/mapper/control: %s\n",
                strerror(errno));
        free(ex);
        return 1;
    }
    int ctl = open("/dev/mapper/control", O_RDWR | O_CLOEXEC);
    if (ctl < 0) {
        fprintf(stderr, "lpmap: buka /dev/mapper/control gagal: %s\n", strerror(errno));
        free(ex);
        return 1;
    }
    if (dm_ioctl_simple(ctl, DM_DEV_CREATE, want, 0) < 0) {
        fprintf(stderr, "lpmap: DM_DEV_CREATE '%s' gagal: %s\n", want,
                strerror(errno));
        close(ctl);
        free(ex);
        return 1;
    }
    if (dm_table_load(ctl, want, ex, n, super_maj, super_min) < 0) {
        fprintf(stderr, "lpmap: DM_TABLE_LOAD '%s' gagal: %s\n", want,
                strerror(errno));
        dm_ioctl_simple(ctl, DM_DEV_REMOVE, want, 0);
        close(ctl);
        free(ex);
        return 1;
    }
    if (dm_ioctl_simple(ctl, DM_DEV_SUSPEND, want, 0) < 0) {
        fprintf(stderr, "lpmap: resume '%s' gagal: %s\n", want, strerror(errno));
        dm_ioctl_simple(ctl, DM_DEV_REMOVE, want, 0);
        close(ctl);
        free(ex);
        return 1;
    }
    close(ctl);

    char node[128];
    if (find_and_node(want, node, sizeof(node)) < 0) {
        fprintf(stderr, "lpmap: device dm '%s' tidak muncul di sysfs\n", want);
        free(ex);
        return 1;
    }
    printf("mapped %s -> %s (%u extent, underlying %u:%u)\n",
           want, node, n, super_maj, super_min);
    free(ex);
    return 0;
}
