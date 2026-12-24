/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_NET_H
#define C703_NET_H

#include "c703_rtsp.h"
#include "c703_screen.h"
#include <netinet/in.h>

struct c703_net_media {
    struct in_addr local, peer;
    const char *interface_name;
    int timing, events, keepalive, screen_listener, screen_peer, tunnel_listener;
    bool initialized, started;
    uint16_t peer_timing_port;
    c703_screen screen;
    uint8_t *scratch;
    size_t capacity;
    c703_screen_output output;
    void *context;
};

/* One verified control connection owns this adapter. Pass the actual local
 * address on the selected AP and the observed authenticated peer address,
 * never claims supplied in a plist. IPv4 only. No wildcard binds. Call from
 * one event loop; the owner enforces setup/read/idle deadlines and closes on
 * any terminal media/control error. No port exists before RTSP setup. */
int c703_net_media_init(struct c703_net_media *, struct in_addr local,
                         struct in_addr peer, uint8_t *scratch, size_t capacity,
                         c703_screen_output, void *);
/* Optional interface restriction for control and every media socket. A
 * concrete IPv4 address alone is insufficient on AP/P2P dual interfaces. */
int c703_net_bind_interface(int fd, const char *interface_name, struct in_addr local);
void c703_net_media_interface(struct c703_net_media *, const char *interface_name);
const struct c703_rtsp_media_ops *c703_net_media_ops(void);
void c703_net_media_close(struct c703_net_media *);

/* Call only with the media listener or peer fd readable (including HUP).
 * Returns 0 for progress/no pending data, negative on closed/error. A
 * mismatched peer is discarded without touching the authenticated stream.
 * Caller should stop rendering immediately on a terminal return, which ends
 * this stream only; the phone may set up another. */
int c703_net_screen_step(struct c703_net_media *);
/* Non-consuming TCP probe, used only for a pending overload recovery.
 * True means neither a partial screen packet nor socket bytes remain;
 * EOF and socket errors are not a drained live stream. */
bool c703_net_screen_drained(const struct c703_net_media *);

/* The adapter only provides the timing/keepalive sockets and event accept.
 * Caller owns returned event fd and must run the encrypted event protocol;
 * caller owns timing/keepalive protocol but must not close those borrowed fds. */
int c703_net_accept_event(const struct c703_net_media *);
/* Another control connection of the same phone; below 0: none. */
int c703_net_accept_control(const struct c703_net_media *, int listener);
int c703_net_accept_tunnel(struct c703_net_media *);

#endif
