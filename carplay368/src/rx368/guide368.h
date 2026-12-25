/* SPDX-License-Identifier: AGPL-3.0-or-later */
/* What the rider is to do next, in words on the dash's Connection page until CarPlay is there.
 *
 * The words are pictures the app drew in the rider's language, all in one file: a line
 * "G368 x y w h n", with their place on the screen and how many they are, then n pictures of w * h
 * bytes each, 0 for black to 255 for white. The same again may follow for a smaller screen: the first
 * that has its place inside CarPlay's area is taken. Without such a file nothing is ever shown, and a
 * file of an older app, with fewer pictures, only lacks the last ones.
 *
 * They take the place CarPlay's own picture has later, and are noted in the same file
 * (LAYER_FILE), so at most one of the two may be on. */
#ifndef GUIDE368_H
#define GUIDE368_H
#include "disp368.h"

enum guide_message {
    GUIDE_NONE,
    GUIDE_SETTINGS,             /* open the iPhone's Bluetooth settings */
    GUIDE_CALLING,              /* calling the iPhone */
    GUIDE_PAIR,                 /* press Pair */
    GUIDE_ALLOW,                /* press Use CarPlay */
    GUIDE_APP,                  /* the app knows what is wrong */
    GUIDE_OPENING,              /* the iPhone is there, its picture comes next */
    GUIDE_RESTART,              /* it connects but sends no picture: restart it */
    GUIDE_MESSAGES = GUIDE_RESTART,
    GUIDE_FEWEST = GUIDE_APP
};

struct guide {
    int disp;
    int page;                   /* the Launcher's own picture, /dev/fb0, and its memory */
    const volatile uint8_t *page_pixels;
    size_t page_size, page_stride;
    uint8_t *words;             /* the pictures; NULL: none */
    int count;
    struct disp_rect window;
    struct disp_memory memory[2];   /* the one on the screen, and the one to draw in */
    unsigned next;
    struct disp_layer layer;
    enum guide_message shown;
    const char *told;           /* what the log says of them */
};

/* False: no words, or not for this area. */
bool guide_open(struct guide *, const char *path, const struct disp_rect *area);
/* Also asked again while nothing changes: a phone that the dash mirrors goes first. */
void guide_show(struct guide *, enum guide_message);
void guide_close(struct guide *);

#endif
