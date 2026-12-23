/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_GT_LIFECYCLE_H
#define C703_GT_LIFECYCLE_H

#include <stdbool.h>
#include <stdint.h>

enum c703_gt_page { C703_GT_OTHER, C703_GT_PROJECTION, C703_GT_SETTINGS };
enum c703_gt_transition {
    C703_GT_KEEP, C703_GT_SUSPEND, C703_GT_RESUME_VIDEO,
    C703_GT_RESUME_INPUT, C703_GT_CLOSE
};

/* UI-thread policy shared by both native paint entry points. A page snapshot,
 * not the order of painter calls, determines session ownership. Only a
 * presented session survives settings; a real exit still closes it.
 * Input intent includes pending recapture after a prior settings return. */
struct c703_gt_lifecycle {
    bool suspended, resume_input;
};

enum c703_gt_page c703_gt_page_classify(unsigned page, unsigned projection_state,
    bool update, bool system_work, uint32_t mcu_mode);
enum c703_gt_transition c703_gt_lifecycle_update(struct c703_gt_lifecycle *,
    enum c703_gt_page, bool connected, bool presented, bool input_requested);

#endif
