/* SPDX-License-Identifier: GPL-3.0-only */
#include "c703_services.h"
#include "c703_rfcomm.h"
#include "c703_sdp.h"
#include "c703_trace.h"
#include <string.h>

const uint8_t c703_uuid_iap2[16] = {0,0,0,0,0xde,0xca,0xfa,0xde,0xde,0xca,0xde,0xaf,0xde,0xca,0xca,0xff};
const uint8_t c703_uuid_carplay[16] = {0xec,0x88,0x43,0x48,0xcd,0x41,0x40,0xa2,0x97,0x27,0x57,0x5d,0x50,0xbf,0x1f,0xd3};

enum {
    SIGNAL_CID = 1, SERVICES_CID = 0x0050, DEFAULT_MTU = 672, CONFIG_ID = 0xf1,
    REJECT = 1, CONNECT_REQ, CONNECT_RSP, CONFIG_REQ, CONFIG_RSP, DISCONNECT_REQ,
    DISCONNECT_RSP, ECHO_REQ, ECHO_RSP, INFO_REQ, INFO_RSP,
    ERROR_RESPONSE = 1, SEARCH = 2, ATTRIBUTES = 4, SEARCH_ATTRIBUTES = 6,
    BAD_HANDLE = 2, BAD_SYNTAX = 3, BAD_CONTINUATION = 5,
    RECORDS = 2, ANSWER_MAX = 400,
};

static uint16_t le(const uint8_t *b) { return (uint16_t)(b[0] | ((unsigned)b[1] << 8)); }
static uint16_t be(const uint8_t *b) { return (uint16_t)(((unsigned)b[0] << 8) | b[1]); }
static void put(uint8_t *b, size_t n) { b[0] = (uint8_t)n; b[1] = (uint8_t)(n >> 8); }
static void put_be(uint8_t *b, size_t n) { b[0] = (uint8_t)(n >> 8); b[1] = (uint8_t)n; }

/* ---- what the dash is ---- */

#define IAP2 0,0,0,0,0xde,0xca,0xfa,0xde,0xde,0xca,0xde,0xaf,0xde,0xca,0xca,0xff
#define CARPLAY 0xec,0x88,0x43,0x48,0xcd,0x41,0x40,0xa2,0x97,0x27,0x57,0x5d,0x50,0xbf,0x1f,0xd3
#define PUBLIC 0x35,3, 0x19,0x10,0x02
/* Each attribute with its number, in order. Lengths fit one byte. */
static const uint8_t iap2_handle[] = {0x0a, 0,1,0,1}, iap2_class[] = {0x35,17, 0x1c, IAP2};
static const uint8_t iap2_protocols[] = {0x35,12, 0x35,3, 0x19,1,0, 0x35,5, 0x19,0,3, 0x08,1};
static const uint8_t iap2_name[] = {0x25,13, 'W','i','r','e','l','e','s','s',' ','i','A','P','2'};
static const uint8_t carplay_handle[] = {0x0a, 0,1,0,2}, carplay_class[] = {0x35,17, 0x1c, CARPLAY};
static const uint8_t carplay_name[] = {0x25,7, 'C','a','r','P','l','a','y'};
static const uint8_t public_group[] = {PUBLIC};
struct attribute { uint16_t id; const uint8_t *value; uint8_t size; };
#define A(id, v) {id, v, sizeof(v)}
static const struct attribute records[RECORDS][5] = {
    {A(0, iap2_handle), A(1, iap2_class), A(4, iap2_protocols), A(5, public_group), A(0x100, iap2_name)},
    {A(0, carplay_handle), A(1, carplay_class), A(5, public_group), A(0x100, carplay_name)},
};
/* The short UUIDs in each. */
static const uint16_t shorts[RECORDS][4] = {{0x0100, 0x0003, 0x1002}, {0x1002}};

static bool has(unsigned r, const uint8_t *uuid, size_t n) {
    static const uint8_t base[] = {0,0,0x10,0,0x80,0,0,0x80,0x5f,0x9b,0x34,0xfb};
    if (n == 16 && !memcmp(uuid, r ? c703_uuid_carplay : c703_uuid_iap2, 16)) return true;
    if (n == 16 && memcmp(uuid + 4, base, sizeof(base))) return false;
    if (n != 2 && (uuid[0] || uuid[1])) return false;
    const uint16_t id = be(n == 2 ? uuid : uuid + 2);
    for (unsigned i = 0; i < 4 && id; ++i) if (shorts[r][i] == id) return true;
    return false;
}

/* ---- requests ---- */

struct in { const uint8_t *p; size_t n; };

static bool take(struct in *in, void *to, size_t n) {
    if (in->n < n) return false;
    memcpy(to, in->p, n);
    in->p += n;
    in->n -= n;
    return true;
}

/* A data element sequence: its inside in *list. */
static bool sequence(struct in *in, struct in *list) {
    uint8_t kind, size[2];
    if (!take(in, &kind, 1) || (kind != 0x35 && kind != 0x36) || !take(in, size, kind - 0x34u)) return false;
    const size_t n = kind == 0x35 ? size[0] : be(size);
    if (n > in->n) return false;
    *list = (struct in){in->p, n};
    in->p += n;
    in->n -= n;
    return true;
}

/* Which records have every UUID of the pattern. */
static bool pattern(struct in *in, unsigned *found) {
    struct in list;
    if (!sequence(in, &list) || !list.n) return false;
    *found = (1u << RECORDS) - 1u;
    while (list.n) {
        uint8_t kind, uuid[16];
        if (!take(&list, &kind, 1) || kind < 0x19 || kind == 0x1b || kind > 0x1c) return false;
        const size_t n = kind == 0x19 ? 2 : kind == 0x1a ? 4 : 16;
        if (!take(&list, uuid, n)) return false;
        for (unsigned r = 0; r < RECORDS; ++r) if (!has(r, uuid, n)) *found &= ~(1u << r);
    }
    return true;
}

/* One record as the sequence of its attributes that are wanted. */
static bool wanted(struct in list, uint16_t id, bool *yes) {
    *yes = false;
    while (list.n) {
        uint8_t kind, v[4];
        if (!take(&list, &kind, 1) || (kind != 0x09 && kind != 0x0a) || !take(&list, v, kind == 0x09 ? 2 : 4)) return false;
        if (id >= be(v) && id <= (kind == 0x09 ? be(v) : be(v + 2))) *yes = true;
    }
    return true;
}

static bool record(unsigned r, struct in ids, uint8_t *out, size_t *used) {
    uint8_t *const head = out + *used;
    size_t n = 0;
    for (unsigned i = 0; i < 5 && records[r][i].value; ++i) {
        const struct attribute *a = &records[r][i];
        bool yes;
        if (!wanted(ids, a->id, &yes)) return false;
        if (!yes) continue;
        head[3 + n] = 0x09;
        put_be(head + 4 + n, a->id);
        memcpy(head + 6 + n, a->value, a->size);
        n += 3u + a->size;
    }
    head[0] = 0x36;
    put_be(head + 1, n);
    *used += n + 3u;
    return true;
}
_Static_assert(ANSWER_MAX >= RECORDS * (3 + 5 * 3) + 5 + 19 + 14 + 5 + 15 + 5 + 19 + 5 + 9 + 3, "the whole list fits");

static int say(c703_services *s, uint8_t code, const uint8_t *id, const uint8_t *body, size_t n) {
    uint8_t pdu[4 + 5 + 2 + ANSWER_MAX + 3];
    put(pdu, n + 5u);
    put(pdu + 2, s->peer_cid);
    pdu[4] = code;
    memcpy(pdu + 5, id, 2);
    put_be(pdu + 7, n);
    memcpy(pdu + 9, body, n);
    return s->write(s->context, pdu, n + 9u);
}

static int answer(c703_services *s, const uint8_t *p, size_t n) {
    uint8_t out[ANSWER_MAX], body[2 + ANSWER_MAX + 3], size[2], next[1 + 16];
    size_t whole = 0;
    unsigned found = 0, error = BAD_SYNTAX;
    if (n < 5 || be(p + 3) != n - 5u) return 0;
    const uint8_t code = p[0], *const id = p + 1;
    struct in in = {p + 5, n - 5}, ids = {0};
    if (code == SEARCH || code == SEARCH_ATTRIBUTES) {
        if (!pattern(&in, &found) || !take(&in, size, 2)) goto wrong;
    } else if (code == ATTRIBUTES) {
        uint8_t handle[4];
        if (!take(&in, handle, 4) || !take(&in, size, 2)) goto wrong;
        for (unsigned r = 0; r < RECORDS; ++r) if (!memcmp(records[r][0].value + 1, handle, 4)) found = 1u << r;
        error = BAD_HANDLE;
        if (!found) goto wrong;
        error = BAD_SYNTAX;
    } else goto wrong;
    if (code != SEARCH && (!sequence(&in, &ids) || be(size) < 7)) goto wrong;
    if (!take(&in, next, 1) || next[0] != in.n || next[0] > 16) goto wrong;
    memcpy(next + 1, in.p, in.n);

    if (code == SEARCH) {       /* few enough for one answer */
        unsigned count = 0;
        for (unsigned r = 0; r < RECORDS && count < be(size); ++r)
            if (found >> r & 1) memcpy(body + 4 + 4 * count++, records[r][0].value + 1, 4);
        put_be(body, count);
        put_be(body + 2, count);
        body[4 + 4 * count] = 0;
        return say(s, SEARCH + 1, id, body, 5u + 4u * count);
    }
    if (code == SEARCH_ATTRIBUTES) whole = 3;
    for (unsigned r = 0; r < RECORDS; ++r)
        if (found >> r & 1 && !record(r, ids, out, &whole)) goto wrong;
    if (code == SEARCH_ATTRIBUTES) {
        out[0] = 0x36;
        put_be(out + 1, whole - 3);
    }
    /* What does not fit is asked for again with the place where this answer ended. */
    size_t at = 0, most = s->tx_mtu - 10u;
    error = BAD_CONTINUATION;
    if (next[0] && (next[0] != 2 || (at = be(next + 1)) >= whole)) goto wrong;
    if (most > be(size)) most = be(size);
    if (most > whole - at) most = whole - at;
    put_be(body, most);
    memcpy(body + 2, out + at, most);
    at += most;
    body[2 + most] = at < whole ? 2 : 0;
    put_be(body + 3 + most, at);
    return say(s, code + 1, id, body, most + (at < whole ? 5u : 3u));
wrong:
    put_be(body, error);
    return say(s, ERROR_RESPONSE, id, body, 2);
}

/* ---- the channel ---- */

static int signal(c703_services *s, uint8_t code, uint8_t id, const uint8_t *body, size_t n) {
    uint8_t pdu[8 + 48];
    if (n > 48) return C703_INVALID;
    put(pdu, n + 4u);
    put(pdu + 2, SIGNAL_CID);
    pdu[4] = code;
    pdu[5] = id;
    put(pdu + 6, n);
    if (n) memcpy(pdu + 8, body, n);
    return s->write(s->context, pdu, n + 8u);
}

static int configure(c703_services *s, uint8_t id, const uint8_t *p, size_t n) {
    uint8_t reply[8] = {0};
    uint16_t mtu = s->tx_mtu;
    put(reply, s->peer_cid);
    memcpy(reply + 2, p + 2, 2);
    const bool more = le(p + 2) & 1;
    for (p += 4, n -= 4; n; ) {
        if (n < 2 || p[1] > n - 2u) { reply[4] = 2; break; }
        const uint8_t kind = p[0] & 0x7f;
        if (kind == 1 && p[1] == 2 && le(p + 2) >= C703_L2CAP_MTU_MIN) mtu = le(p + 2);
        else if (kind != 2 && !(kind == 4 && p[1] == 9 && !p[2]) && !(p[0] & 0x80)) { reply[4] = kind == 4 ? 1 : 3; break; }
        n -= 2u + p[1];
        p += 2u + p[1];
    }
    if (!reply[4]) {
        s->tx_mtu = mtu;
        if (!more) s->theirs = true;
    } else if (reply[4] == 1) {       /* Basic Mode only */
        uint8_t basic[17] = {0};
        memcpy(basic, reply, 6);
        basic[6] = 4;
        basic[7] = 9;
        return signal(s, CONFIG_RSP, id, basic, sizeof(basic));
    }
    reply[6] = p && reply[4] == 3 ? p[0] : 0;
    return signal(s, CONFIG_RSP, id, reply, reply[4] == 3 ? 8 : 6);
}

void c703_services_init(c703_services *s, c703_link_write_fn write, void *context) {
    *s = (c703_services){.write = write, .context = context, .tx_mtu = DEFAULT_MTU};
}

int c703_services_feed(c703_services *s, const uint8_t *p, size_t n, bool alone) {
    if (n < 4 || le(p) != n - 4u) return C703_INVALID;
    const uint16_t cid = le(p + 2);
    p += 4;
    n -= 4;
    if (cid == SERVICES_CID) {
        const int rc = s->open && s->theirs && s->ours ? answer(s, p, n) : 0;
        return rc ? rc : 1;
    }
    if (cid != SIGNAL_CID) return 0;
    int mine = 0;
    while (n >= 4 && le(p + 2) <= n - 4u) {
        const uint8_t code = p[0], id = p[1];
        const uint8_t *b = p + 4;
        const size_t size = le(p + 2);
        const bool here = size >= 4 && s->open && le(b) == SERVICES_CID;
        int rc = 0;
        bool taken = true;
        if (code == CONNECT_REQ && size == 4 && le(b) == C703_SDP_PSM && !s->open) {
            uint8_t yes[8] = {0};
            c703_services_init(s, s->write, s->context);
            s->open = true;
            s->peer_cid = le(b + 2);
            put(yes, SERVICES_CID);
            memcpy(yes + 2, b + 2, 2);
            rc = signal(s, CONNECT_RSP, id, yes, sizeof(yes));
            uint8_t ask[4] = {0};
            put(ask, s->peer_cid);
            if (!rc) rc = signal(s, CONFIG_REQ, CONFIG_ID, ask, sizeof(ask));
            trace("SDP the phone asks what the dash is");
        } else if (code == CONFIG_REQ && here) rc = configure(s, id, b, size);
        else if (code == CONFIG_RSP && here && size >= 6) s->ours = !le(b + 4);
        else if (code == DISCONNECT_REQ && here) {
            rc = signal(s, DISCONNECT_RSP, id, b, 4);
            s->open = false;
        } else if (!alone) taken = false;
        else if (code == INFO_REQ && size == 2) {
            uint8_t info[12] = {b[0], b[1]};
            const bool known = le(b) == 2 || le(b) == 3;
            info[2] = !known;
            info[4] = le(b) == 2 ? 0x80 : 2;
            rc = signal(s, INFO_RSP, id, info, !known ? 4 : le(b) == 2 ? 8 : 12);
        } else if (code == ECHO_REQ && size <= 44) rc = signal(s, ECHO_RSP, id, b, size);
        else if (code == CONNECT_REQ && size == 4) {      /* not before the two are paired: security block */
            const uint8_t no[8] = {0, 0, b[2], b[3], le(b) == C703_RFCOMM_PSM ? 3 : 2};
            rc = signal(s, CONNECT_RSP, id, no, sizeof(no));
        }
        if (rc) return rc;
        mine += taken;
        p += 4 + size;
        n -= 4 + size;
        if (!taken) break;
    }
    /* With more than one request in a PDU, and not all for here, the rest is not looked at: phones send one. */
    return mine || alone;
}
