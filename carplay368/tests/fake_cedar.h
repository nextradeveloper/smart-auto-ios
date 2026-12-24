/* SPDX-License-Identifier: AGPL-3.0-or-later */
/* Between fake_cedar.c and h264d368.c: first the settings, then pieces, each after its length
 * (u32); after each piece comes this, and then the picture as I420 without gaps. */
#ifndef FAKE_CEDAR_H
#define FAKE_CEDAR_H
#include <stdint.h>
#define FAKE_CEDAR_SOCKET "h264d368"        /* in the abstract namespace */
struct fake_picture { int32_t width, height, full_range, matrix; };
#endif
