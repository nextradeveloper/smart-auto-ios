/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_GT_SERIAL_H
#define C703_GT_SERIAL_H
#include <termios.h>
int c703_gt_serial_open(const char *device, struct termios *saved);
#endif
