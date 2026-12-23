/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_GT_KEY_ROUTE_H
#define C703_GT_KEY_ROUTE_H

#include <stdbool.h>
#include <stdint.h>

struct c703_gt_key_event { uint8_t mpf23, legacy; uint64_t t_ms; };

/* Pinned Linux parser route only; this does not change MCU execution.
 * Physical OK releases this route before forwarding the factory menu. */
int c703_gt_key_route_install(void);
int c703_gt_key_route_capture(bool owned);
int c703_gt_key_route_next(struct c703_gt_key_event *);

#endif
