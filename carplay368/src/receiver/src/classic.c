/* SPDX-License-Identifier: GPL-3.0-only */
#include "c703_classic.h"

/* A phone that was paired a moment ago may refuse the first channel. Asked again a little later it
 * takes it; without that the connection would end right after its owner agreed to pair. */
enum { REFUSALS = 5, AGAIN_MS = 1000 };

void c703_classic_reset(c703_classic *c) {
    if (!c) return;
    c703_rfcomm_radio_reset(&c->stream);
    c703_sdp_reset(&c->sdp);
    c->acl = (c703_l2cap){0};
    c->state = C703_CLASSIC_CLOSED;
    c->config = NULL;
    c->write = NULL;
    c->context = NULL;
    c->again = 0;
    c->refused = 0;
}

static int finish(c703_classic *c, int rc) {
    if (rc) c703_classic_reset(c);
    return rc;
}

static int send_pdu(void *context, const uint8_t *data, size_t n) {
    c703_classic *c = context;
    return c->write(c->context, data, n);
}

static int receive_sdu(void *context, const uint8_t *data, size_t n) {
    c703_classic *c = context;
    if (c->state == C703_CLASSIC_DISCOVERY)
        return c703_sdp_feed(&c->sdp, data, n, c->acl.now);
    if (c->state == C703_CLASSIC_SERIAL)
        return c703_rfcomm_radio_feed(&c->stream, data, n, c->acl.now);
    return C703_INVALID;
}

static int open_channel(c703_classic *c, uint64_t now) {
    const bool sdp = c->state == C703_CLASSIC_SDP_OPEN;
    return c703_l2cap_open(&c->acl, sdp ? C703_SDP_PSM : C703_RFCOMM_PSM,
                           sdp ? C703_L2CAP_FIRST_CID : C703_L2CAP_FIRST_CID + 1u, C703_L2CAP_MTU_MAX, now);
}

int c703_classic_start(c703_classic *c, const c703_bootstrap *config, uint16_t transaction,
                       c703_link_write_fn write, void *context, uint64_t now) {
    if (!c || !config || config == &c->stream.radio.boot ||
        config->stage != C703_BOOT_WAIT_IDENTIFICATION || now >= config->deadline_ms || !write)
        return C703_INVALID;
    c703_classic_reset(c);
    c->config = config;
    c->write = write;
    c->context = context;
    c->transaction = transaction;
    c->state = C703_CLASSIC_SDP_OPEN;
    int rc = c703_l2cap_init(&c->acl, send_pdu, receive_sdu, c);
    if (!rc) rc = open_channel(c, now);
    return finish(c, rc);
}

static int advance(c703_classic *c, uint64_t now) {
    uint16_t mtu = c->acl.rx_mtu < c->acl.tx_mtu ? c->acl.rx_mtu : c->acl.tx_mtu;
    if (c->acl.state == C703_L2CAP_IDLE) {
        if (c->again) {
            if (now < c->again) return 0;
            c->again = 0;
            return open_channel(c, now);
        }
        if (c->state == C703_CLASSIC_SDP_CLOSE) {
            c->state = C703_CLASSIC_RFCOMM_OPEN;
            c->refused = 0;
            return open_channel(c, now);
        }
        int rc = c->state == C703_CLASSIC_CLOSING ? 0 : C703_LINK_STOPPED;
        c703_classic_reset(c);
        return rc;
    }
    if (c->acl.state != C703_L2CAP_OPEN) return 0;
    switch (c->state) {
    case C703_CLASSIC_SDP_OPEN:
        c->state = C703_CLASSIC_DISCOVERY;
        return c703_sdp_start(&c->sdp, c->transaction, mtu, c703_l2cap_send, &c->acl, now);
    case C703_CLASSIC_DISCOVERY:
        if (c->sdp.state != C703_SDP_RESOLVED) return 0;
        c->state = C703_CLASSIC_SDP_CLOSE;
        return c703_l2cap_disconnect(&c->acl, now);
    case C703_CLASSIC_RFCOMM_OPEN:
        c->state = C703_CLASSIC_SERIAL;
        return c703_rfcomm_radio_start(&c->stream, c->config, c->sdp.channel, mtu,
                                      c703_l2cap_send, &c->acl, now);
    case C703_CLASSIC_SERIAL:
        if (c->stream.serial.state == C703_RFCOMM_CLOSED) {
            c->state = C703_CLASSIC_CLOSING;
            return c703_l2cap_disconnect(&c->acl, now);
        }
        return 0;
    default:
        return 0;
    }
}

static int check_time(c703_classic *c, uint64_t now) {
    if (!c || c->state == C703_CLASSIC_CLOSED) return C703_LINK_STOPPED;
    if (c->state != C703_CLASSIC_CLOSING && now >= c->config->deadline_ms)
        return finish(c, C703_BOOT_EXPIRED);
    return 0;
}

int c703_classic_feed(c703_classic *c, const uint8_t *pdu, size_t n, uint64_t now) {
    int rc = check_time(c, now);
    if (rc) return rc;
    rc = c703_l2cap_feed(&c->acl, pdu, n, now);
    if (rc == C703_L2CAP_REFUSED && c->refused < REFUSALS &&
        (c->state == C703_CLASSIC_SDP_OPEN || c->state == C703_CLASSIC_RFCOMM_OPEN)) {
        const uint8_t serial = c->acl.serial;      /* a number used twice could pass for a repeat */
        ++c->refused;
        c->again = now + AGAIN_MS;
        rc = c703_l2cap_init(&c->acl, send_pdu, receive_sdu, c);
        c->acl.serial = serial;
    }
    if (!rc) rc = advance(c, now);
    return finish(c, rc);
}

int c703_classic_tick(c703_classic *c, uint64_t now) {
    int rc = check_time(c, now);
    if (rc) return rc;
    rc = c703_l2cap_tick(&c->acl, now);
    if (!rc && c->again) rc = advance(c, now);
    if (!rc && c->state == C703_CLASSIC_DISCOVERY) rc = c703_sdp_tick(&c->sdp, now);
    if (!rc && c->state == C703_CLASSIC_SERIAL) rc = c703_rfcomm_radio_tick(&c->stream, now);
    return finish(c, rc);
}

int c703_classic_disconnect(c703_classic *c, uint64_t now) {
    if (!c || c->state == C703_CLASSIC_CLOSED) return C703_LINK_STOPPED;
    if (c->state == C703_CLASSIC_SERIAL)
        return finish(c, c703_rfcomm_radio_disconnect(&c->stream, now));
    c->state = C703_CLASSIC_CLOSING;
    c->again = 0;
    return finish(c, c703_l2cap_disconnect(&c->acl, now));
}

uint64_t c703_classic_deadline(const c703_classic *c) {
    if (!c || c->state == C703_CLASSIC_CLOSED) return UINT64_MAX;
    uint64_t result = c->state == C703_CLASSIC_CLOSING ? UINT64_MAX : c->config->deadline_ms;
    if (c->acl.deadline && c->acl.deadline < result) result = c->acl.deadline;
    if (c->again && c->again < result) result = c->again;
    if (c->state == C703_CLASSIC_DISCOVERY && c->sdp.deadline < result) result = c->sdp.deadline;
    if (c->state == C703_CLASSIC_SERIAL) {
        uint64_t next = c703_rfcomm_radio_deadline(&c->stream);
        if (next < result) result = next;
    }
    return result;
}

bool c703_classic_handoff(const c703_classic *c) {
    return c && c->state == C703_CLASSIC_SERIAL && c703_radio_handoff(&c->stream.radio);
}
