/* SPDX-License-Identifier: GPL-3.0-only
 * DiPlay PairSetup.kt and Srp6a.kt wire semantics. OpenSSL BN and libsodium
 * are responsible for all cryptographic primitives.
 */
#include "c703_setup.h"
#include <openssl/bn.h>
#include <sodium.h>
#include <stdlib.h>
#include <string.h>

enum { ID=1, SALT=2, PK=3, PROOF=4, BOX=5, STATE=6, SIG=10, TAG=16, KEY=64, NBYTES=384 };
static const uint8_t user[] = "Pair-Setup";
static const uint8_t nonce5[12] = {0,0,0,0,'P','S','-','M','s','g','0','5'};
static const uint8_t nonce6[12] = {0,0,0,0,'P','S','-','M','s','g','0','6'};

struct c703_setup {
    unsigned stage;
    BIGNUM *v, *b;
    uint8_t salt[16], B[NBYTES], session[KEY];
    uint8_t controller[C703_AP_ID_MAX], controller_pk[32];
    size_t controller_n;
};

static void clear_srp(struct c703_setup *s) {
    BN_clear_free(s->v);
    BN_clear_free(s->b);
    s->v = s->b = NULL;
}

void c703_setup_free(struct c703_setup *s) {
    if (!s) return;
    clear_srp(s);
    sodium_memzero(s, sizeof(*s));
    free(s);
}

static int deny(struct c703_setup *s) {
    if (s) {
        clear_srp(s);
        sodium_memzero(s, sizeof(*s));
    }
    return C703_AP_DENIED;
}

static void update(crypto_hash_sha512_state *h, const uint8_t *p, size_t n) {
    (void)crypto_hash_sha512_update(h, p, n);
}

static int srp_start(struct c703_setup *s, const char *pin) {
    BN_CTX *ctx = BN_CTX_secure_new();
    if (!ctx) return -1;
    BN_CTX_start(ctx);
    BIGNUM *N = BN_CTX_get(ctx), *g = BN_CTX_get(ctx), *k = BN_CTX_get(ctx);
    BIGNUM *x = BN_CTX_get(ctx), *gb = BN_CTX_get(ctx), *public = BN_CTX_get(ctx);
    s->v = BN_secure_new();
    s->b = BN_secure_new();
    int rc = -1;
    uint8_t pad[2 * NBYTES], hash[KEY], secret[32];
    crypto_hash_sha512_state h;
    if (!public || !s->v || !s->b || !BN_get_rfc3526_prime_3072(N) || !BN_set_word(g, 5) ||
        BN_bn2binpad(N, pad, NBYTES) != NBYTES ||
        BN_bn2binpad(g, pad + NBYTES, NBYTES) != NBYTES) goto done;
    crypto_hash_sha512(hash, pad, sizeof(pad));
    if (!BN_bin2bn(hash, KEY, k)) goto done;
    randombytes_buf(s->salt, sizeof(s->salt));
    crypto_hash_sha512_init(&h);
    update(&h, user, sizeof(user) - 1);
    update(&h, (const uint8_t *)":", 1);
    update(&h, (const uint8_t *)pin, strlen(pin));
    crypto_hash_sha512_final(&h, hash);
    crypto_hash_sha512_init(&h);
    update(&h, s->salt, sizeof(s->salt));
    update(&h, hash, sizeof(hash));
    crypto_hash_sha512_final(&h, hash);
    randombytes_buf(secret, sizeof(secret));
    secret[0] |= 128u;
    if (!BN_bin2bn(hash, KEY, x) || !BN_bin2bn(secret, (int)sizeof(secret), s->b) ||
        !BN_mod_exp_mont_consttime(s->v, g, x, N, ctx, NULL) ||
        !BN_mod_exp_mont_consttime(gb, g, s->b, N, ctx, NULL) ||
        !BN_mod_mul(public, k, s->v, N, ctx) || !BN_mod_add(public, public, gb, N, ctx) ||
        BN_is_zero(public) ||
        BN_bn2binpad(public, s->B, NBYTES) != NBYTES) goto done;
    rc = 0;
done:
    sodium_memzero(&h, sizeof(h));
    sodium_memzero(hash, sizeof(hash));
    sodium_memzero(secret, sizeof(secret));
    BN_CTX_end(ctx);
    BN_CTX_free(ctx);
    return rc;
}

struct c703_setup *c703_setup_new(const char *pin) {
    if (!pin || sodium_init() < 0) return NULL;
    size_t n = 0, digits = 0;
    while (n <= 12 && pin[n]) {
        if (pin[n] >= '0' && pin[n] <= '9') ++digits;
        else if (pin[n] != '-') return NULL;
        ++n;
    }
    if (n > 12 || digits < 4) return NULL;
    struct c703_setup *s = calloc(1, sizeof(*s));
    if (!s) return NULL;
    if (srp_start(s, pin)) { c703_setup_free(s); return NULL; }
    s->stage = 1;
    return s;
}

static int srp_proof(struct c703_setup *s, const uint8_t *A, size_t an,
                     const uint8_t proof[KEY], uint8_t result[KEY]) {
    BN_CTX *ctx = BN_CTX_secure_new();
    if (!ctx) return -1;
    BN_CTX_start(ctx);
    BIGNUM *N = BN_CTX_get(ctx), *a = BN_CTX_get(ctx), *u = BN_CTX_get(ctx);
    BIGNUM *vU = BN_CTX_get(ctx), *product = BN_CTX_get(ctx), *shared = BN_CTX_get(ctx);
    int rc = -1;
    uint8_t pad[NBYTES], hash[KEY], xored[KEY], expected[KEY];
    crypto_hash_sha512_state h;
    if (!shared || !BN_get_rfc3526_prime_3072(N) || !BN_bin2bn(A, (int)an, a) ||
        BN_is_zero(a) || BN_cmp(a, N) >= 0 || BN_bn2binpad(a, pad, NBYTES) != NBYTES) goto done;
    crypto_hash_sha512_init(&h);
    update(&h, pad, sizeof(pad));
    update(&h, s->B, sizeof(s->B));
    crypto_hash_sha512_final(&h, hash);
    if (!BN_bin2bn(hash, KEY, u) || BN_is_zero(u) ||
        !BN_mod_exp_mont_consttime(vU, s->v, u, N, ctx, NULL) ||
        !BN_mod_mul(product, a, vU, N, ctx) ||
        !BN_mod_exp_mont_consttime(shared, product, s->b, N, ctx, NULL) || BN_is_zero(shared)) goto done;
    int n = BN_bn2bin(shared, pad);
    if (n < 1 || n > NBYTES) goto done;
    crypto_hash_sha512(s->session, pad, (unsigned long long)(unsigned)n);
    if (BN_bn2binpad(N, pad, NBYTES) != NBYTES) goto done;
    crypto_hash_sha512(xored, pad, sizeof(pad));
    const uint8_t g = 5;
    crypto_hash_sha512(hash, &g, 1);
    for (size_t i = 0; i < sizeof(hash); ++i) xored[i] ^= hash[i];
    if (BN_bn2binpad(a, pad, NBYTES) != NBYTES) goto done;
    crypto_hash_sha512(hash, user, sizeof(user) - 1);
    crypto_hash_sha512_init(&h);
    update(&h, xored, sizeof(xored));
    update(&h, hash, sizeof(hash));
    update(&h, s->salt, sizeof(s->salt));
    update(&h, pad, sizeof(pad));
    update(&h, s->B, sizeof(s->B));
    update(&h, s->session, sizeof(s->session));
    crypto_hash_sha512_final(&h, expected);
    if (sodium_memcmp(expected, proof, KEY)) goto done;
    crypto_hash_sha512_init(&h);
    update(&h, pad, sizeof(pad));
    update(&h, proof, KEY);
    update(&h, s->session, sizeof(s->session));
    crypto_hash_sha512_final(&h, result);
    rc = 0;
done:
    sodium_memzero(&h, sizeof(h));
    sodium_memzero(pad, sizeof(pad));
    sodium_memzero(hash, sizeof(hash));
    sodium_memzero(expected, sizeof(expected));
    BN_CTX_end(ctx);
    BN_CTX_free(ctx);
    clear_srp(s);
    return rc;
}

struct fields { uint8_t value[11][NBYTES]; size_t size[11]; };

/* The fields asked for. Others are passed over: a later iOS may say more. */
static bool tlv(struct fields *f, const uint8_t *p, size_t n, unsigned allowed) {
    if (!p || n > C703_SETUP_REQUEST_MAX) return false;
    unsigned last = 256, last_n = 0;
    while (n) {
        if (n < 2) return false;
        unsigned t = p[0], len = p[1];
        if (len > n - 2) return false;
        if (t <= 10 && (allowed & (1u << t))) {
            if (len > NBYTES - f->size[t] || (f->size[t] && (t != last || last_n != 255))) return false;
            memcpy(f->value[t] + f->size[t], p + 2, len);
            f->size[t] += len;
        }
        last = t; last_n = len; p += len + 2; n -= len + 2;
    }
    return true;
}

static size_t item(uint8_t *out, uint8_t tag, const uint8_t *p, size_t n) {
    size_t used = 0;
    while (n) {
        size_t len = n > 255 ? 255 : n;
        out[used] = tag;
        out[used + 1] = (uint8_t)len;
        memcpy(out + used + 2, p, len);
        used += len + 2; p += len; n -= len;
    }
    return used;
}

static int derive(const struct c703_setup *s, const char *salt, const char *info, uint8_t k[32]) {
    uint8_t prk[crypto_kdf_hkdf_sha512_KEYBYTES];
    int rc = crypto_kdf_hkdf_sha512_extract(prk, (const uint8_t *)salt, strlen(salt),
                                            s->session, sizeof(s->session));
    if (!rc) rc = crypto_kdf_hkdf_sha512_expand(k, 32, info, strlen(info), prk);
    sodium_memzero(prk, sizeof(prk));
    return rc;
}

static bool id_ok(const uint8_t *id, size_t n) {
    return id && n && n <= C703_AP_ID_MAX && !memchr(id, 0, n);
}

static int enroll(struct c703_setup *s, const struct fields *f, const uint8_t *id, size_t id_n,
                   const uint8_t signing_key[64], uint8_t *out, size_t *written) {
    uint8_t enc[32], data[64 + C703_AP_ID_MAX], plain[NBYTES];
    uint8_t pub[32], signature[64];
    unsigned long long n = 0;
    struct fields sub = {0};
    size_t body = 0;
    int rc = -1;
    if (!id_ok(id, id_n) || !signing_key || f->size[BOX] <= TAG ||
        derive(s, "Pair-Setup-Encrypt-Salt", "Pair-Setup-Encrypt-Info", enc) ||
        crypto_aead_chacha20poly1305_ietf_decrypt(plain, &n, NULL, f->value[BOX], f->size[BOX],
                                                 NULL, 0, nonce5, enc) ||
        !tlv(&sub, plain, (size_t)n, (1u << ID) | (1u << PK) | (1u << SIG)) ||
        !id_ok(sub.value[ID], sub.size[ID]) || sub.size[PK] != 32 || sub.size[SIG] != 64 ||
        derive(s, "Pair-Setup-Controller-Sign-Salt", "Pair-Setup-Controller-Sign-Info", data)) goto done;
    memcpy(data + 32, sub.value[ID], sub.size[ID]);
    memcpy(data + 32 + sub.size[ID], sub.value[PK], 32);
    if (crypto_sign_verify_detached(sub.value[SIG], data, 64 + sub.size[ID], sub.value[PK]) ||
        crypto_sign_ed25519_sk_to_pk(pub, signing_key) ||
        derive(s, "Pair-Setup-Accessory-Sign-Salt", "Pair-Setup-Accessory-Sign-Info", data)) goto done;
    memcpy(data + 32, id, id_n);
    memcpy(data + 32 + id_n, pub, 32);
    if (crypto_sign_detached(signature, NULL, data, 64 + id_n, signing_key)) goto done;
    body += item(plain + body, ID, id, id_n);
    body += item(plain + body, PK, pub, sizeof(pub));
    body += item(plain + body, SIG, signature, sizeof(signature));
    out[3] = BOX;
    out[4] = (uint8_t)(body + TAG);
    if (crypto_aead_chacha20poly1305_ietf_encrypt(out + 5, NULL, plain, body,
                                                 NULL, 0, NULL, nonce6, enc)) goto done;
    memcpy(s->controller, sub.value[ID], sub.size[ID]);
    s->controller_n = sub.size[ID];
    memcpy(s->controller_pk, sub.value[PK], 32);
    *written = 5 + body + TAG;
    rc = 0;
done:
    sodium_memzero(&sub, sizeof(sub));
    sodium_memzero(plain, sizeof(plain));
    sodium_memzero(data, sizeof(data));
    sodium_memzero(enc, sizeof(enc));
    sodium_memzero(s->session, sizeof(s->session));
    return rc;
}

int c703_setup_step(struct c703_setup *s, const uint8_t *in, size_t n,
                     const uint8_t *id, size_t id_n, const uint8_t signing_key[64],
                     uint8_t *out, size_t cap, size_t *written) {
    if (written) *written = 0;
    if (!s || !out || !written || !(s->stage == 1 || s->stage == 3 || s->stage == 5))
        return deny(s);
    if (cap < C703_SETUP_MAX) return C703_AP_NO_SPACE;
    struct fields f = {0};
    unsigned allowed = s->stage == 1 ? (1u << 0) : s->stage == 3 ? (1u << PK) | (1u << PROOF)
                                                                  : 1u << BOX;
    if (!tlv(&f, in, n, allowed | (1u << STATE)) ||
        f.size[STATE] != 1 || f.value[STATE][0] != s->stage) return deny(s);
    const uint8_t next = (uint8_t)(s->stage + 1);
    size_t use = item(out, STATE, &next, 1);
    if (next == 2) {
        if (f.size[0] && (f.size[0] != 1 || f.value[0][0] != 0)) return deny(s);
        use += item(out + use, PK, s->B, sizeof(s->B));
        use += item(out + use, SALT, s->salt, sizeof(s->salt));
    } else if (next == 4) {
        uint8_t proof[KEY];
        if (!f.size[PK] || f.size[PROOF] != KEY ||
            srp_proof(s, f.value[PK], f.size[PK], f.value[PROOF], proof)) return deny(s);
        use += item(out + use, PROOF, proof, sizeof(proof));
        sodium_memzero(proof, sizeof(proof));
    } else if (enroll(s, &f, id, id_n, signing_key, out, &use)) {
        return deny(s);
    }
    s->stage += 2;
    *written = use;
    return 0;
}

int c703_setup_commit(struct c703_setup *s, c703_setup_commit_fn save, void *ctx) {
    if (!s || s->stage != 7) return C703_AP_DENIED;
    if (!save) return deny(s);
    s->stage = 0;
    bool yes = save(ctx, s->controller, s->controller_n, s->controller_pk);
    sodium_memzero(s->controller, sizeof(s->controller));
    sodium_memzero(s->controller_pk, sizeof(s->controller_pk));
    s->controller_n = 0;
    return yes ? 0 : C703_AP_DENIED;
}
