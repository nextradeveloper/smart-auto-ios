/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_SDP_H
#define C703_SDP_H

#include "c703_link.h"

#define C703_SDP_PSM 1u
#define C703_SDP_RESPONSE_CAPACITY 2048u

enum { C703_SDP_TIMEOUT = -12, C703_SDP_REMOTE_ERROR = -13, C703_SDP_NO_SERVICE = -14 };

typedef enum { C703_SDP_IDLE, C703_SDP_PENDING, C703_SDP_RESOLVED, C703_SDP_FAILED } c703_sdp_state;

/* One phone and one L2CAP SDP channel. The caller owns the verified phone
 * connection and sends/receives a whole SDP PDU in each L2CAP SDU. A result
 * is valid only on the same ACL connection. Call tick when the clock reaches
 * deadline even if there is no incoming traffic. Callbacks may not reenter. */
typedef struct {
    c703_sdp_state state;
    c703_link_write_fn send;
    void *context;
    uint64_t now, deadline;
    uint16_t transaction, page_limit;
    size_t used;
    uint8_t remaining, channel;
    uint8_t attributes[C703_SDP_RESPONSE_CAPACITY];
} c703_sdp;

int c703_sdp_start(c703_sdp *, uint16_t transaction, size_t l2cap_mtu,
                   c703_link_write_fn send, void *context, uint64_t now);
int c703_sdp_feed(c703_sdp *, const uint8_t *, size_t, uint64_t now);
int c703_sdp_tick(c703_sdp *, uint64_t now);
void c703_sdp_reset(c703_sdp *);

#endif
