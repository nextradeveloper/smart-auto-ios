/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_DISCOVERY_H
#define C703_DISCOVERY_H

#include "c703_receiver.h"

/* The caller owns the local DNS-SD responder (mDNSResponder or compatible
 * DNSServiceRegister implementation). No daemon is launched by this code. */
struct c703_discovery {
    void *library;
    void *registration;
    void (*deallocate)(void *);
};

/* DNS-SD client ABI for builds that link the client rather than dlopen it.
 * 'port' is in host byte order. The client provides a release handle. */
struct c703_discovery_client {
    int (*register_airplay)(void **handle, unsigned interface_index, const char *name,
                            uint16_t port, const uint8_t *txt, size_t txt_size);
    void (*deallocate)(void *handle);
};

/* Construct DNS-SD TXT from the same checked /info and endpoint used by
 * Pair Verify. No network or disk I/O. The result is length-prefixed TXT. */
int c703_discovery_txt(const struct c703_receiver *, const c703_endpoint *,
                       uint8_t *out, size_t capacity, size_t *written);

/* Registers _airplay._tcp on the named interface only. Caller verifies the
 * iAP2 peer and owns the receiver lifecycle. Supply a trusted absolute path
 * to the installed DNS-SD library; close on handoff failure and disconnect.
 * The local-only variant is intended solely for service lifecycle tests. */
int c703_discovery_start(struct c703_discovery *, const struct c703_receiver *,
                         const c703_endpoint *, const char *interface_name,
                         const char *library_path, bool local_only);
int c703_discovery_start_linked(struct c703_discovery *, const struct c703_receiver *,
                                const c703_endpoint *, const char *interface_name,
                                const struct c703_discovery_client *, bool local_only);
void c703_discovery_stop(struct c703_discovery *);
#endif
