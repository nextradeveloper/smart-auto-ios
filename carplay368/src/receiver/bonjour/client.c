/* SPDX-License-Identifier: GPL-3.0-only */
#include "c703_bonjour_client.h"

#include <arpa/inet.h>
#include <dns_sd.h>

static int register_airplay(void **handle, unsigned interface_index, const char *name,
                            uint16_t port, const uint8_t *txt, size_t txt_size) {
    if (txt_size > UINT16_MAX) return kDNSServiceErr_BadParam;
    DNSServiceRef ref = NULL;
    DNSServiceErrorType result = DNSServiceRegister(&ref, 0, interface_index, name,
        "_airplay._tcp", "local.", NULL, htons(port), (uint16_t)txt_size, txt, NULL, NULL);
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
