/* SPDX-License-Identifier: GPL-3.0-only */
#include "c703_mfi_v3.h"
#include <openssl/cms.h>
#include <openssl/crypto.h>
#include <openssl/ec.h>
#include <openssl/evp.h>
#include <openssl/rand.h>
#include <string.h>

static bool p256(EVP_PKEY *key) {
    char group[40];
    return key && EVP_PKEY_is_a(key, "EC") &&
           EVP_PKEY_get_group_name(key, group, sizeof(group), NULL) > 0 &&
           (OBJ_txt2nid(group) == NID_X9_62_prime256v1 || !strcmp(group, "P-256"));
}

static bool sign_der(EVP_PKEY *key, const uint8_t hash[32], uint8_t *der, size_t *n) {
    EVP_PKEY_CTX *ctx = EVP_PKEY_CTX_new_from_pkey(NULL, key, NULL);
    bool ok = ctx && EVP_PKEY_sign_init(ctx) > 0 &&
              EVP_PKEY_CTX_set_signature_md(ctx, EVP_sha256()) > 0 &&
              EVP_PKEY_sign(ctx, der, n, hash, 32) > 0;
    EVP_PKEY_CTX_free(ctx);
    return ok;
}

static bool verify(EVP_PKEY *key, const uint8_t hash[32], const uint8_t *sig, size_t n) {
    if (!p256(key)) return false;
    EVP_PKEY_CTX *ctx = EVP_PKEY_CTX_new_from_pkey(NULL, key, NULL);
    bool ok = ctx && EVP_PKEY_verify_init(ctx) > 0 &&
              EVP_PKEY_CTX_set_signature_md(ctx, EVP_sha256()) > 0 &&
              EVP_PKEY_verify(ctx, sig, n, hash, 32) == 1;
    EVP_PKEY_CTX_free(ctx);
    return ok;
}

static bool raw_signature(const uint8_t *der, size_t n, uint8_t raw[64]) {
    const uint8_t *at = der;
    ECDSA_SIG *sig = d2i_ECDSA_SIG(NULL, &at, (long)n);
    const BIGNUM *r = NULL, *s = NULL;
    if (sig) ECDSA_SIG_get0(sig, &r, &s);
    bool ok = sig && at == der + n && r && s && !BN_is_negative(r) && !BN_is_negative(s) &&
              !BN_is_zero(r) && !BN_is_zero(s) &&
              BN_bn2binpad(r, raw, 32) == 32 && BN_bn2binpad(s, raw + 32, 32) == 32;
    ECDSA_SIG_free(sig);
    return ok;
}

static int sign_challenge(void *context, const uint8_t *challenge, size_t n,
                          uint8_t *out, size_t capacity, size_t *written) {
    c703_mfi_v3 *s = context;
    if (!written) return C703_INVALID;
    *written = 0;
    if (!s || !s->key || !challenge || n != 32 || !out) return C703_MFI_DENIED;
    if (capacity < C703_MFI_V3_SIGNATURE) return C703_NO_SPACE;
    uint8_t der[80], raw[C703_MFI_V3_SIGNATURE];
    size_t der_n = sizeof(der);
    bool ok = sign_der(s->key, challenge, der, &der_n) && der_n <= sizeof(der) &&
              raw_signature(der, der_n, raw);
    if (ok) {
        memcpy(out, raw, sizeof(raw));
        *written = sizeof(raw);
    }
    OPENSSL_cleanse(der, sizeof(der));
    OPENSSL_cleanse(raw, sizeof(raw));
    return ok ? 0 : C703_MFI_DENIED;
}

static int signature_der(const uint8_t raw[C703_MFI_V3_SIGNATURE], uint8_t out[80]) {
    ECDSA_SIG *sig = ECDSA_SIG_new();
    BIGNUM *r = BN_bin2bn(raw, 32, NULL), *s = BN_bin2bn(raw + 32, 32, NULL);
    int length = 0;
    if (sig && r && s && ECDSA_SIG_set0(sig, r, s) == 1) {
        r = s = NULL;
        length = i2d_ECDSA_SIG(sig, NULL);
        if (length <= 0 || length > 80 || i2d_ECDSA_SIG(sig, &out) != length) length = 0;
    }
    BN_free(r);
    BN_free(s);
    ECDSA_SIG_free(sig);
    return length;
}

int c703_mfi_v3_check_identity(const c703_mfi_identity *identity) {
    if (!identity || !identity->certificate || !identity->size ||
        identity->size > C703_MFI_V3_CERT_MAX || !identity->sign) return C703_INVALID;
    const uint8_t *der = identity->certificate;
    const size_t n = identity->size;
    const uint8_t *at = der;
    CMS_ContentInfo *cms = d2i_CMS_ContentInfo(NULL, &at, (long)n);
    STACK_OF(X509) *certs = cms && at == der + n &&
        OBJ_obj2nid(CMS_get0_type(cms)) == NID_pkcs7_signed ? CMS_get1_certs(cms) : NULL;
    int count = certs ? sk_X509_num(certs) : 0;
    uint8_t probe[32] = {0}, sig[80] = {0}, raw[C703_MFI_V3_SIGNATURE] = {0};
    size_t raw_n = 0;
    int matches = 0;
    if (count > 0 && count <= 8 && RAND_bytes(probe, sizeof(probe)) == 1 &&
        !identity->sign(identity->context, probe, sizeof(probe), raw, sizeof(raw), &raw_n) &&
        raw_n == sizeof(raw)) {
        const int sig_n = signature_der(raw, sig);
        for (int i = 0; sig_n > 0 && i < count; ++i) {
            EVP_PKEY *public_key = X509_get_pubkey(sk_X509_value(certs, i));
            if (verify(public_key, probe, sig, (size_t)sig_n)) ++matches;
            EVP_PKEY_free(public_key);
        }
    }
    OPENSSL_cleanse(probe, sizeof(probe));
    OPENSSL_cleanse(sig, sizeof(sig));
    OPENSSL_cleanse(raw, sizeof(raw));
    sk_X509_pop_free(certs, X509_free);
    CMS_ContentInfo_free(cms);
    return matches == 1 ? 0 : C703_MFI_DENIED;
}

int c703_mfi_v3_open(c703_mfi_v3 *s, EVP_PKEY *key, const uint8_t *der, size_t n) {
    if (!s || s->key || !p256(key) || !der || !n || n > C703_MFI_V3_CERT_MAX)
        return C703_INVALID;
    s->key = key;
    s->identity = (c703_mfi_identity){der, n, sign_challenge, s};
    if (c703_mfi_v3_check_identity(&s->identity) || EVP_PKEY_up_ref(key) != 1) {
        *s = (c703_mfi_v3){0};
        return C703_MFI_DENIED;
    }
    return 0;
}

void c703_mfi_v3_close(c703_mfi_v3 *s) {
    if (!s) return;
    EVP_PKEY_free(s->key);
    *s = (c703_mfi_v3){0};
}
