/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_H4_H
#define C703_H4_H

#include "c703_hci.h"
#include <poll.h>

enum { C703_H4_IO = -26 };

typedef struct {
    int fd;
    uint8_t kind;
    size_t used, total;
    uint8_t input[C703_HCI_PDU_MAX + 4u];
    size_t written, queued;
    uint8_t output[(C703_HCI_QUEUE + 1u) * (C703_HCI_PDU_MAX + 5u)];
} c703_h4;

/* Borrow an exclusive, nonblocking H4 tty. Board code must establish its
 * identity, configure/restores the port, and release the controller at end.
 * Packet storage is valid only throughout the callback; no reentry into
 * dispatch. In- and outbound bytes are discarded on close. */
int c703_h4_init(c703_h4 *, int fd);
struct pollfd c703_h4_poll(const c703_h4 *);
int c703_h4_write(void *, uint8_t kind, const uint8_t *, size_t);
int c703_h4_dispatch(c703_h4 *, short, c703_hci_write_fn receive, void *context);
void c703_h4_close(c703_h4 *);

#endif
