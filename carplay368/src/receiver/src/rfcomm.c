/* SPDX-License-Identifier: GPL-3.0-only */
#include "c703_rfcomm.h"
#include <string.h>

enum {
    SABM = 0x2f, UA = 0x63, DISC = 0x43, DM = 0x0f, UIH = 0xef, PF = 0x10,
    PN = 0x80, MSC = 0xe0, TEST = 0x20, NSC = 0x10,
    CREDITS = 7, TIMEOUT_MS = 5000, MODEM_STATUS = 0x8d
};

static uint8_t checksum(const uint8_t *p, size_t n) {
    uint8_t crc = 0xff;
    while (n--) {
        crc ^= *p++;
        for (unsigned bit = 0; bit < 8; ++bit)
            crc = (uint8_t)((crc >> 1) ^ ((crc & 1u) ? 0xe0u : 0u));
    }
    return (uint8_t)(0xffu - crc);
}

static uint8_t address(uint8_t channel, bool command) {
    return (uint8_t)((unsigned)channel * 4u + (command ? 3u : 1u));
}

static int packet(c703_rfcomm *r, uint8_t channel, bool command, uint8_t kind,
                  int credits, const uint8_t *data, size_t size) {
    uint8_t sdu[C703_RFCOMM_FRAME_MAX + 6u];
    sdu[0] = address(channel, command);
    sdu[1] = kind;
    size_t at = 3;
    sdu[2] = (uint8_t)((size << 1) | (size <= 127 ? 1u : 0u));
    if (size > 127) sdu[at++] = (uint8_t)(size >> 7);
    if (credits >= 0) sdu[at++] = (uint8_t)credits;
    if (size > sizeof(sdu) - at - 1u || at + size + 1u > r->sdu_mtu) return C703_INVALID;
    if (size) memcpy(sdu + at, data, size);
    at += size;
    sdu[at++] = checksum(sdu, (kind & ~PF) == UIH ? 2u : 3u);
    return r->send_sdu(r->context, sdu, at);
}

static int mcc(c703_rfcomm *r, uint8_t type, bool command, const uint8_t *data, size_t n) {
    uint8_t body[129];
    body[0] = (uint8_t)(type | (command ? 3u : 1u));
    body[1] = (uint8_t)((n << 1) | 1u);
    memcpy(body + 2, data, n);
    return packet(r, 0, true, UIH, -1, body, n + 2u);
}

void c703_rfcomm_reset(c703_rfcomm *r) {
    if (!r) return;
    volatile uint8_t *p = (void *)r;
    for (size_t n = 0; n < sizeof(*r); ++n) p[n] = 0;
}

static int stop(c703_rfcomm *r, int rc) {
    c703_rfcomm_reset(r);
    return rc;
}

static void wait_for(c703_rfcomm *r, c703_rfcomm_state state) {
    r->state = state;
    r->deadline = r->now + TIMEOUT_MS;
}

static int set_clock(c703_rfcomm *r, uint64_t now) {
    if (!r || r->state == C703_RFCOMM_CLOSED) return C703_LINK_STOPPED;
    if (now < r->now || now > UINT64_MAX - TIMEOUT_MS) return stop(r, C703_INVALID);
    if (r->deadline && now >= r->deadline) return stop(r, C703_RFCOMM_TIMEOUT);
    r->now = now;
    return 0;
}

int c703_rfcomm_start(c703_rfcomm *r, uint8_t channel, size_t l2cap_mtu,
                      c703_link_write_fn send, c703_rfcomm_receive_fn receive,
                      void *context, uint64_t now) {
    if (!r || !send || !receive || !channel || channel > 30 || l2cap_mtu < 48 ||
        now > UINT64_MAX - TIMEOUT_MS) return C703_INVALID;
    c703_rfcomm_reset(r);
    r->send_sdu = send;
    r->receive = receive;
    r->context = context;
    r->now = now;
    r->dlci = (uint8_t)(channel * 2u);
    size_t limit = C703_RFCOMM_FRAME_MAX + 6u;
    r->sdu_mtu = (uint16_t)(l2cap_mtu < limit ? l2cap_mtu : limit);
    r->mtu = (uint16_t)(r->sdu_mtu - 6u);
    wait_for(r, C703_RFCOMM_MUX);
    int rc = packet(r, 0, true, SABM | PF, -1, NULL, 0);
    return rc ? stop(r, rc) : 0;
}

int c703_rfcomm_enqueue(void *context, const uint8_t *bytes, size_t n) {
    c703_rfcomm *r = context;
    if (!r || r->state != C703_RFCOMM_OPEN || !bytes || !n) return C703_INVALID;
    if (n > C703_RFCOMM_QUEUE - r->queued) return C703_NO_SPACE;
    size_t end = (r->read_at + r->queued) % C703_RFCOMM_QUEUE;
    size_t head = C703_RFCOMM_QUEUE - end;
    if (head > n) head = n;
    memcpy(r->queue + end, bytes, head);
    memcpy(r->queue, bytes + head, n - head);
    r->queued += n;
    return 0;
}

static int flush(c703_rfcomm *r) {
    if (r->state != C703_RFCOMM_OPEN) return 0;
    if (r->rx_credits < 3) {
        int give = CREDITS - r->rx_credits;
        int rc = packet(r, r->dlci, true, UIH | PF, give, NULL, 0);
        if (rc) return rc;
        r->rx_credits = CREDITS;
    }
    /* Bound each dispatch even when a peer supplies many credits. */
    unsigned limit = 16;
    while (r->tx_credits && r->queued && limit--) {
        size_t n = r->queued < r->mtu ? r->queued : r->mtu;
        size_t until_wrap = C703_RFCOMM_QUEUE - r->read_at;
        if (n > until_wrap) n = until_wrap;
        int rc = packet(r, r->dlci, true, UIH, -1, r->queue + r->read_at, n);
        if (rc) return rc;
        r->queued -= n;
        --r->tx_credits;
        r->read_at = (r->read_at + n) % C703_RFCOMM_QUEUE;
    }
    if (!r->queued || r->tx_credits) r->deadline = 0;
    else if (!r->deadline) r->deadline = r->now + TIMEOUT_MS;
    return 0;
}

static int receive_mcc(c703_rfcomm *r, const uint8_t *p, size_t n) {
    if (n < 2 || !(p[0] & 1u) || !(p[1] & 1u) || (p[1] >> 1) != n - 2u)
        return C703_INVALID;
    uint8_t type = p[0], code = type & 0xfcu;
    bool command = (type & 2u) != 0;
    p += 2;
    n -= 2;
    if (code == PN && !command && r->state == C703_RFCOMM_PN) {
        if (n != 8 || p[0] != r->dlci || p[7] > CREDITS) return C703_INVALID;
        if (p[1] != 0xe0) return C703_RFCOMM_UNSUPPORTED;
        uint16_t peer_mtu = (uint16_t)(p[4] | ((unsigned)p[5] << 8));
        if (!peer_mtu || peer_mtu > r->mtu) return C703_INVALID;
        r->mtu = peer_mtu;
        r->tx_credits = p[7];
        wait_for(r, C703_RFCOMM_DLC);
        return packet(r, r->dlci, true, SABM | PF, -1, NULL, 0);
    }
    if (code == MSC && (r->state == C703_RFCOMM_MSC || r->state == C703_RFCOMM_OPEN)) {
        if ((n != 2 && n != 3) || (p[0] >> 2) != r->dlci || !(p[0] & 1u))
            return C703_INVALID;
        if (command) {
            int rc = mcc(r, MSC, false, p, n);
            if (rc) return rc;
            r->sent_msc_reply = true;
        } else {
            if (n != 2 || p[1] != MODEM_STATUS) return C703_INVALID;
            r->got_msc_reply = true;
        }
        if (r->sent_msc_reply && r->got_msc_reply && r->state == C703_RFCOMM_MSC) {
            r->state = C703_RFCOMM_OPEN;
            r->deadline = 0;
        }
        return 0;
    }
    if (!command) return 0;
    if (code == TEST) return mcc(r, TEST, false, p, n);
    return mcc(r, NSC, false, &type, 1);
}

static int receive_control(c703_rfcomm *r, uint8_t addr, uint8_t kind, size_t n) {
    uint8_t dlci = addr >> 2;
    if (n || (kind & ~PF) == kind) return C703_INVALID;
    switch (kind & ~PF) {
    case UA:
        if (addr != address(dlci, true)) return C703_INVALID;
        if (!dlci && r->state == C703_RFCOMM_MUX) {
            uint8_t offer[] = {r->dlci, 0xf0, 7, 0, (uint8_t)r->mtu,
                               (uint8_t)(r->mtu >> 8), 0, CREDITS};
            r->rx_credits = CREDITS;
            wait_for(r, C703_RFCOMM_PN);
            return mcc(r, PN, true, offer, sizeof(offer));
        }
        if (dlci == r->dlci && r->state == C703_RFCOMM_DLC) {
            const uint8_t signal[] = {address(dlci, true), MODEM_STATUS};
            wait_for(r, C703_RFCOMM_MSC);
            return mcc(r, MSC, true, signal, sizeof(signal));
        }
        if (dlci == r->dlci && r->state == C703_RFCOMM_DISC) {
            wait_for(r, C703_RFCOMM_MUX_DISC);
            return packet(r, 0, true, DISC | PF, -1, NULL, 0);
        }
        if (!dlci && r->state == C703_RFCOMM_MUX_DISC) return stop(r, 0);
        return 0;
    case DISC:
        if (addr != address(dlci, false)) return C703_INVALID;
        if (dlci && dlci != r->dlci) return packet(r, dlci, false, DM | PF, -1, NULL, 0);
        {
            int rc = packet(r, dlci, false, UA | PF, -1, NULL, 0);
            if (rc || !dlci) return stop(r, rc);
        }
        wait_for(r, C703_RFCOMM_MUX_DISC);
        return packet(r, 0, true, DISC | PF, -1, NULL, 0);
    case SABM:
        if (addr != address(dlci, false)) return C703_INVALID;
        return packet(r, dlci, false, DM | PF, -1, NULL, 0);
    case DM:
        if (addr != address(dlci, true)) return C703_INVALID;
        return dlci && dlci != r->dlci ? 0 : C703_LINK_STOPPED;
    default:
        return C703_INVALID;
    }
}

static int consume(c703_rfcomm *r, const uint8_t *p, size_t size) {
    if (!p || size < 4 || size > r->sdu_mtu || !(p[0] & 1u)) return C703_INVALID;
    uint8_t dlci = p[0] >> 2;
    bool data_frame = (p[1] & ~PF) == UIH;
    size_t at = 3, n = p[2] >> 1;
    if (!(p[2] & 1u)) {
        if (size < 5 || !data_frame) return C703_INVALID;
        n |= (size_t)p[at++] << 7;
        if (n <= 127) return C703_INVALID;
    }
    bool has_credit = data_frame && (p[1] & PF);
    if (size != at + n + (has_credit ? 2u : 1u) ||
        checksum(p, data_frame ? 2u : 3u) != p[size - 1u]) return C703_INVALID;
    if (!data_frame) return receive_control(r, p[0], p[1], n);
    if (p[0] != address(dlci, false)) return C703_INVALID;
    if (!dlci) {
        if (has_credit || r->state == C703_RFCOMM_MUX) return C703_INVALID;
        return receive_mcc(r, p + at, n);
    }
    if (dlci != r->dlci || r->state != C703_RFCOMM_OPEN || n > r->mtu) return C703_INVALID;
    if (has_credit) {
        if (r->tx_credits > UINT16_MAX - p[at]) return C703_INVALID;
        if (p[at]) r->deadline = 0;
        r->tx_credits = (uint16_t)(r->tx_credits + p[at++]);
    }
    if (!n) return 0;
    if (!r->rx_credits) return C703_INVALID;
    --r->rx_credits;
    return r->receive(r->context, p + at, n);
}

int c703_rfcomm_feed(c703_rfcomm *r, const uint8_t *p, size_t n, uint64_t now) {
    int rc = set_clock(r, now);
    if (rc) return rc;
    rc = consume(r, p, n);
    if (!rc) rc = flush(r);
    return rc ? stop(r, rc) : 0;
}

int c703_rfcomm_tick(c703_rfcomm *r, uint64_t now) {
    int rc = set_clock(r, now);
    if (rc) return rc;
    rc = flush(r);
    return rc ? stop(r, rc) : 0;
}

int c703_rfcomm_disconnect(c703_rfcomm *r, uint64_t now) {
    int rc = set_clock(r, now);
    if (rc) return rc;
    if (r->state == C703_RFCOMM_DISC || r->state == C703_RFCOMM_MUX_DISC) return 0;
    bool dlc_open = r->state == C703_RFCOMM_OPEN || r->state == C703_RFCOMM_MSC;
    wait_for(r, dlc_open ? C703_RFCOMM_DISC : C703_RFCOMM_MUX_DISC);
    rc = packet(r, dlc_open ? r->dlci : 0, true, DISC | PF, -1, NULL, 0);
    return rc ? stop(r, rc) : 0;
}

uint64_t c703_rfcomm_deadline(const c703_rfcomm *r) {
    if (!r || r->state == C703_RFCOMM_CLOSED) return UINT64_MAX;
    if (r->state == C703_RFCOMM_OPEN && r->queued && r->tx_credits) return r->now;
    return r->deadline ? r->deadline : UINT64_MAX;
}
