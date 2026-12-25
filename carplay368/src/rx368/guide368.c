/* SPDX-License-Identifier: AGPL-3.0-or-later */
#include "guide368.h"
#include "c703_trace.h"
#include "link368.h"
#include <fcntl.h>
#include <linux/fb.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

enum { REFRESH_MS = 20 };

static size_t picture_size(const struct guide *g) { return (size_t)g->window.w * (size_t)g->window.h; }

/* The words for one screen are next in f: where they go and how many there are. */
static bool read_place(struct guide *g, FILE *f) {
    enum { LARGEST = 4096 };
    struct disp_rect *w = &g->window;
    char line[64];
    return fgets(line, sizeof(line), f) && sscanf(line, "G368 %d %d %d %d %d", &w->x, &w->y, &w->w, &w->h, &g->count) == 5 &&
           g->count >= GUIDE_FEWEST && g->count <= GUIDE_MESSAGES && w->w >= 64 && w->w <= LARGEST && w->h >= 16 && w->h <= LARGEST;
}

static bool inside(const struct disp_rect *w, const struct disp_rect *area) {
    return w->w <= area->w && w->h <= area->h && w->x >= area->x && w->y >= area->y && w->x <= area->x + area->w - w->w &&
           w->y <= area->y + area->h - w->h;
}

static bool read_words(struct guide *g, FILE *f, const struct disp_rect *area) {
    while (read_place(g, f)) {
        const size_t size = picture_size(g) * (size_t)g->count;
        if (!inside(&g->window, area)) {
            if (fseek(f, (long)size, SEEK_CUR)) return false;
            continue;
        }
        g->words = malloc(size);
        return g->words && fread(g->words, 1, size, f) == size;
    }
    return false;
}

static bool open_page(struct guide *g) {
    struct fb_fix_screeninfo fix;
    g->page = open("/dev/fb0", O_RDONLY | O_CLOEXEC);
    if (g->page < 0 || ioctl(g->page, FBIOGET_FSCREENINFO, &fix)) return false;
    void *at = mmap(NULL, fix.smem_len, PROT_READ, MAP_SHARED, g->page, 0);
    if (at == MAP_FAILED) return false;
    g->page_pixels = at;
    g->page_size = fix.smem_len;
    g->page_stride = fix.line_length;
    return true;
}

static const struct guide closed = {.disp = -1, .page = -1, .memory = {{.fd = -1}, {.fd = -1}}};

bool guide_open(struct guide *g, const char *path, const struct disp_rect *area) {
    *g = closed;
    FILE *f = fopen(path, "re");
    if (!f) return false;
    const bool read = read_words(g, f, area);
    (void)fclose(f);
    if (read && (g->disp = open("/dev/disp", O_RDWR | O_CLOEXEC)) >= 0 && open_page(g) &&
        disp_memory_new(&g->memory[0], g->window.w, g->window.h) &&
        disp_memory_new(&g->memory[1], g->window.w, g->window.h)) return true;
    guide_close(g);
    return false;
}

/* A phone that is mirrored is on the video channel, under the page, and the Launcher leaves the
 * middle of the page transparent for it. Without one it paints the page; what was mirrored last may
 * still be on below. So the page tells, and that layer does not.
 *
 * The page is drawn in one half of its memory while the other is shown: if they change places
 * meanwhile, this looks again. */
static bool phone_mirrored(const struct guide *g) {
    enum { ACROSS = 8, DOWN = 4, HALF_SEEN = 128, TRIES = 3 };
    struct fb_var_screeninfo before, after;
    int clear = 0;
    for (int i = 0; i < TRIES; ++i) {
        if (ioctl(g->page, FBIOGET_VSCREENINFO, &before)) return true;
        clear = 0;
        for (int spot = 0; spot < ACROSS * DOWN; ++spot) {
            const int x = g->window.x + g->window.w * (2 * (spot % ACROSS) + 1) / (2 * ACROSS);
            const int y = g->window.y + g->window.h * (2 * (spot / ACROSS) + 1) / (2 * DOWN);
            const size_t alpha = (before.yoffset + (size_t)y) * g->page_stride + (size_t)x * 4 + 3;
            clear += alpha < g->page_size && g->page_pixels[alpha] < HALF_SEEN;
        }
        if (!ioctl(g->page, FBIOGET_VSCREENINFO, &after) && after.yoffset == before.yoffset) break;
    }
    return clear > ACROSS * DOWN / 2;
}

static void draw(const struct guide *g, const struct disp_memory *m, enum guide_message message) {
    const uint8_t *from = g->words + (size_t)(message - 1) * picture_size(g);
    for (int y = 0; y < g->window.h; ++y) {
        uint32_t *to = (uint32_t *)(void *)(m->pixels + (size_t)y * (size_t)m->stride);
        for (int x = 0; x < g->window.w; ++x) *to++ = 0xff000000u | *from++ * 0x010101u;
    }
    __asm__ volatile("dsb st" ::: "memory");   /* in memory before the display is told */
}

static bool still_on(const struct guide *g) {
    struct disp_layer now;
    return disp_get(g->disp, g->layer.channel, g->layer.layer, &now) == 1 && disp_same(&now, &g->layer);
}

/* On a bike nobody can look into, the log has to say why there are no words. */
static void tell(struct guide *g, const char *what) {
    if (what && (!g->told || strcmp(what, g->told))) trace("WORDS %s", what);
    g->told = what;
}

void guide_show(struct guide *g, enum guide_message message) {
    if (!g->words) return;
    if ((int)message > g->count) message = GUIDE_NONE;
    if (g->shown && !still_on(g)) g->shown = GUIDE_NONE;
    const bool mirrored = message && phone_mirrored(g);
    if (mirrored || !message) tell(g, mirrored ? "phone mirrored" : NULL);
    if (mirrored || (!g->shown && !access(LAYER_FILE, F_OK))) message = GUIDE_NONE;
    if (message == g->shown) return;
    if (!message) {
        disp_off(g->disp, &g->layer);
        g->shown = GUIDE_NONE;
        return;
    }
    struct disp_place place;
    const enum disp_answer answer = disp_find_place(g->disp, &g->window, g->shown ? &g->layer : NULL, &place);
    if (answer != DISP_OK) {
        tell(g, disp_answer_name(answer));
        return;
    }
    draw(g, &g->memory[g->next], message);
    g->layer = disp_picture(&g->memory[g->next], &place, &g->window);
    if (!g->shown && !disp_note(&g->layer)) return;
    if (!disp_put(g->disp, &g->layer)) {
        disp_off(g->disp, &g->layer);
        g->shown = GUIDE_NONE;
        tell(g, "refused");
        return;
    }
    tell(g, "on");
    g->shown = message;
    g->next ^= 1;
    (void)poll(NULL, 0, REFRESH_MS);    /* the display reads the other one until its next refresh */
}

void guide_close(struct guide *g) {
    guide_show(g, GUIDE_NONE);
    for (unsigned i = 0; i < 2; ++i) disp_memory_free(&g->memory[i]);
    if (g->page_pixels) (void)munmap((void *)(uintptr_t)g->page_pixels, g->page_size);
    if (g->page >= 0) close(g->page);
    if (g->disp >= 0) close(g->disp);
    free(g->words);
    *g = closed;
}
