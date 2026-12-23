/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_RFCOMM_RADIO_H
#define C703_RFCOMM_RADIO_H

#include "c703_radio.h"
#include "c703_rfcomm.h"

/* Adapter between one authorized BR/EDR L2CAP channel and iAP2.
 * The bootstrap config is borrowed until the RFCOMM channel opens. Its
 * certificate, signer and other referenced data must outlive the session. */
typedef struct {
    c703_rfcomm serial;
    c703_radio radio;
    const c703_bootstrap *config;
    c703_link_write_fn send;
    void *transport;
} c703_rfcomm_radio;

int c703_rfcomm_radio_start(c703_rfcomm_radio *, const c703_bootstrap *, uint8_t channel,
                            size_t l2cap_mtu, c703_link_write_fn, void *, uint64_t now);
int c703_rfcomm_radio_feed(c703_rfcomm_radio *, const uint8_t *sdu, size_t size, uint64_t now);
int c703_rfcomm_radio_tick(c703_rfcomm_radio *, uint64_t now);
int c703_rfcomm_radio_disconnect(c703_rfcomm_radio *, uint64_t now);
void c703_rfcomm_radio_reset(c703_rfcomm_radio *);
uint64_t c703_rfcomm_radio_deadline(const c703_rfcomm_radio *);

#endif
