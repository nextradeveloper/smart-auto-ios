/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_MFI_V3_H
#define C703_MFI_V3_H

#include "c703_iap2.h"

#define C703_MFI_V3_SIGNATURE 64u
#define C703_MFI_V3_CERT_MAX 16000u

typedef struct {
    const uint8_t *certificate;
    size_t size;
    c703_mfi_sign_fn sign;
    void *context;
} c703_mfi_identity;

/* Verify that an authorized provider signs a fresh digest with the P-256
 * identity matching its PKCS#7 certificate. Does not establish Apple trust. */
int c703_mfi_v3_check_identity(const c703_mfi_identity *);

struct evp_pkey_st;
typedef struct {
    struct evp_pkey_st *key;
    c703_mfi_identity identity;
} c703_mfi_v3;

/* Initialize a zeroed signer from an externally provisioned accessory
 * identity. The key may be provider-backed; this module never reads a key
 * file or exports private material. The DER PKCS#7 certificate bytes remain
 * borrowed. A key consistency check is not trust or device acceptance. */
int c703_mfi_v3_open(c703_mfi_v3 *, struct evp_pkey_st *key, const uint8_t *der, size_t n);
void c703_mfi_v3_close(c703_mfi_v3 *);

#endif
