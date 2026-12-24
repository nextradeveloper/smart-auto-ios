/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_CLASSIC_H
#define C703_CLASSIC_H

#include "c703_l2cap.h"
#include "c703_rfcomm_radio.h"
#include "c703_sdp.h"

typedef enum {
    C703_CLASSIC_CLOSED, C703_CLASSIC_SDP_OPEN, C703_CLASSIC_DISCOVERY, C703_CLASSIC_SDP_CLOSE,
    C703_CLASSIC_RFCOMM_OPEN, C703_CLASSIC_SERIAL, C703_CLASSIC_CLOSING
} c703_classic_state;

/* One user's selected, already authenticated and encrypted BR/EDR ACL.
 * The lower transport owns that peer binding and calls reset on its loss or
 * encryption failure. Pass whole L2CAP PDUs and use one monotonic clock.
 * Config and any storage it references must outlive this connection. */
typedef struct {
    c703_classic_state state;
    c703_l2cap acl;
    c703_sdp sdp;
    c703_rfcomm_radio stream;
    const c703_bootstrap *config;
    c703_link_write_fn write;
    void *context;
    uint64_t again;             /* when to ask for a refused channel once more, 0: none was refused */
    unsigned refused;
    uint16_t transaction;
} c703_classic;

int c703_classic_start(c703_classic *, const c703_bootstrap *, uint16_t transaction,
                       c703_link_write_fn write, void *context, uint64_t now);
int c703_classic_feed(c703_classic *, const uint8_t *pdu, size_t size, uint64_t now);
int c703_classic_tick(c703_classic *, uint64_t now);
int c703_classic_disconnect(c703_classic *, uint64_t now);
void c703_classic_reset(c703_classic *);
uint64_t c703_classic_deadline(const c703_classic *);
bool c703_classic_handoff(const c703_classic *);

#endif
