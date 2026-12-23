/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_GT_FIELDS_H
#define C703_GT_FIELDS_H

#include "c703_dashboard.h"

/* Both inputs must originate from the pinned GT Launcher. UINT32_MAX
 * indicates an unavailable U8 field. These functions do not write OEM state. */
uint32_t c703_gt_u8(void *realtime, int field);
/* MPF3 uses CMpfMcuDispMode, whose vtable differs from plain U8 fields. */
uint32_t c703_gt_mode(void *realtime);
void c703_gt_read_dashboard(void *realtime, const void *state, bool cruise_available,
                            struct c703_dashboard *);

#endif
