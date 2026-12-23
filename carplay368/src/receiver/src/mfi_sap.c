/* SPDX-License-Identifier: GPL-3.0-only */
#include "c703_mfi_sap.h"
#include <openssl/evp.h>
#include <sodium.h>
#include <string.h>

static void put32(uint8_t *p, size_t n) {
    p[0] = (uint8_t)(n >> 24);
    p[1] = (uint8_t)(n >> 16);
    p[2] = (uint8_t)(n >> 8);
    p[3] = (uint8_t)n;
}

static bool derive(const char *label, const uint8_t shared[32], uint8_t out[16]) {
    uint8_t material[39], hash[20];
    unsigned size = 0;
    const size_t length = strlen(label);
    if (length > sizeof(material) - 32u) return false;
    memcpy(material, label, length);
    memcpy(material + length, shared, 32);
    bool ok = EVP_Digest(material, length + 32u, hash, &size, EVP_sha1(), NULL) == 1 &&
              size == sizeof(hash);
    if (ok) memcpy(out, hash, 16);
    sodium_memzero(material, sizeof(material));
    sodium_memzero(hash, sizeof(hash));
    return ok;
}

static bool seal(const uint8_t key[16], const uint8_t iv[16], const uint8_t sig[64], uint8_t out[80]) {
    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    int n = 0, final = 0;
    bool ok = ctx && EVP_EncryptInit_ex(ctx, EVP_aes_128_ctr(), NULL, key, iv) == 1 &&
              EVP_EncryptUpdate(ctx, out, &n, sig, 64) == 1 && n == 64 &&
              EVP_EncryptFinal_ex(ctx, out + n, &final) == 1 && final == 0;
    EVP_CIPHER_CTX_free(ctx);
    return ok;
}

int c703_mfi_sap_v3(const c703_mfi_identity *identity, const uint8_t *req, size_t n,
                    uint8_t *out, size_t cap, size_t *written) {
    if (!written) return C703_INVALID;
    *written = 0;
    if (!identity || !identity->sign || !identity->certificate || !identity->size ||
        identity->size > C703_MFI_V3_CERT_MAX || !req || n != 33 || req[0] != 1 || !out)
        return C703_INVALID;
    size_t needed = 40u + identity->size + C703_MFI_V3_SIGNATURE;
    if (cap < needed) return C703_NO_SPACE;
    if (sodium_init() < 0) return C703_MFI_DENIED;

    uint8_t secret[32], shared[32], keys[64], hash[32], key[16], iv[16], sig[64], encrypted[80];
    size_t sig_n = 0;
    randombytes_buf(secret, sizeof(secret));
    memcpy(keys + 32, req + 1, 32);
    bool ok = crypto_scalarmult_curve25519_base(keys, secret) == 0 &&
              crypto_scalarmult_curve25519(shared, secret, req + 1) == 0 &&
              derive("AES-KEY", shared, key) && derive("AES-IV", shared, iv) &&
              crypto_hash_sha256(hash, keys, sizeof(keys)) == 0 &&
              identity->sign(identity->context, hash, sizeof(hash), sig, sizeof(sig), &sig_n) == 0 &&
              sig_n == sizeof(sig) && seal(key, iv, sig, encrypted);
    if (ok) {
        memcpy(out, keys, 32);
        put32(out + 32, identity->size);
        memcpy(out + 36, identity->certificate, identity->size);
        put32(out + 36 + identity->size, sizeof(sig));
        memcpy(out + 40 + identity->size, encrypted, sizeof(sig));
        *written = needed;
    }
    sodium_memzero(secret, sizeof(secret));
    sodium_memzero(shared, sizeof(shared));
    sodium_memzero(hash, sizeof(hash));
    sodium_memzero(key, sizeof(key));
    sodium_memzero(iv, sizeof(iv));
    sodium_memzero(sig, sizeof(sig));
    sodium_memzero(encrypted, sizeof(encrypted));
    return ok ? 0 : C703_MFI_DENIED;
}
