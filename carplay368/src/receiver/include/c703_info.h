/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_INFO_H
#define C703_INFO_H

#include "c703_iap2.h"
#include "c703_view.h"

typedef struct {
    struct c703_rect content; /* Destination on the instrument panel, in pixels. */
    unsigned width_mm, height_mm; /* Physical size of that content area. */
    unsigned fps;
    const char *uuid;
} c703_display;

typedef struct {
    const char *device_id, *source_version;
    uint64_t features;
    uint32_t audio_formats;
    bool right_hand_drive, hid_knob;
    c703_display display;
} c703_info;

/* The video stream covers only display.content, with origin (0, 0) in
 * AirPlay. Use that same rectangle as the renderer destination. Returns
 * owned binary plist bytes. Release them with c703_info_free. */
int c703_info_build(const c703_info *, const c703_accessory *, uint8_t **bytes, size_t *size);
void c703_info_free(uint8_t *bytes);

#endif
