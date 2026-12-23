/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_GT_ACTIVATION_H
#define C703_GT_ACTIVATION_H

#include <stdbool.h>
#include <stdint.h>

struct c703_gt_activation {
    bool manual, requested;
    uint32_t last_legacy;
};

void c703_gt_activation_init(struct c703_gt_activation *, bool manual);
/* Observe the decoded legacy event word, not a physical held-key state.
 * Manual mode starts only on a fresh right-long event (legacy 0x02) while
 * this page is active and the original menu is closed. Zero clears the
 * decoded event; it does not establish a physical UP edge. Input ownership
 * changes never cancel the video session here. In manual mode a fresh LEFT
 * LONG (legacy 0x20) cancels the request, including a pending connection. */
bool c703_gt_activation_update(struct c703_gt_activation *, bool page_active,
                                bool menu_open, uint32_t legacy);
/* A disconnected manual session needs a new right-long event. Keep the last
 * observed word so a still-cached 0x02 cannot immediately restart it.
 * Automatic mode retains its existing page-based connection behavior. */
void c703_gt_activation_reset(struct c703_gt_activation *);

#endif
