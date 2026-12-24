/* SPDX-License-Identifier: GPL-3.0-only */
#include "c703_radio.h"

static void clear(void *p, size_t n) {
    volatile uint8_t *bytes = p;
    while (n--) *bytes++ = 0;
}

void c703_radio_close(c703_radio *r) {
    if (!r) return;
    clear(r, sizeof(*r));
    r->link.state = C703_LINK_CLOSED;
}

static int failure(c703_radio *r, int result) {
    c703_radio_close(r);
    return result;
}

static int write_wire(void *context, const uint8_t *bytes, size_t size) {
    c703_radio *r = context;
    return r->write(r->transport, bytes, size);
}

static void got_message(void *context, uint16_t id, const uint8_t *body, size_t n) {
    c703_radio *r = context;
    if (r->result) return;
    /* A phone can send several CSM messages in one iAP2 frame. Preserve
     * pending replies and append any next reply to the same bounded buffer. */
    size_t written = 0;
    r->result = c703_bootstrap_handle(&r->boot, id, body, n, r->now_ms,
                                      r->reply + r->reply_size, sizeof(r->reply) - r->reply_size, &written);
    if (!r->result) r->reply_size += written;
}

static void data_wire(void *context, uint8_t session, const uint8_t *bytes, size_t size) {
    c703_radio *r = context;
    if (r->result || session != C703_LINK_CONTROL_SESSION) return;
    int rc = c703_csm_feed(&r->csm, bytes, size, got_message, r);
    if (rc) r->result = rc;
}

static int flush(c703_radio *r) {
    /* The iAP2 callback cannot reenter the link engine. Flush the CSM reply
     * here, after the feed returns and the peer ACK has released window slots. */
    if (r->result) return failure(r, r->result);
    size_t maximum = c703_link_max_payload(&r->link);
    if (r->reply_size && !maximum) return failure(r, C703_LINK_STOPPED);
    /* Always bound work by the advertised window. */
    for (unsigned i = 0; i < C703_LINK_WINDOW && r->reply_size; ++i) {
        size_t count = r->reply_size - r->reply_sent;
        if (count > maximum) count = maximum;
        int rc = c703_link_send(&r->link, C703_LINK_CONTROL_SESSION, r->reply + r->reply_sent,
                                count, r->now_ms);
        if (rc == C703_NO_SPACE) break;
        if (rc) return failure(r, rc);
        clear(r->reply + r->reply_sent, count);
        r->reply_sent += count;
        if (r->reply_sent == r->reply_size) r->reply_size = r->reply_sent = 0;
    }
    return 0;
}

static int start_radio(c703_radio *r, const c703_bootstrap *cfg,
                        c703_link_write_fn write, void *transport, uint64_t now, bool tunnel) {
    if (!r || !cfg || cfg == &r->boot || cfg->stage != C703_BOOT_WAIT_IDENTIFICATION ||
        !write || now >= cfg->deadline_ms) return C703_INVALID;
    c703_radio_close(r);
    r->boot = *cfg;
    r->write = write;
    r->transport = transport;
    r->now_ms = now;
    int rc = c703_link_init(&r->link, write_wire, data_wire, r);
    if (!rc) rc = tunnel ? c703_link_start_tunnel(&r->link, now) : c703_link_start(&r->link, now);
    if (rc) return failure(r, rc);
    r->live = true;
    return 0;
}

int c703_radio_start(c703_radio *r, const c703_bootstrap *cfg,
                     c703_link_write_fn write, void *transport, uint64_t now) {
    return start_radio(r, cfg, write, transport, now, false);
}

int c703_radio_start_tunnel(c703_radio *r, const c703_bootstrap *cfg,
                            c703_link_write_fn write, void *transport, uint64_t now) {
    return start_radio(r, cfg, write, transport, now, true);
}

bool c703_radio_tunnel_authenticated(const c703_radio *r) {
    return r && r->live && r->link.tunnel && r->boot.auth.state == C703_MFI_ACCEPTED &&
           !r->reply_size && !r->link.tx_count;
}

static int set_time(c703_radio *r, uint64_t now) {
    if (!r || !r->live) return C703_LINK_STOPPED;
    if (now < r->now_ms) return failure(r, C703_INVALID);
    if (now >= r->boot.deadline_ms) return failure(r, C703_BOOT_EXPIRED);
    r->now_ms = now;
    return 0;
}

int c703_radio_feed(c703_radio *r, const uint8_t *bytes, size_t size, uint64_t now) {
    int rc = set_time(r, now);
    if (rc) return rc;
    rc = c703_link_feed(&r->link, bytes, size, now);
    return rc ? failure(r, rc) : flush(r);
}

int c703_radio_tick(c703_radio *r, uint64_t now) {
    int rc = set_time(r, now);
    if (rc) return rc;
    rc = c703_link_tick(&r->link, now);
    return rc ? failure(r, rc) : flush(r);
}

uint64_t c703_radio_deadline(const c703_radio *r) {
    if (!r || !r->live) return C703_LINK_NO_DEADLINE;
    uint64_t next = c703_link_deadline(&r->link);
    return next < r->boot.deadline_ms ? next : r->boot.deadline_ms;
}

bool c703_radio_handoff(const c703_radio *r) {
    return r && r->live && r->boot.stage == C703_BOOT_START_SENT &&
           !r->reply_size && !r->link.tx_count;
}

int c703_radio_start_again(c703_radio *r, uint64_t now) {
    if (!c703_radio_handoff(r)) return C703_INVALID;
    int rc = set_time(r, now);
    if (rc) return rc;
    rc = c703_bootstrap_start_again(&r->boot, now, r->reply, sizeof(r->reply), &r->reply_size);
    return rc ? failure(r, rc) : flush(r);
}
