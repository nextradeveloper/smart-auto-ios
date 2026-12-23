/* SPDX-License-Identifier: GPL-3.0-only */
#include "c703_sdp.h"
#include "c703_rfcomm.h"
#include <string.h>

enum {
    UINT_TYPE = 1, UUID_TYPE = 3, SEQUENCE_TYPE = 6, ALTERNATIVE_TYPE = 7,
    SEARCH_ATTRIBUTES = 6, ATTRIBUTES_RESPONSE = 7, ERROR_RESPONSE = 1,
    TIMEOUT_MS = 5000, MAX_PAGES = 16, MAX_CONTINUATION = 16, PDU_OVERHEAD = 8
};

struct range {
    const uint8_t *p;
    size_t n;
};

static uint16_t be16(const uint8_t *p) {
    return (uint16_t)(((unsigned)p[0] << 8) | p[1]);
}

static void put16(uint8_t *p, size_t n) {
    p[0] = (uint8_t)(n >> 8);
    p[1] = (uint8_t)n;
}

static uint32_t be32(const uint8_t *p) {
    return ((uint32_t)be16(p) << 16) | be16(p + 2);
}

/* Scope each decoded element to its parent's bounds. Parsing is iterative
 * and only descends into the fields defined by the SDP protocol. */
static bool element(struct range *parent, unsigned *type, struct range *child) {
    if (!parent->n) return false;
    uint8_t header = parent->p[0];
    unsigned kind = header >> 3, index = header & 7u;
    if ((!kind && index) || kind > 8) return false;
    size_t prefix = 1, size = kind ? (size_t)1u << index : 0;
    if (index >= 5) {
        size_t width = (size_t)1u << (index - 5u);
        prefix += width;
        if (parent->n < prefix) return false;
        if (width == 1) size = parent->p[1];
        else if (width == 2) size = be16(parent->p + 1);
        else size = be32(parent->p + 1);
    }
    if ((kind >= SEQUENCE_TYPE && index < 5) || size > parent->n - prefix) return false;
    *type = kind;
    *child = (struct range){parent->p + prefix, size};
    parent->p += prefix + size;
    parent->n -= prefix + size;
    return true;
}

static bool value(struct range *parent, unsigned expected, struct range *child) {
    unsigned type;
    return element(parent, &type, child) && type == expected;
}

static bool protocol(struct range uuid, uint16_t id) {
    static const uint8_t base_tail[] = {0,0,0x10,0,0x80,0,0,0x80,0x5f,0x9b,0x34,0xfb};
    if (uuid.n == 2) return be16(uuid.p) == id;
    if (uuid.n == 4 || uuid.n == 16)
        return be32(uuid.p) == id && (uuid.n == 4 || !memcmp(uuid.p + 4, base_tail, sizeof(base_tail)));
    return false;
}

static bool merge(uint8_t *channel, uint8_t candidate) {
    if (*channel && *channel != candidate) return false;
    *channel = candidate;
    return true;
}

static bool stack(struct range entries, uint8_t *channel) {
    bool l2cap = false, port_matches = false;
    while (entries.n) {
        struct range entry, uuid, param;
        if (!value(&entries, SEQUENCE_TYPE, &entry) || !value(&entry, UUID_TYPE, &uuid) ||
            (uuid.n != 2 && uuid.n != 4 && uuid.n != 16)) return false;
        if (protocol(uuid, 0x0100)) {
            if (l2cap) return false;
            l2cap = true;
            if (!entry.n) port_matches = true;
            else {
                if (!value(&entry, UINT_TYPE, &param) || (param.n != 1 && param.n != 2) || entry.n)
                    return false;
                port_matches = (param.n == 1 ? param.p[0] : be16(param.p)) == C703_RFCOMM_PSM;
            }
        } else if (protocol(uuid, 3)) {
            if (!l2cap || !value(&entry, UINT_TYPE, &param) || param.n != 1 ||
                !param.p[0] || param.p[0] > 30 || entry.n) return false;
            if (port_matches && !merge(channel, param.p[0])) return false;
        }
    }
    return true;
}

static bool descriptors(unsigned type, struct range list, uint8_t *channel) {
    if (type == SEQUENCE_TYPE) return stack(list, channel);
    if (type != ALTERNATIVE_TYPE) return false;
    while (list.n) {
        struct range alternative;
        if (!value(&list, SEQUENCE_TYPE, &alternative) || !stack(alternative, channel)) return false;
    }
    return true;
}

static int resolve(struct range all, uint8_t *channel) {
    struct range records;
    if (!value(&all, SEQUENCE_TYPE, &records) || all.n) return C703_INVALID;
    while (records.n) {
        struct range record;
        if (!value(&records, SEQUENCE_TYPE, &record)) return C703_INVALID;
        bool found = false;
        while (record.n) {
            unsigned type;
            struct range id, attr;
            if (!value(&record, UINT_TYPE, &id) || id.n != 2 ||
                !element(&record, &type, &attr)) return C703_INVALID;
            if (be16(id.p) != 4) continue;
            if (found || !descriptors(type, attr, channel)) return C703_INVALID;
            found = true;
        }
    }
    return *channel ? 0 : C703_SDP_NO_SERVICE;
}

void c703_sdp_reset(c703_sdp *s) {
    if (s) memset(s, 0, sizeof(*s));
}

static int fail(c703_sdp *s, int rc) {
    c703_sdp_reset(s);
    s->state = C703_SDP_FAILED;
    return rc;
}

static int request(c703_sdp *s, const uint8_t *continuation, uint8_t n) {
    static const uint8_t search[] = {
        0x35, 0x11, 0x1c, 0,0,0,0,0xde,0xca,0xfa,0xde,0xde,0xca,0xde,0xaf,0xde,0xca,0xca,0xfe
    };
    static const uint8_t attrs[] = {0x35, 3, 0x09, 0, 4};
    uint8_t wire[5 + sizeof(search) + 2 + sizeof(attrs) + 1 + MAX_CONTINUATION];
    size_t total = sizeof(wire) - MAX_CONTINUATION + n;
    wire[0] = SEARCH_ATTRIBUTES;
    put16(wire + 1, s->transaction);
    put16(wire + 3, total - 5);
    memcpy(wire + 5, search, sizeof(search));
    put16(wire + 5 + sizeof(search), s->page_limit);
    memcpy(wire + 7 + sizeof(search), attrs, sizeof(attrs));
    wire[total - n - 1] = n;
    if (n) memcpy(wire + total - n, continuation, n);
    int rc = s->send(s->context, wire, total);
    return rc ? fail(s, rc) : 0;
}

int c703_sdp_start(c703_sdp *s, uint16_t id, size_t mtu, c703_link_write_fn send,
                   void *context, uint64_t now) {
    if (!s || !send || mtu < 48 || now > UINT64_MAX - TIMEOUT_MS) return C703_INVALID;
    c703_sdp_reset(s);
    size_t data_limit = mtu - PDU_OVERHEAD - MAX_CONTINUATION;
    if (data_limit > 512) data_limit = 512;
    s->state = C703_SDP_PENDING;
    s->send = send;
    s->context = context;
    s->now = now;
    s->deadline = now + TIMEOUT_MS;
    s->transaction = id;
    s->page_limit = (uint16_t)data_limit;
    s->remaining = MAX_PAGES;
    return request(s, NULL, 0);
}

int c703_sdp_tick(c703_sdp *s, uint64_t now) {
    if (!s || s->state != C703_SDP_PENDING) return C703_LINK_STOPPED;
    if (now < s->now) return fail(s, C703_INVALID);
    if (now >= s->deadline) return fail(s, C703_SDP_TIMEOUT);
    s->now = now;
    return 0;
}

int c703_sdp_feed(c703_sdp *s, const uint8_t *p, size_t n, uint64_t now) {
    int rc = c703_sdp_tick(s, now);
    if (rc) return rc;
    if (!p || n < 5) return fail(s, C703_INVALID);
    if (be16(p + 1) != s->transaction) return 0;
    if (be16(p + 3) != n - 5) return fail(s, C703_INVALID);
    if (p[0] == ERROR_RESPONSE && n >= 7) return fail(s, C703_SDP_REMOTE_ERROR);
    if (p[0] != ATTRIBUTES_RESPONSE || n < PDU_OVERHEAD) return fail(s, C703_INVALID);
    uint16_t count = be16(p + 5);
    if (count < 2 || count > s->page_limit || count > n - PDU_OVERHEAD ||
        count > sizeof(s->attributes) - s->used) return fail(s, C703_INVALID);
    uint8_t next = p[7 + count];
    if (next > MAX_CONTINUATION || next != n - PDU_OVERHEAD - count) return fail(s, C703_INVALID);
    memcpy(s->attributes + s->used, p + 7, count);
    s->used += count;
    if (next) {
        if (--s->remaining == 0) return fail(s, C703_NO_SPACE);
        ++s->transaction;
        return request(s, p + PDU_OVERHEAD + count, next);
    }
    uint8_t channel = 0;
    rc = resolve((struct range){s->attributes, s->used}, &channel);
    if (rc) return fail(s, rc);
    c703_sdp_reset(s);
    s->state = C703_SDP_RESOLVED;
    s->channel = channel;
    return 0;
}
