/* SPDX-License-Identifier: GPL-3.0-only
 * Wire format from DiPlay PairVerify.kt, ControlCipher.kt and CarPlayMediaEngine.kt.
 */
#include "c703_airplay.h"
#include <inttypes.h>
#include <sodium.h>
#include <stdio.h>
#include <string.h>

enum { ID = 1, PK = 3, SEALED = 5, STATE = 6, SIG = 10, TAG = 16 };
enum { PV_NEW, PV_CHALLENGE, PV_VERIFIED, PV_CONTROL, PV_CLOSED };
struct field { const uint8_t *p; unsigned size; };

/* This protocol subset never needs TLV8 continuation. A repeated field is
 * refused rather than authenticating a different message; one that is not
 * known is passed over, since a later iOS may say more. */
static int parse(const uint8_t *p, size_t size, struct field fields[11], unsigned allowed) {
    if (!p || size > C703_AP_PV_MAX) return C703_AP_INVALID;
    while (size) {
        if (size < 2 || p[1] > size - 2) return C703_AP_INVALID;
        if (p[0] <= 10 && (allowed & (1u << p[0]))) {
            if (fields[p[0]].p) return C703_AP_INVALID;
            fields[p[0]] = (struct field){p + 2, p[1]};
        }
        size_t step = (size_t)p[1] + 2;
        p += step;
        size -= step;
    }
    return 0;
}

static size_t put(uint8_t *out, uint8_t type, const uint8_t *p, size_t n) {
    out[0] = type;
    out[1] = (uint8_t)n;
    memcpy(out + 2, p, n);
    return n + 2;
}

static bool id_ok(const uint8_t *p, size_t n) {
    return p && n && n <= C703_AP_ID_MAX && !memchr(p, 0, n);
}

static int derive(const uint8_t shared[32], const char *salt, const char *info, uint8_t out[32]) {
    uint8_t prk[crypto_kdf_hkdf_sha512_KEYBYTES];
    int rc = crypto_kdf_hkdf_sha512_extract(prk, (const uint8_t *)salt, strlen(salt), shared, 32);
    if (!rc) rc = crypto_kdf_hkdf_sha512_expand(out, 32, info, strlen(info), prk);
    sodium_memzero(prk, sizeof(prk));
    return rc;
}

static const uint8_t nonce_m2[12] = {0, 0, 0, 0, 'P','V','-','M','s','g','0','2'};
static const uint8_t nonce_m3[12] = {0, 0, 0, 0, 'P','V','-','M','s','g','0','3'};

void c703_pv_close(struct c703_pv *p) {
    if (!p) return;
    sodium_memzero(p, sizeof(*p));
    p->state = PV_CLOSED;
}

bool c703_pv_control_ready(const struct c703_pv *p) {
    return p && p->state == PV_CONTROL;
}

static int pv_fail(struct c703_pv *p) {
    c703_pv_close(p);
    return C703_AP_DENIED;
}

int c703_pv_m1(struct c703_pv *p, const uint8_t *in, size_t n, const uint8_t *id,
                size_t id_n, const uint8_t sign_key[64], uint8_t *out, size_t cap, size_t *written) {
    if (written) *written = 0;
    if (!p || p->state != PV_NEW || !id_ok(id, id_n) || !sign_key || !out || !written ||
        sodium_init() < 0) return pv_fail(p);
    struct field f[11] = {0};
    if (parse(in, n, f, (1u << STATE) | (1u << PK)) || f[STATE].size != 1 ||
        f[STATE].p[0] != 1 || f[PK].size != 32) return pv_fail(p);
    const size_t sub_size = id_n + 68;
    if (cap < 3 + 34 + 2 + sub_size + TAG) return C703_AP_NO_SPACE;
    uint8_t ephemeral[32];
    randombytes_buf(ephemeral, sizeof(ephemeral));
    int rc = crypto_scalarmult_curve25519_base(p->local, ephemeral);
    if (!rc) rc = crypto_scalarmult_curve25519(p->shared, ephemeral, f[PK].p);
    sodium_memzero(ephemeral, sizeof(ephemeral));
    if (rc || derive(p->shared, "Pair-Verify-Encrypt-Salt", "Pair-Verify-Encrypt-Info", p->verify_key))
        return pv_fail(p);
    memcpy(p->peer, f[PK].p, 32);
    uint8_t transcript[64 + C703_AP_ID_MAX], sub[68 + C703_AP_ID_MAX], signature[64];
    memcpy(transcript, p->local, 32);
    memcpy(transcript + 32, id, id_n);
    memcpy(transcript + 32 + id_n, p->peer, 32);
    if (crypto_sign_detached(signature, NULL, transcript, 64 + id_n, sign_key)) return pv_fail(p);
    size_t sub_used = put(sub, ID, id, id_n);
    sub_used += put(sub + sub_used, SIG, signature, sizeof(signature));
    const uint8_t state = 2;
    size_t used = put(out, STATE, &state, 1);
    used += put(out + used, PK, p->local, 32);
    out[used] = SEALED;
    out[used + 1] = (uint8_t)(sub_used + TAG);
    if (crypto_aead_chacha20poly1305_ietf_encrypt(out + used + 2, NULL,
            sub, sub_used, NULL, 0, NULL, nonce_m2, p->verify_key)) return pv_fail(p);
    *written = used + 2 + sub_used + TAG;
    p->state = PV_CHALLENGE;
    return 0;
}

int c703_pv_m3(struct c703_pv *p, const uint8_t *in, size_t n, c703_pv_lookup lookup,
                void *context, uint8_t *out, size_t cap, size_t *written) {
    if (written) *written = 0;
    if (!p || p->state != PV_CHALLENGE || !lookup || !out || !written) return pv_fail(p);
    struct field f[11] = {0};
    uint8_t plain[256];                     /* a field is not longer */
    if (parse(in, n, f, (1u << STATE) | (1u << SEALED)) || f[STATE].size != 1 ||
        f[STATE].p[0] != 3 || f[SEALED].size <= TAG) return pv_fail(p);
    if (cap < 3) return C703_AP_NO_SPACE;
    unsigned long long plain_n = 0;
    if (crypto_aead_chacha20poly1305_ietf_decrypt(plain, &plain_n, NULL, f[SEALED].p,
            f[SEALED].size, NULL, 0, nonce_m3, p->verify_key)) return pv_fail(p);
    memset(f, 0, sizeof(f));
    bool accepted = false;
    uint8_t key[32] = {0};
    if (!parse(plain, (size_t)plain_n, f, (1u << ID) | (1u << SIG)) &&
        id_ok(f[ID].p, f[ID].size) && f[SIG].size == 64 &&
        lookup(context, f[ID].p, f[ID].size, key)) {
        uint8_t transcript[64 + C703_AP_ID_MAX];
        memcpy(transcript, p->peer, 32);
        memcpy(transcript + 32, f[ID].p, f[ID].size);
        memcpy(transcript + 32 + f[ID].size, p->local, 32);
        accepted = !crypto_sign_verify_detached(f[SIG].p, transcript, 64 + f[ID].size, key);
        sodium_memzero(transcript, sizeof(transcript));
    }
    sodium_memzero(plain, sizeof(plain));
    sodium_memzero(key, sizeof(key));
    if (!accepted) return pv_fail(p);
    sodium_memzero(p->verify_key, sizeof(p->verify_key));
    sodium_memzero(p->local, sizeof(p->local));
    sodium_memzero(p->peer, sizeof(p->peer));
    const uint8_t state = 4;
    *written = put(out, STATE, &state, 1);
    p->state = PV_VERIFIED;
    return 0;
}

int c703_pv_screen_key(const struct c703_pv *p, uint64_t id, uint8_t out[32]) {
    if (!out) return C703_AP_INVALID;
    sodium_memzero(out, 32);
    if (!p || p->state != PV_CONTROL) return C703_AP_DENIED;
    char salt[sizeof("DataStream-Salt") + 20];
    int n = snprintf(salt, sizeof(salt), "DataStream-Salt%" PRIu64, id);
    if (n < 0 || (size_t)n >= sizeof(salt)) return C703_AP_INVALID;
    return derive(p->shared, salt, "DataStream-Output-Encryption-Key", out)
               ? C703_AP_INVALID : 0;
}

void c703_control_close(struct c703_control *s) {
    if (s) sodium_memzero(s, sizeof(*s));
}

int c703_control_init(struct c703_control *s, struct c703_pv *p) {
    if (!s || !p || p->state != PV_VERIFIED) return C703_AP_DENIED;
    c703_control_close(s);
    if (derive(p->shared, "Control-Salt", "Control-Write-Encryption-Key", s->rx_key) ||
        derive(p->shared, "Control-Salt", "Control-Read-Encryption-Key", s->tx_key)) {
        c703_control_close(s);
        c703_pv_close(p);
        return C703_AP_INVALID;
    }
    s->live = true;
    p->state = PV_CONTROL;
    return 0;
}

int c703_events_init(struct c703_control *s, struct c703_pv *p) {
    if (!s || !c703_pv_control_ready(p) || p->events_started) return C703_AP_DENIED;
    c703_control_close(s);
    if (derive(p->shared, "Events-Salt", "Events-Read-Encryption-Key", s->rx_key) ||
        derive(p->shared, "Events-Salt", "Events-Write-Encryption-Key", s->tx_key)) {
        c703_control_close(s);
        return C703_AP_INVALID;
    }
    p->events_started = s->live = true;
    return 0;
}

int c703_datastream_init(struct c703_control *s, const struct c703_pv *p, uint64_t seed) {
    if (!s || !c703_pv_control_ready(p)) return C703_AP_DENIED;
    c703_control_close(s);
    int result = c703_pv_screen_key(p, seed, s->rx_key);
    s->live = result == 0;
    s->receive_only = true;
    return result;
}

static void counter_nonce(uint8_t out[12], uint64_t sequence) {
    memset(out, 0, 4);
    for (unsigned i = 0; i < 8; ++i) out[i + 4] = (uint8_t)(sequence >> (8u * i));
}

int c703_control_feed(struct c703_control *s, const uint8_t *in, size_t n,
                       c703_control_plain_fn receive, void *context) {
    if (!s || !s->live || (!in && n) || !receive) return C703_AP_INVALID;
    while (n) {
        if (s->used < 2) {
            size_t take = 2 - s->used;
            if (take > n) take = n;
            memcpy(s->record + s->used, in, take);
            in += take; n -= take; s->used += take;
            if (s->used < 2) continue;
        }
        size_t length = (size_t)s->record[0] | (size_t)s->record[1] << 8;
        if (length > C703_AP_CONTROL_MAX || s->rx_counter == UINT64_MAX) {
            c703_control_close(s);
            return C703_AP_INVALID;
        }
        size_t total = length + C703_AP_CONTROL_OVERHEAD;
        size_t take = total - s->used;
        if (take > n) take = n;
        memcpy(s->record + s->used, in, take);
        in += take; n -= take; s->used += take;
        if (s->used != total) continue;
        uint8_t nonce[12];
        counter_nonce(nonce, s->rx_counter);
        if (crypto_aead_chacha20poly1305_ietf_decrypt(s->record + 2, NULL, NULL,
                s->record + 2, length + TAG, s->record, 2, nonce, s->rx_key)) {
            c703_control_close(s);
            return C703_AP_DENIED;
        }
        ++s->rx_counter;
        if (length && receive(context, s->record + 2, length)) {
            c703_control_close(s);
            return C703_AP_SINK;
        }
        sodium_memzero(s->record, total);
        s->used = 0;
    }
    return 0;
}

int c703_control_seal(struct c703_control *s, const uint8_t *data, size_t n,
                       uint8_t *out, size_t cap, size_t *written) {
    if (written) *written = 0;
    if (!s || !s->live || s->receive_only || (!data && n) || n > C703_AP_CONTROL_MAX || !out || !written)
        return C703_AP_INVALID;
    if (s->tx_counter == UINT64_MAX) { c703_control_close(s); return C703_AP_INVALID; }
    if (cap < n + C703_AP_CONTROL_OVERHEAD) return C703_AP_NO_SPACE;
    out[0] = (uint8_t)n;
    out[1] = (uint8_t)(n >> 8);
    uint8_t nonce[12];
    counter_nonce(nonce, s->tx_counter);
    if (crypto_aead_chacha20poly1305_ietf_encrypt(out + 2, NULL, data, n,
            out, 2, NULL, nonce, s->tx_key)) {
        c703_control_close(s);
        return C703_AP_INVALID;
    }
    ++s->tx_counter;
    *written = n + C703_AP_CONTROL_OVERHEAD;
    return 0;
}
