/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_MFI_SAP_H
#define C703_MFI_SAP_H

#include "c703_mfi_v3.h"

/* MFi v3 AirPlay auth-setup body. Call only for the iAP2-authorized peer
 * over the verified encrypted control channel. No state or keys persist.
 * Input, public certificate and output do not overlap. */
int c703_mfi_sap_v3(const c703_mfi_identity *, const uint8_t *request, size_t size,
                    uint8_t *out, size_t capacity, size_t *written);

#endif
