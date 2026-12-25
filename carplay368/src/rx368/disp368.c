/* SPDX-License-Identifier: AGPL-3.0-or-later */
#include "disp368.h"
#include "link368.h"
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/file.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

/* ---- one at a time ---- */

/* The dash's kernel copies what a program says of a layer into one place of its own, for all
 * programs, and takes no lock before it reads it there (disp_ioctl). Two programs at once spoil
 * each other's requests: the camera box (tools/zt_cam) and this one switched each other's layers
 * off, and with a wrong answer even the dashboard's. So both hold this lock around theirs. It is
 * gone with the program that has it; if one hangs with it, go on without, as before. */
#define LOCK_FILE "/tmp/zt_disp.lock"
enum { LOCK_TRIES = 500, LOCK_PAUSE_US = 200 };

static int hold(void) {
    const int fd = open(LOCK_FILE, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0600);
    for (int i = 0; fd >= 0 && flock(fd, LOCK_EX | LOCK_NB); ++i) {
        if ((errno != EWOULDBLOCK && errno != EINTR) || i == LOCK_TRIES) break;
        usleep(LOCK_PAUSE_US);
    }
    return fd;
}

static void let_go(int lock) {
    if (lock >= 0) close(lock);
}

/* ---- layers ---- */

/* In "zorder", which has no such value: the kernel leaves the struct as it was for a layer it has not, and
 * writes every field for one it has. Not in "enable", as until build 7: when this question is carried out
 * in place of what another program sets (see above), it must not switch an empty layer on. For the same
 * reason the dashboard's layer is never asked about in this way. */
enum { ABSENT = 0xaa };

static int one(int fd, int request, struct disp_layer *l) {
    unsigned long arg[4] = {0, (unsigned long)l, 1, 0};
    return ioctl(fd, request, arg) < 0 ? -1 : 0;
}

static int get(int fd, unsigned channel, unsigned layer, struct disp_layer *l) {
    memset(l, 0, sizeof(*l));
    l->channel = channel;
    l->layer = layer;
    l->zorder = ABSENT;
    if (one(fd, DISP_GET_CONFIG2, l)) return -1;
    l->channel = channel;
    l->layer = layer;
    return l->zorder != ABSENT;
}

int disp_get(int fd, unsigned channel, unsigned layer, struct disp_layer *l) {
    const int lock = hold(), there = get(fd, channel, layer, l);
    let_go(lock);
    return there;
}

bool disp_same(const struct disp_layer *a, const struct disp_layer *b) {
    return a->enable && b->enable && a->channel == b->channel && a->layer == b->layer && a->format == b->format &&
           !memcmp(a->win, b->win, sizeof(a->win)) && !memcmp(a->size[0], b->size[0], sizeof(a->size[0]));
}

bool disp_put(int fd, struct disp_layer *l) {
    struct disp_layer now;
    const int lock = hold();
    const bool on = !one(fd, DISP_SET_CONFIG2, l) && get(fd, l->channel, l->layer, &now) == 1 && disp_same(&now, l);
    let_go(lock);
    return on;
}

bool disp_next(int fd, struct disp_layer *l) {
    const int lock = hold();
    const bool done = !one(fd, DISP_SET_CONFIG2, l);
    let_go(lock);
    return done;
}

void disp_off(int fd, const struct disp_layer *l) {
    struct disp_layer now, off = {.metadata_fd = -1, .channel = l->channel, .layer = l->layer};
    const int lock = hold();
    if (get(fd, l->channel, l->layer, &now) == 1 && disp_same(&now, l)) (void)one(fd, DISP_SET_CONFIG2, &off);
    let_go(lock);
    (void)unlink(LAYER_FILE);
}

bool disp_note(const struct disp_layer *l) {
    FILE *f = fopen(LAYER_FILE ".new", "we");
    if (!f) return false;
    const bool written = fprintf(f, "%u %u %d %d %d %d %u %u\n", l->channel, l->layer, l->win[0], l->win[1],
                                 l->win[2], l->win[3], l->size[0][0], l->size[0][1]) > 0;
    return !fclose(f) && written && !rename(LAYER_FILE ".new", LAYER_FILE);
}

void disp_off_noted(void) {
    struct disp_layer l = {.enable = 1, .format = DISP_ARGB8888};
    FILE *f = fopen(LAYER_FILE, "re");
    if (!f) return;
    const bool read = fscanf(f, "%u %u %d %d %d %d %u %u", &l.channel, &l.layer, &l.win[0], &l.win[1], &l.win[2],
                             &l.win[3], &l.size[0][0], &l.size[0][1]) == 8;
    fclose(f);
    const int fd = open("/dev/disp", O_RDWR | O_CLOEXEC);
    if (fd < 0) return;
    if (read) disp_off(fd, &l);
    close(fd);
}

/* ---- the list ---- */

#define LIST_FILE "/sys/class/disp/disp/attr/sys"

static bool numbers(const char *line, const char *name, int *to, int count) {
    const char *at = strstr(line, name);
    if (!at) return false;
    at += strlen(name);
    for (int i = 0; i < count; ++i) {
        char *end;
        to[i] = (int)strtol(at, &end, 10);
        if (end == at || (*end != ',' && *end != ';' && *end != ']')) return false;
        at = end + 1;
    }
    return true;
}

int disp_list(struct disp_layer *l, int most) {
    char line[512];
    FILE *f = fopen(LIST_FILE, "re");
    if (!f) return -1;
    int found = 0;
    bool first = fgets(line, sizeof(line), f) && !strncmp(line, "screen 0:", 9);
    if (!first) found = -1;
    while (first && fgets(line, sizeof(line), f) && strncmp(line, "screen 1:", 9)) {
        int c, n, z, format, size[2], win[4];
        if (!strstr(line, " enable ch[")) continue;
        if (!numbers(line, " ch[", &c, 1) || !numbers(line, " lyr[", &n, 1) || !numbers(line, " z[", &z, 1) ||
            !numbers(line, " fmt[", &format, 1) || !numbers(line, " fb[", size, 2) || !numbers(line, " frame[", win, 4) ||
            c < 0 || c >= DISP_CHANNELS || n < 0 || n >= DISP_LAYERS) {
            found = -1;                /* another kernel's words: ask instead */
            break;
        }
        if (win[2] <= 0 || win[3] <= 0 || found == most) continue;
        const char *alpha = strstr(line, " a[");
        l[found] = (struct disp_layer){.zorder = (uint8_t)z, .win = {win[0], win[1], win[2], win[3]},
                                       .size = {{(uint32_t)size[0], (uint32_t)size[1]}}, .format = (uint32_t)format,
                                       .enable = 1, .channel = (uint32_t)c, .layer = (uint32_t)n};
        if (alpha) {
            const char *value = strpbrk(alpha + 3, "0123456789");
            l[found].alpha_mode = !strncmp(alpha + 3, "globl", 5);
            l[found].alpha_value = value ? (uint8_t)atoi(value) : 0;
        }
        ++found;
    }
    fclose(f);
    return found;
}

/* ---- the place ---- */

const char *disp_answer_name(enum disp_answer answer) {
    static const char *const names[] = {"ok", "silent", "no-dashboard", "none-free"};
    return names[answer];
}

static bool is_dashboard(const struct disp_layer *l, const struct disp_rect *area) {
    return l->channel >= DISP_FIRST_UI && l->format <= DISP_LAST_RGB && l->win[0] <= 0 && l->win[1] <= 0 &&
           l->win[0] + l->win[2] >= area->x + area->w && l->win[1] + l->win[3] >= area->y + area->h;
}

/* The colour space of the dashboard. By the older request: the kernel keeps what it says of a layer in
 * another place than that of CONFIG2, and only the camera program uses it, with the lock. */
static bool space_of(int fd, struct disp_layer *l) {
    union { uint8_t b[0xb8]; uint32_t w[0x2e]; uint64_t align; } old = {{0}};
    unsigned long arg[4] = {0, (unsigned long)&old, 1, 0};
    old.w[0xac / 4] = l->channel;
    old.w[0xb0 / 4] = l->layer;
    if (ioctl(fd, DISP_GET_CONFIG, arg) < 0 || !old.b[0xa8] || (int)old.w[0x10 / 4] != l->win[2]) return false;
    l->color_space = old.w[0x60 / 4];
    return true;
}

/* All layers that are on. By the kernel's list if it has one; then no layer of another program is asked about. */
static int all_on(int fd, struct disp_layer *l, bool *listed) {
    int found = disp_list(l, DISP_CHANNELS * DISP_LAYERS);
    *listed = found >= 0;
    if (*listed) return found;
    found = 0;
    for (unsigned c = 0; c < DISP_CHANNELS; ++c)
        for (unsigned n = 0; n < DISP_LAYERS; ++n) {
            const int there = get(fd, c, n, &l[found]);
            if (there < 0) return -1;
            if (there && l[found].enable && l[found].win[2] > 0 && l[found].win[3] > 0) ++found;
        }
    return found;
}

int disp_all(int fd, struct disp_layer *l) {
    bool listed;
    const int lock = hold(), found = all_on(fd, l, &listed);
    let_go(lock);
    return found;
}

static enum disp_answer find_place(int fd, const struct disp_rect *area, const struct disp_layer *mine,
                                   struct disp_place *place) {
    static int exists[DISP_CHANNELS];  /* 1 the display has it, -1 it has not; asked once */
    static bool known;                 /* the dashboard's colour space, asked when CarPlay's layer comes */
    static uint32_t color_space;
    struct disp_layer on[DISP_CHANNELS * DISP_LAYERS], dashboard = {0};
    bool free_channel[DISP_CHANNELS] = {false}, listed, mine_on = false;
    uint64_t taken = 0;                /* the zorders of the other layers */
    const int count = all_on(fd, on, &listed);
    if (count < 0) return DISP_SILENT;
    for (unsigned c = DISP_FIRST_UI + 1; c < DISP_CHANNELS; ++c) free_channel[c] = true;   /* the first is the Launcher's, also when it is off */
    for (int i = 0; i < count; ++i) {
        const struct disp_layer *l = &on[i];
        if (mine && disp_same(l, mine)) {
            mine_on = true;
            continue;
        }
        free_channel[l->channel] = false;
        taken |= UINT64_C(1) << (l->zorder & 63);
        if (is_dashboard(l, area) && (!dashboard.enable || l->zorder < dashboard.zorder)) dashboard = *l;
    }
    if (!dashboard.enable) return DISP_NO_DASHBOARD;
    for (unsigned c = DISP_FIRST_UI + 1; c < DISP_CHANNELS; ++c) {
        struct disp_layer l;
        if (!free_channel[c]) continue;
        if (!exists[c]) {
            const int there = get(fd, c, 0, &l);
            if (there < 0) return DISP_SILENT;
            exists[c] = there ? 1 : -1;
        }
        free_channel[c] = exists[c] > 0;
    }
    if (listed) {
        if ((!mine || !known) && space_of(fd, &dashboard)) color_space = dashboard.color_space, known = true;
        dashboard.color_space = color_space;
    }
    unsigned channel = mine ? mine->channel : 0;
    if (!free_channel[channel])
        for (channel = DISP_FIRST_UI; channel < DISP_CHANNELS && !free_channel[channel]; ++channel) {}
    if (channel == DISP_CHANNELS) return DISP_NONE_FREE;
    unsigned zorder = dashboard.zorder + 1u;
    /* Something is right over the dashboard already, such as the camera box: stay under it.
     * Of two channels with the same zorder the kernel puts the higher one on top. */
    if (taken >> (zorder & 63) & 1 && channel > dashboard.channel) zorder = dashboard.zorder;
    *place = (struct disp_place){channel, 0, zorder, dashboard.color_space, mine_on};
    return DISP_OK;
}

enum disp_answer disp_find_place(int fd, const struct disp_rect *area, const struct disp_layer *mine,
                                 struct disp_place *place) {
    const int lock = hold();
    const enum disp_answer answer = find_place(fd, area, mine, place);
    let_go(lock);
    return answer;
}

/* ---- memory ---- */

/* The calls and the heaps are those of the dash's own libMemAdapter.so. Without the "cached"
 * flag the kernel maps it write-combined, so what is written does not stay in a cache. */
struct ion_new { uint64_t size, align; uint32_t heaps, flags; int32_t handle; uint32_t pad; };
struct ion_file { int32_t handle, fd; };
_Static_assert(sizeof(struct ion_new) == 0x20, "ion_new");
#define ION_NEW ((int)0xc0204900u)
#define ION_FREE ((int)0xc0044901u)
#define ION_FILE ((int)0xc0084902u)

static size_t memory_size(const struct disp_memory *m) { return (size_t)m->stride * (size_t)m->height; }

bool disp_memory_new(struct disp_memory *m, int width, int height) {
    static const uint32_t heaps[] = {0x05, 0x14};
    *m = (struct disp_memory){.fd = -1, .width = width, .height = height, .stride = ((width + 15) & ~15) * 4};
    const int ion = open("/dev/ion", O_RDWR | O_CLOEXEC);
    for (unsigned i = 0; ion >= 0 && m->fd < 0 && i < sizeof(heaps) / sizeof(*heaps); ++i) {
        struct ion_new new = {.size = memory_size(m), .align = 0x1000, .heaps = heaps[i]};
        if (ioctl(ion, ION_NEW, &new) < 0) continue;
        struct ion_file file = {.handle = new.handle, .fd = -1};
        if (ioctl(ion, ION_FILE, &file) >= 0) m->fd = file.fd; /* keeps the memory by itself */
        (void)ioctl(ion, ION_FREE, &new.handle);
    }
    if (ion >= 0) close(ion);
    void *p = m->fd < 0 ? MAP_FAILED : mmap(NULL, memory_size(m), PROT_READ | PROT_WRITE, MAP_SHARED, m->fd, 0);
    if (p == MAP_FAILED) {
        if (m->fd >= 0) close(m->fd);
        *m = (struct disp_memory){.fd = -1};
        return false;
    }
    (void)fcntl(m->fd, F_SETFD, FD_CLOEXEC);
    m->pixels = p;
    return true;
}

void disp_memory_free(struct disp_memory *m) {
    if (!m->pixels) return;
    (void)munmap(m->pixels, memory_size(m));
    close(m->fd);
    *m = (struct disp_memory){.fd = -1};
}

struct disp_layer disp_picture(const struct disp_memory *m, const struct disp_place *place,
                               const struct disp_rect *window) {
    return (struct disp_layer){
        .zorder = (uint8_t)place->zorder, .alpha_mode = 1, .alpha_value = 0xff,
        .win = {window->x, window->y, window->w, window->h},
        .fd = m->fd, .size = {{(uint32_t)m->stride / 4u, (uint32_t)m->height}}, .align = {4, 4, 4},
        .format = DISP_ARGB8888, .color_space = place->color_space,
        .crop = {0, 0, (int64_t)m->width << 32, (int64_t)m->height << 32},
        .metadata_fd = -1, .enable = 1, .channel = place->channel, .layer = place->layer,
    };
}
