/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_RECEIVER_H
#define C703_RECEIVER_H
#include "c703_radio.h"
#include "c703_session.h"

enum { C703_RECEIVER_AGAIN = -24 };
typedef bool (*c703_receiver_peer_fn)(void *, struct in_addr);

struct c703_receiver {
    int listener;
    uint16_t port;
    bool open;
    struct c703_session_config cfg;
    c703_receiver_peer_fn matches_peer;
    void *peer_context;
    char device_id[64], source_version[40];
};

/* Single use, no discovery, wildcard bind, keys on disk or serial access.
 * Caller validates interface/peer using the active iAP2/authorized AP path
 * and prepares the actual identity + /info plist; config storage is borrowed.
 * Start with a closed receiver. /info must contain deviceID and sourceVersion.
 * Listen first so bootstrap advertises a live endpoint. Hand out one accepted
 * control fd only after the same iAP2 exchange acknowledges the handoff. */
int c703_receiver_open(struct c703_receiver *, const struct c703_session_config *, uint16_t requested);
/* Requires a concrete interface name and zero initial cfg.peer. The caller's
 * admission callback verifies the candidate against a provisioned station on
 * this AP. The returned control address is pinned in receiver.cfg.peer. */
int c703_receiver_open_ap(struct c703_receiver *, const struct c703_session_config *, uint16_t requested,
                           c703_receiver_peer_fn, void *peer_context);
/* Suitable as c703_bootstrap endpoint_ready; uses a concrete bound IPv4
 * address, port and identity. The endpoint must advertise that same address. */
bool c703_receiver_ready(void *, const c703_endpoint *);
/* Closes the listener on return, does not persist. Deadline is absolute
 * monotonic milliseconds. The caller owns the output fd on success and
 * can pass it to c703_session_run once. */
int c703_receiver_accept(struct c703_receiver *, const c703_radio *, uint64_t deadline_ms);
/* Nonblocking variant for an event loop also driving HCI. The caller closes
 * on terminal error and monitors the handoff deadline between calls. */
int c703_receiver_try_accept(struct c703_receiver *, const c703_radio *);
void c703_receiver_close(struct c703_receiver *);
#endif
