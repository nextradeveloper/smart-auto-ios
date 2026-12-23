/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_GT_DISCOVERY_H
#define C703_GT_DISCOVERY_H

#include <stddef.h>
#include <stdint.h>

enum { C703_GT_PHONE_MAX = 16 };

struct c703_gt_phone {
    uint8_t address[6];
    char name[249];
};

struct c703_gt_discovery {
    uint8_t local[6];
    size_t count;
    struct c703_gt_phone phones[C703_GT_PHONE_MAX];
};

/* The caller owns the exclusive, configured nonblocking H4 UART. Addresses
 * are in display order. Names can be empty. Discovery never pairs a device.
 * A caught signal that interrupts the wait cancels the outstanding request. */
int c703_gt_discover(int configured_exclusive_uart_fd, struct c703_gt_discovery *out);

#endif
