/* SPDX-License-Identifier: GPL-3.0-only */
#include "c703_rfcomm_radio.h"

void c703_rfcomm_radio_reset(c703_rfcomm_radio *r) {
    if (!r) return;
    c703_radio_close(&r->radio);
    c703_rfcomm_reset(&r->serial);
    r->config = NULL;
    r->send = NULL;
    r->transport = NULL;
}

static int send_sdu(void *context, const uint8_t *bytes, size_t n) {
    c703_rfcomm_radio *r = context;
    return r->send(r->transport, bytes, n);
}

static int receive_bytes(void *context, const uint8_t *bytes, size_t n) {
    c703_rfcomm_radio *r = context;
    return c703_radio_feed(&r->radio, bytes, n, r->serial.now);
}

static int finish(c703_rfcomm_radio *r, int rc) {
    if (rc || r->serial.state == C703_RFCOMM_CLOSED) c703_rfcomm_radio_reset(r);
    return rc;
}

int c703_rfcomm_radio_start(c703_rfcomm_radio *r, const c703_bootstrap *config,
                            uint8_t channel, size_t mtu, c703_link_write_fn send,
                            void *transport, uint64_t now) {
    if (!r || !config || config == &r->radio.boot || !send ||
        config->stage != C703_BOOT_WAIT_IDENTIFICATION || now >= config->deadline_ms)
        return C703_INVALID;
    c703_rfcomm_radio_reset(r);
    r->config = config;
    r->send = send;
    r->transport = transport;
    return finish(r, c703_rfcomm_start(&r->serial, channel, mtu, send_sdu, receive_bytes, r, now));
}

int c703_rfcomm_radio_feed(c703_rfcomm_radio *r, const uint8_t *p, size_t n, uint64_t now) {
    if (!r) return C703_INVALID;
    if (r->config && now >= r->config->deadline_ms) return finish(r, C703_BOOT_EXPIRED);
    int rc = c703_rfcomm_feed(&r->serial, p, n, now);
    if (!rc && r->serial.state == C703_RFCOMM_OPEN && r->config) {
        rc = c703_radio_start(&r->radio, r->config, c703_rfcomm_enqueue, &r->serial, now);
        r->config = NULL;
        if (!rc) rc = c703_rfcomm_tick(&r->serial, now);
    }
    if (!rc && r->radio.live && r->serial.state != C703_RFCOMM_OPEN)
        c703_radio_close(&r->radio);
    return finish(r, rc);
}

int c703_rfcomm_radio_tick(c703_rfcomm_radio *r, uint64_t now) {
    if (!r) return C703_INVALID;
    if (r->config && now >= r->config->deadline_ms) return finish(r, C703_BOOT_EXPIRED);
    int rc = r->radio.live ? c703_radio_tick(&r->radio, now) : 0;
    if (!rc) rc = c703_rfcomm_tick(&r->serial, now);
    return finish(r, rc);
}

int c703_rfcomm_radio_disconnect(c703_rfcomm_radio *r, uint64_t now) {
    if (!r) return C703_INVALID;
    r->config = NULL;
    c703_radio_close(&r->radio);
    return finish(r, c703_rfcomm_disconnect(&r->serial, now));
}

uint64_t c703_rfcomm_radio_deadline(const c703_rfcomm_radio *r) {
    if (!r) return UINT64_MAX;
    uint64_t end = c703_rfcomm_deadline(&r->serial);
    uint64_t boot = r->config ? r->config->deadline_ms : c703_radio_deadline(&r->radio);
    return end < boot ? end : boot;
}
