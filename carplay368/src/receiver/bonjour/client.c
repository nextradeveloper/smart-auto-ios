/* SPDX-License-Identifier: GPL-3.0-only */
#define _POSIX_C_SOURCE 200809L
#include "c703_bonjour_client.h"
#include "c703_trace.h"

#include <arpa/inet.h>
#include <dns_sd.h>
#include <time.h>

/* A daemon that has only just begun may not listen yet; a phone may be waiting for its answer. */
enum { TRIES = 15, TRY_MS = 100 };

static int register_airplay(void **handle, unsigned interface_index, const char *name,
                            uint16_t port, const uint8_t *txt, size_t txt_size) {
    if (txt_size > UINT16_MAX) return kDNSServiceErr_BadParam;
    DNSServiceRef ref = NULL;
    DNSServiceErrorType result;
    for (int i = 0;; ++i) {
        result = DNSServiceRegister(&ref, 0, interface_index, name, "_airplay._tcp", "local.", NULL,
                                    htons(port), (uint16_t)txt_size, txt, NULL, NULL);
        if (!result && ref) break;
        trace("BONJOUR %d", (int)result);
        if (result != kDNSServiceErr_ServiceNotRunning || i == TRIES) break;
        const struct timespec pause = {0, TRY_MS * 1000000L};
        (void)nanosleep(&pause, NULL);
    }
    *handle = ref;
    return result;
}

static void deallocate(void *handle) {
    DNSServiceRefDeallocate(handle);
}

const struct c703_discovery_client c703_bonjour_client = {
    .register_airplay = register_airplay,
    .deallocate = deallocate
};
