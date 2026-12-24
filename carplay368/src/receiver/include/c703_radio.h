/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_RADIO_H
#define C703_RADIO_H

#include "c703_link.h"

enum { C703_RADIO_BACKPRESSURE = -9 };

/* Single owner, single encrypted RFCOMM connection to a phone the user
 * explicitly selected. The platform adapter owns that connection and must
 * verify its Bluetooth peer; this module is not a Bluetooth stack. */
typedef struct {
    c703_link link;
    c703_csm_parser csm;
    c703_bootstrap boot;
    uint8_t reply[C703_CSM_MAX];
    size_t reply_size, reply_sent;
    uint64_t now_ms;
    c703_link_write_fn write;
    void *transport;
    int result;
    bool live;
} c703_radio;

/* Pass a whole-frame write or bounded queue callback. The config and
 * signer remain valid until close; callbacks cannot reenter this session.
 * All operations use the same monotonic millisecond clock. */
int c703_radio_start(c703_radio *, const c703_bootstrap *configured,
                      c703_link_write_fn write, void *transport, uint64_t now_ms);
/* Same identification/MFi identity on a fresh iAP2 link inside trusted Wi-Fi. */
int c703_radio_start_tunnel(c703_radio *, const c703_bootstrap *configured,
                            c703_link_write_fn write, void *transport, uint64_t now_ms);
bool c703_radio_tunnel_authenticated(const c703_radio *);
int c703_radio_feed(c703_radio *, const uint8_t *, size_t, uint64_t now_ms);
int c703_radio_tick(c703_radio *, uint64_t now_ms);
uint64_t c703_radio_deadline(const c703_radio *);
/* True after endpoint reply was accepted by the transport and acknowledged
 * at link level. It says nothing about IP connection or rendered video. */
bool c703_radio_handoff(const c703_radio *);
/* Ask the phone once more to start CarPlay, only when c703_radio_handoff says true. The request
 * goes out with the next tick of the transport. */
int c703_radio_start_again(c703_radio *, uint64_t now_ms);
/* Caller must also discard its own transport queue and close the connection. */
void c703_radio_close(c703_radio *);

#endif
