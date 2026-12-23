/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_L2CAP_H
#define C703_L2CAP_H

#include "c703_link.h"

#define C703_L2CAP_MTU_MIN 48u
#define C703_L2CAP_MTU_MAX 1030u
#define C703_L2CAP_FIRST_CID 0x0040u

enum { C703_L2CAP_TIMEOUT = -15, C703_L2CAP_REFUSED = -16 };

typedef enum {
    C703_L2CAP_IDLE, C703_L2CAP_CONNECTING, C703_L2CAP_CONFIGURING,
    C703_L2CAP_OPEN, C703_L2CAP_CLOSING, C703_L2CAP_FAILED
} c703_l2cap_state;

typedef int (*c703_l2cap_receive_fn)(void *, const uint8_t *, size_t);

/* BR/EDR Basic Mode, one outgoing dynamic channel at a time on the same
 * authorized, encrypted ACL. The caller supplies whole, reassembled L2CAP
 * PDUs and owns HCI fragmentation and the authenticated peer binding.
 * The receive callback may send a reply but must not feed or close the link. */
typedef struct {
    c703_l2cap_state state;
    c703_link_write_fn write;
    c703_l2cap_receive_fn receive;
    void *ctx;
    uint64_t now, deadline;
    uint16_t local_cid, peer_cid, rx_mtu, tx_mtu, requested_mtu;
    uint16_t proposed_tx_mtu, proposed_rx_mtu;
    uint8_t serial, expected_id, option_mask[2];
    bool inbound_configured, outbound_configured, adjusted;
} c703_l2cap;

int c703_l2cap_init(c703_l2cap *, c703_link_write_fn, c703_l2cap_receive_fn, void *ctx);
int c703_l2cap_open(c703_l2cap *, uint16_t psm, uint16_t local_cid, uint16_t mtu, uint64_t now);
int c703_l2cap_feed(c703_l2cap *, const uint8_t *pdu, size_t size, uint64_t now);
int c703_l2cap_tick(c703_l2cap *, uint64_t now);
int c703_l2cap_send(void *, const uint8_t *sdu, size_t size);
int c703_l2cap_disconnect(c703_l2cap *, uint64_t now);

#endif
