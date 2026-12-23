/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_GT_INPUT_H
#define C703_GT_INPUT_H

#include "c703_controls.h"

enum c703_gt_input_source {
    C703_GT_INPUT_MPF23 = 1u << 0,
    C703_GT_INPUT_LEGACY = 1u << 1,
};

/* Cached values are independent MCU event sources. Zero clears an event,
 * not a proven physical switch-UP edge. Used by one input/UI thread. */
struct c703_gt_input {
    struct c703_controls *controls;
    uint32_t last_mpf23, last_legacy;
    bool mpf_consumed, legacy_consumed;
};

void c703_gt_input_init(struct c703_gt_input *, struct c703_controls *);
/* Update context before handling exact, confirmed MCU gestures. Each short
 * event is wrapped as logical DOWN/UP; each long as DOWN/LONG/UP. These are
 * software transactions, not reconstructed physical edges or a hold timer.
 * now_ms is the UART arrival time, so queued events retain their actual gap
 * for UP/DOWN double taps even when the UI drains them in one frame.
 *
 * Sources are processed independently in the explicit software order MPF23,
 * then legacy. This order does not claim their physical arrival order.
 * Return a source bitmask that the real OEM adapter must consume. Repeated
 * samples never resend an event; consumed pulses stay consumed until zero,
 * including the long-LEFT release tail after control has returned to OEM mode.
 * Unknown values send no HID. In owned mode both input sources are consumed.
 * This function does not write OEM fields or send MCU commands. */
unsigned c703_gt_input_sample(struct c703_gt_input *, bool page_active,
                                bool menu_open, bool video_ready,
                                uint32_t mpf23, uint32_t legacy, uint64_t now_ms);

#endif
