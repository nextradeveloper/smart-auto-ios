/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_SERVICES_H
#define C703_SERVICES_H

#include "c703_l2cap.h"

/* The dash's own list of services (SDP), for a phone that called it: an iPhone whose owner chose the
 * dash in a list looks there for what the dash is before it stays paired. One channel at a time, beside
 * the dash's own channel to the phone. Nothing else of the phone's is let in here. */
typedef struct {
    c703_link_write_fn write;
    void *context;
    uint16_t peer_cid, tx_mtu;
    bool open, theirs, ours;    /* the channel; its two configurations are agreed */
} c703_services;

/* 16-byte UUIDs, first byte first, that say "this is a CarPlay accessory". */
extern const uint8_t c703_uuid_iap2[16], c703_uuid_carplay[16];

void c703_services_init(c703_services *, c703_link_write_fn write, void *context);
/* 1: the PDU was for the services, 0: it was not, negative: the link is unusable. `alone`: there is no
 * other channel yet, so every signal is answered here. */
int c703_services_feed(c703_services *, const uint8_t *pdu, size_t size, bool alone);

#endif
