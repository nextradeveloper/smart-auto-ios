/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_GT_DISCOVERY_H
#define C703_GT_DISCOVERY_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum { C703_GT_PHONE_MAX = 16, C703_GT_DBM_UNKNOWN = -128 };

struct c703_gt_phone {
    uint8_t address[6];
    int8_t dbm;                 /* how strongly it was heard at best */
};

struct c703_gt_discovery {
    uint8_t local[6];
    size_t count;
    struct c703_gt_phone phones[C703_GT_PHONE_MAX];
    bool called;                /* phones[0] is calling the dash, and has no answer yet */
    unsigned searches;          /* how many it took */
};

struct c703_gt_search {
    const char *name;
    bool listen_first;          /* a phone was asked a moment ago: now it may call before the dash searches again */
    bool listen_only;           /* never searches */
    const uint8_t *from;        /* takes the call of this phone alone; NULL: of any */
    bool (*wanted)(void *);     /* asked twice a second; NULL: until something is found */
    void *context;
};

/* Until a phone is found, a phone calls, or it is no longer wanted (C703_LINK_STOPPED). All the time
 * the dash can be found too, under `name` and the last two bytes of its address: a phone's owner may
 * choose it in a list on the phone. A chip that searches hardly listens, and one that is reset is gone
 * from that list, so it is set up once, with all that c703_hci_answer needs, and between two short
 * searches it only listens. If the phone then calls, this ends at once with `called`; the chip must not
 * be reset until c703_hci_answer has it, within 20 s. Phones that were found may still call for some
 * seconds before this returns.
 *
 * The caller owns the exclusive, configured nonblocking H4 UART. Addresses
 * are in display order. Discovery never pairs a device. A readable stop_fd, or
 * a caught signal that interrupts the wait, cancels the outstanding request. */
int c703_gt_discover(int configured_exclusive_uart_fd, int stop_fd, const struct c703_gt_search *search,
                     struct c703_gt_discovery *out);

#endif
