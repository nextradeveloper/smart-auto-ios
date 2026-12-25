/* SPDX-License-Identifier: GPL-3.0-only */
#include "c703_l2cap.h"
#include "c703_rfcomm.h"
#include "c703_sdp.h"
#include "c703_trace.h"
#include <string.h>

enum {
    SIGNAL_CID = 1, SIGNAL_MAX = 128, DEFAULT_MTU = 672, TIMEOUT_MS = 5000,
    REJECT = 1, CONNECT_REQ, CONNECT_RSP, CONFIG_REQ, CONFIG_RSP, DISCONNECT_REQ,
    DISCONNECT_RSP, ECHO_REQ, ECHO_RSP, INFO_REQ, INFO_RSP,
    OPT_MTU = 1, OPT_FLUSH = 2, OPT_RFC = 4,
    CFG_SUCCESS = 0, CFG_UNACCEPTABLE = 1, CFG_REJECTED = 2, CFG_UNKNOWN = 3, CFG_PENDING = 4
};

static uint16_t le(const uint8_t *b) {
    return (uint16_t)(b[0] | ((unsigned)b[1] << 8));
}

static void put(uint8_t *b, size_t n) {
    b[0] = (uint8_t)n;
    b[1] = (uint8_t)(n >> 8);
}

static int fail(c703_l2cap *c, int rc) {
    c->state = C703_L2CAP_FAILED;
    c->deadline = 0;
    return rc;
}

int c703_l2cap_init(c703_l2cap *c, c703_link_write_fn write, c703_l2cap_receive_fn receive, void *ctx) {
    if (!c || !write || !receive) return C703_INVALID;
    *c = (c703_l2cap){.write = write, .receive = receive, .ctx = ctx};
    return 0;
}

static void idle(c703_l2cap *c) {
    c->state = C703_L2CAP_IDLE;
    c->expected_id = 0;
    c->deadline = 0;
    c->local_cid = c->peer_cid = 0;
}

static int clock_at(c703_l2cap *c, uint64_t now) {
    if (!c || !c->write || c->state == C703_L2CAP_FAILED) return C703_LINK_STOPPED;
    if (now < c->now || now > UINT64_MAX - TIMEOUT_MS) return fail(c, C703_INVALID);
    if (c->deadline && now >= c->deadline) return fail(c, C703_L2CAP_TIMEOUT);
    c->now = now;
    return 0;
}

static int signal(c703_l2cap *c, uint8_t code, uint8_t id, const uint8_t *body, size_t n) {
    uint8_t pdu[SIGNAL_MAX + 4u];
    if (n > SIGNAL_MAX - 4u) return C703_INVALID;
    put(pdu, n + 4u);
    put(pdu + 2, SIGNAL_CID);
    pdu[4] = code;
    pdu[5] = id;
    put(pdu + 6, n);
    if (n) memcpy(pdu + 8, body, n);
    return c->write(c->ctx, pdu, n + 8u);
}

static int request(c703_l2cap *c, uint8_t code, const uint8_t *body, size_t n) {
    if (++c->serial == 0) ++c->serial;
    c->expected_id = c->serial;
    return signal(c, code, c->serial, body, n);
}

int c703_l2cap_open(c703_l2cap *c, uint16_t psm, uint16_t cid, uint16_t mtu, uint64_t now) {
    if (!c || c->state != C703_L2CAP_IDLE || (psm != C703_SDP_PSM && psm != C703_RFCOMM_PSM) ||
        cid < C703_L2CAP_FIRST_CID || mtu < C703_L2CAP_MTU_MIN || mtu > C703_L2CAP_MTU_MAX)
        return C703_INVALID;
    int rc = clock_at(c, now);
    if (rc) return rc;
    c->local_cid = cid;
    c->requested_mtu = mtu;
    c->proposed_rx_mtu = mtu;
    c->proposed_tx_mtu = DEFAULT_MTU;
    c->rx_mtu = c->tx_mtu = 0;
    c->option_mask[0] = c->option_mask[1] = 0;
    c->inbound_configured = c->outbound_configured = c->adjusted = false;
    c->state = C703_L2CAP_CONNECTING;
    c->deadline = now + TIMEOUT_MS;
    uint8_t body[4];
    put(body, psm);
    put(body + 2, cid);
    rc = request(c, CONNECT_REQ, body, sizeof(body));
    return rc ? fail(c, rc) : 0;
}

static int configuration(c703_l2cap *c, bool options) {
    uint8_t body[8] = {0, 0, 0, 0, OPT_MTU, 2, 0, 0};
    put(body, c->peer_cid);
    if (options) put(body + 6, c->requested_mtu);
    return request(c, CONFIG_REQ, body, options ? sizeof(body) : 4u);
}

static int connection_result(c703_l2cap *c, uint8_t id, const uint8_t *p, size_t n) {
    if (c->state != C703_L2CAP_CONNECTING || id != c->expected_id) return 0;
    if (n != 8 || le(p + 2) != c->local_cid) return C703_INVALID;
    uint16_t result = le(p + 4), status = le(p + 6);
    if (result == 1 && status <= 2) return 0;
    if (result) {
        trace("L2CAP channel refused %u", (unsigned)result);
        return C703_L2CAP_REFUSED;
    }
    if (status || le(p) < C703_L2CAP_FIRST_CID) return C703_INVALID;
    c->peer_cid = le(p);
    c->state = C703_L2CAP_CONFIGURING;
    c->deadline = c->now + TIMEOUT_MS;
    return configuration(c, true);
}

static void maybe_open(c703_l2cap *c) {
    if (c->inbound_configured && c->outbound_configured) {
        c->state = C703_L2CAP_OPEN;
        c->deadline = 0;
        c->expected_id = 0;
    }
}

/* For Basic Mode only the MTU is negotiated. The hint bit allows unrecognized
 * options to be ignored. A mandatory non-Basic mode can be countered. */
static unsigned parse_options(const uint8_t *p, size_t n, uint16_t *mtu, uint8_t *seen,
                              uint8_t *error_type) {
    while (n) {
        if (n < 2 || p[1] > n - 2u) return CFG_REJECTED;
        uint8_t k = p[0] & 0x7fu, size = p[1];
        if (k == OPT_MTU) {
            if (size != 2 || (*seen & (1u << OPT_MTU))) return CFG_REJECTED;
            *seen |= 1u << OPT_MTU;
            *mtu = le(p + 2);
            if (*mtu < C703_L2CAP_MTU_MIN) {
                *error_type = OPT_MTU;
                return CFG_UNACCEPTABLE;
            }
        } else if (k == OPT_FLUSH && size == 2) {
            /* The declared flush timeout is informational for this endpoint. */
        } else if (k == OPT_RFC && size == 9) {
            if (p[2] != 0) {
                *error_type = OPT_RFC;
                return CFG_UNACCEPTABLE;
            }
        } else if (!(p[0] & 0x80u)) {
            *error_type = p[0];
            return CFG_UNKNOWN;
        }
        size_t delta = 2u + size;
        p += delta;
        n -= delta;
    }
    return CFG_SUCCESS;
}

static int configure_peer(c703_l2cap *c, uint8_t id, const uint8_t *p, size_t n) {
    if (n < 4 || le(p) != c->local_cid || (c->state != C703_L2CAP_CONFIGURING &&
        c->state != C703_L2CAP_OPEN)) return 0;
    uint16_t flags = le(p + 2);
    if (flags > 1) return C703_INVALID;
    uint8_t response[17] = {0};
    put(response, c->peer_cid);
    put(response + 2, flags);
    uint8_t invalid = 0;
    unsigned result = c->state == C703_L2CAP_OPEN || c->inbound_configured ? CFG_REJECTED :
        parse_options(p + 4, n - 4u, &c->proposed_tx_mtu, &c->option_mask[0], &invalid);
    size_t response_size = 6;
    if (result == CFG_UNKNOWN) {
        response[6] = invalid;
        response[7] = 0;
        response_size = 8;
    } else if (result == CFG_UNACCEPTABLE && invalid == OPT_MTU) {
        response[6] = OPT_MTU;
        response[7] = 2;
        put(response + 8, C703_L2CAP_MTU_MIN);
        response_size = 10;
    } else if (result == CFG_UNACCEPTABLE) {
        response[6] = OPT_RFC;
        response[7] = 9;
        response_size = 17;
    } else if (result == CFG_SUCCESS && !flags && c->proposed_tx_mtu > C703_L2CAP_MTU_MAX) {
        c->proposed_tx_mtu = C703_L2CAP_MTU_MAX;
        response[6] = OPT_MTU;
        response[7] = 2;
        put(response + 8, c->proposed_tx_mtu);
        response_size = 10;
    }
    put(response + 4, result);
    int rc = signal(c, CONFIG_RSP, id, response, response_size);
    if (rc) return rc;
    if (result) {
        c->proposed_tx_mtu = DEFAULT_MTU;
        c->option_mask[0] = 0;
    } else if (!flags) {
        c->tx_mtu = c->proposed_tx_mtu;
        c->inbound_configured = true;
        maybe_open(c);
    }
    return 0;
}

static int configuration_result(c703_l2cap *c, uint8_t id, const uint8_t *p, size_t n) {
    if (c->state != C703_L2CAP_CONFIGURING || id != c->expected_id || c->outbound_configured) return 0;
    if (n < 6 || le(p) != c->local_cid || le(p + 2) > 1) return C703_INVALID;
    uint16_t result = le(p + 4);
    if (result == CFG_PENDING) return 0;
    uint8_t invalid = 0;
    if (parse_options(p + 6, n - 6u, &c->proposed_rx_mtu, &c->option_mask[1], &invalid) != CFG_SUCCESS)
        return C703_L2CAP_REFUSED;
    if (result == CFG_UNACCEPTABLE && !c->adjusted &&
        c->proposed_rx_mtu < c->requested_mtu && !le(p + 2)) {
        c->adjusted = true;
        c->requested_mtu = c->proposed_rx_mtu;
        c->option_mask[1] = 0;
        return configuration(c, true);
    }
    if (result || c->proposed_rx_mtu > c->requested_mtu) return C703_L2CAP_REFUSED;
    if (le(p + 2)) return configuration(c, false);
    c->rx_mtu = c->proposed_rx_mtu;
    c->outbound_configured = true;
    maybe_open(c);
    return 0;
}

static int command(c703_l2cap *c, uint8_t code, uint8_t id, const uint8_t *p, size_t n) {
    const uint8_t reject_unknown[] = {0, 0};
    switch (code) {
    case CONNECT_RSP: return connection_result(c, id, p, n);
    case CONFIG_REQ: return configure_peer(c, id, p, n);
    case CONFIG_RSP: return configuration_result(c, id, p, n);
    case DISCONNECT_REQ:
        if (n != 4) return C703_INVALID;
        if (!c->local_cid || le(p) != c->local_cid) {
            uint8_t body[] = {2, 0, p[0], p[1], p[2], p[3]};
            return signal(c, REJECT, id, body, sizeof(body));
        }
        if (le(p + 2) != c->peer_cid) return 0;
        {
            int rc = signal(c, DISCONNECT_RSP, id, p, n);
            if (!rc) idle(c);
            return rc;
        }
    case DISCONNECT_RSP:
        if (c->state == C703_L2CAP_CLOSING && id == c->expected_id) {
            if (n != 4 || le(p) != c->peer_cid || le(p + 2) != c->local_cid) return C703_INVALID;
            idle(c);
        }
        return 0;
    case REJECT:
        if (!c->expected_id || id != c->expected_id) return 0;
        trace("L2CAP request rejected %u", n >= 2 ? (unsigned)le(p) : 255u);
        return C703_L2CAP_REFUSED;
    case ECHO_RSP: case INFO_RSP:
        return 0;
    case ECHO_REQ:
        return signal(c, ECHO_RSP, id, p, n);
    case INFO_REQ:
        if (n != 2) return C703_INVALID;
        {
            uint8_t body[12] = {p[0], p[1], 0, 0, 0};
            uint16_t selector = le(p);
            if (selector == 2) {
                body[4] = 0x80; /* Fixed channel query supported. */
                return signal(c, INFO_RSP, id, body, 8);
            }
            if (selector == 3) {
                body[4] = 2; /* BR/EDR signaling CID. */
                return signal(c, INFO_RSP, id, body, sizeof(body));
            }
            body[2] = 1;
            return signal(c, INFO_RSP, id, body, 4);
        }
    case CONNECT_REQ:
        if (n != 4) return C703_INVALID;
        {
            const uint8_t refused[] = {0, 0, p[2], p[3], 2, 0, 0, 0};
            trace("L2CAP phone wants channel %u, refused", (unsigned)le(p));
            return signal(c, CONNECT_RSP, id, refused, sizeof(refused));
        }
    default:
        return signal(c, REJECT, id, reject_unknown, sizeof(reject_unknown));
    }
}

int c703_l2cap_feed(c703_l2cap *c, const uint8_t *p, size_t n, uint64_t now) {
    int rc = clock_at(c, now);
    if (rc) return rc;
    if (!p || n < 4 || le(p) != n - 4u) return fail(c, C703_INVALID);
    uint16_t cid = le(p + 2);
    p += 4;
    n -= 4;
    if (cid != SIGNAL_CID) {
        if (c->state != C703_L2CAP_OPEN || cid != c->local_cid) return 0;
        if (n > c->rx_mtu) return fail(c, C703_INVALID);
        rc = c->receive(c->ctx, p, n);
        return rc ? fail(c, rc) : 0;
    }
    if (!n || n > SIGNAL_MAX) return fail(c, C703_INVALID);
    while (n) {
        if (n < 4 || !p[1] || le(p + 2) > n - 4u) return fail(c, C703_INVALID);
        size_t size = le(p + 2);
        rc = command(c, p[0], p[1], p + 4, size);
        if (rc) return fail(c, rc);
        p += 4u + size;
        n -= 4u + size;
    }
    return 0;
}

int c703_l2cap_tick(c703_l2cap *c, uint64_t now) {
    return clock_at(c, now);
}

int c703_l2cap_send(void *ctx, const uint8_t *p, size_t n) {
    c703_l2cap *c = ctx;
    if (!c || c->state != C703_L2CAP_OPEN || !p || !n || n > c->tx_mtu ||
        n > C703_L2CAP_MTU_MAX) return C703_INVALID;
    uint8_t pdu[C703_L2CAP_MTU_MAX + 4u];
    put(pdu, n);
    put(pdu + 2, c->peer_cid);
    memcpy(pdu + 4, p, n);
    int rc = c->write(c->ctx, pdu, n + 4u);
    return rc ? fail(c, rc) : 0;
}

int c703_l2cap_disconnect(c703_l2cap *c, uint64_t now) {
    int rc = clock_at(c, now);
    if (rc) return rc;
    if (c->state == C703_L2CAP_IDLE || c->state == C703_L2CAP_CLOSING) return 0;
    if (!c->peer_cid) return fail(c, C703_LINK_STOPPED);
    uint8_t body[4];
    put(body, c->peer_cid);
    put(body + 2, c->local_cid);
    c->state = C703_L2CAP_CLOSING;
    c->deadline = now + TIMEOUT_MS;
    rc = request(c, DISCONNECT_REQ, body, sizeof(body));
    return rc ? fail(c, rc) : 0;
}
