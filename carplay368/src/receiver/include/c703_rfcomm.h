/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_RFCOMM_H
#define C703_RFCOMM_H

#include "c703_link.h"

#define C703_RFCOMM_PSM 3u
#define C703_RFCOMM_FRAME_MAX 1024u
#define C703_RFCOMM_QUEUE (C703_LINK_FRAME_MAX * C703_LINK_WINDOW * 2u)

enum { C703_RFCOMM_TIMEOUT = -10, C703_RFCOMM_UNSUPPORTED = -11 };

typedef enum {
    C703_RFCOMM_CLOSED, C703_RFCOMM_MUX, C703_RFCOMM_PN,
    C703_RFCOMM_DLC, C703_RFCOMM_MSC, C703_RFCOMM_OPEN,
    C703_RFCOMM_DISC, C703_RFCOMM_MUX_DISC
} c703_rfcomm_state;

typedef int (*c703_rfcomm_receive_fn)(void *, const uint8_t *, size_t);

/* Initiator for a single outgoing credit-based RFCOMM DLC. The caller
 * establishes an encrypted BR/EDR L2CAP channel to the user-selected peer
 * on PSM 3 and resolves server_channel via SDP. Each write/feed is one SDU.
 * All operations have one owner, use one monotonic clock and are non-reentrant
 * except that the receive callback may enqueue outbound bytes. */
typedef struct {
    c703_rfcomm_state state;
    c703_link_write_fn send_sdu;
    c703_rfcomm_receive_fn receive;
    void *context;
    uint64_t now, deadline;
    size_t queued, read_at;
    uint16_t sdu_mtu, mtu, tx_credits;
    uint8_t dlci, rx_credits;
    bool sent_msc_reply, got_msc_reply;
    uint8_t queue[C703_RFCOMM_QUEUE];
} c703_rfcomm;

int c703_rfcomm_start(c703_rfcomm *, uint8_t server_channel, size_t l2cap_mtu,
                      c703_link_write_fn send_sdu, c703_rfcomm_receive_fn receive,
                      void *context, uint64_t now);
int c703_rfcomm_feed(c703_rfcomm *, const uint8_t *sdu, size_t size, uint64_t now);
int c703_rfcomm_tick(c703_rfcomm *, uint64_t now);
int c703_rfcomm_disconnect(c703_rfcomm *, uint64_t now);
void c703_rfcomm_reset(c703_rfcomm *);
uint64_t c703_rfcomm_deadline(const c703_rfcomm *);
/* Whole-write acceptance, no lower-layer I/O until feed or tick. */
int c703_rfcomm_enqueue(void *, const uint8_t *, size_t);

#endif
