/* SPDX-License-Identifier: GPL-3.0-only */
#define _POSIX_C_SOURCE 200809L
#include "c703_discovery.h"
#include <dlfcn.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <plist/plist.h>
#include <stdio.h>
#include <string.h>

struct advertisement {
    char name[64], model[64];
    uint64_t features;
};

static bool display_string(const char *s, size_t limit) {
    if (!s || !*s || strlen(s) > limit) return false;
    for (const unsigned char *p = (const unsigned char *)s; *p; ++p)
        if (*p < ' ' || *p == 127) return false;
    return true;
}

static bool describe(const struct c703_receiver *r, struct advertisement *a) {
    plist_t root = NULL;
    if (!r || !r->open || plist_from_bin((const char *)r->cfg.info_plist,
                                         (uint32_t)r->cfg.info_plist_size, &root)) {
        plist_free(root);
        return false;
    }
    char *name = NULL, *model = NULL;
    plist_get_string_val(plist_dict_get_item(root, "name"), &name);
    plist_get_string_val(plist_dict_get_item(root, "model"), &model);
    plist_t features = plist_dict_get_item(root, "features");
    uint64_t flags = 0;
    plist_t flag = plist_dict_get_item(root, "statusFlags");
    if (plist_get_node_type(flag) == PLIST_INT) plist_get_uint_val(flag, &flags);
    bool ok = display_string(name, 63) && display_string(model, 63) &&
              plist_get_node_type(features) == PLIST_INT && flags == 4;
    if (ok) {
        memcpy(a->name, name, strlen(name) + 1);
        memcpy(a->model, model, strlen(model) + 1);
        plist_get_uint_val(features, &a->features);
    }
    plist_mem_free(name);
    plist_mem_free(model);
    plist_free(root);
    return ok;
}

static bool txt(uint8_t *p, size_t capacity, size_t *used,
                const char *key, const char *value, size_t length) {
    size_t k = strlen(key);
    if (k + 1 + length > 255 || k + 2 + length > capacity - *used) return false;
    p += *used;
    p[0] = (uint8_t)(k + 1 + length);
    memcpy(p + 1, key, k);
    p[k + 1] = '=';
    memcpy(p + k + 2, value, length);
    *used += k + 2 + length;
    return true;
}

int c703_discovery_txt(const struct c703_receiver *r, const c703_endpoint *ep,
                       uint8_t *out, size_t capacity, size_t *written) {
    if (written) *written = 0;
    struct advertisement a;
    if (!out || !written || !c703_receiver_ready((void *)r, ep) || !describe(r, &a))
        return C703_AP_INVALID;
    char features[28];
    uint32_t low = (uint32_t)a.features, high = (uint32_t)(a.features >> 32);
    if (high) (void)snprintf(features, sizeof(features), "0x%x,0x%x", low, high);
    else (void)snprintf(features, sizeof(features), "0x%x", low);
    const char *entries[][2] = {
        {"deviceid", r->device_id}, {"features", features}, {"flags", "0x4"},
        {"model", a.model}, {"srcvers", r->source_version}, {"protovers", "1.1"},
        {"pk", ep->public_key},
    };
    size_t used = 0;
    for (size_t i = 0; i < sizeof(entries) / sizeof(entries[0]); ++i)
        if (!txt(out, capacity, &used, entries[i][0], entries[i][1], strlen(entries[i][1])))
            return C703_AP_NO_SPACE;
    if (!txt(out, capacity, &used, "pi", (const char *)r->cfg.receiver_id,
             r->cfg.receiver_id_size)) return C703_AP_NO_SPACE;
    *written = used;
    return 0;
}

static unsigned interface_for(const char *name, struct in_addr ip) {
    if (!name || !*name) return 0;
    unsigned index = if_nametoindex(name);
    struct ifaddrs *addrs = NULL;
    if (!index || getifaddrs(&addrs)) return 0;
    bool found = false;
    for (const struct ifaddrs *p = addrs; p; p = p->ifa_next) {
        if (!p->ifa_addr || p->ifa_addr->sa_family != AF_INET || strcmp(p->ifa_name, name)) continue;
        const struct sockaddr_in *addr = (const void *)p->ifa_addr;
        if (addr->sin_addr.s_addr == ip.s_addr) { found = true; break; }
    }
    freeifaddrs(addrs);
    return found ? index : 0;
}

/* DNSServiceRegister is scoped to the selected interface. The registration
 * handle stays live until the caller tears down this receiver. */
typedef void (*reg_callback)(void *, uint32_t, int32_t, const char *, const char *, const char *, void *);
typedef int32_t (*reg_fn)(void **, uint32_t, uint32_t, const char *, const char *,
                          const char *, const char *, uint16_t, uint16_t, const void *,
                          reg_callback, void *);

struct registration {
    struct advertisement advertisement;
    uint8_t bytes[512];
    size_t size;
    unsigned index;
};

static bool registration(struct registration *service, const struct c703_receiver *r,
                          const c703_endpoint *ep, const char *name, bool local_only) {
    if (!r || c703_discovery_txt(r, ep, service->bytes, sizeof(service->bytes), &service->size) ||
        !describe(r, &service->advertisement)) return false;
    service->index = local_only ? UINT32_MAX : interface_for(name, r->cfg.local);
    return service->index && (!local_only || (ntohl(r->cfg.local.s_addr) >> 24) == 127);
}

int c703_discovery_start(struct c703_discovery *d, const struct c703_receiver *r,
                         const c703_endpoint *ep, const char *interface_name,
                         const char *library, bool local_only) {
    struct registration service;
    if (!d || d->registration || !library || library[0] != '/' ||
        !registration(&service, r, ep, interface_name, local_only))
        return C703_AP_INVALID;
    void *lib = dlopen(library, RTLD_LOCAL | RTLD_NOW);
    if (!lib) return C703_AP_SINK;
    reg_fn reg = dlsym(lib, "DNSServiceRegister");
    void (*free_ref)(void *) = dlsym(lib, "DNSServiceRefDeallocate");
    void *ref = NULL;
    /* Registration handles immediate errors only. Discovery clients check
     * actual visibility separately; we do not control name conflicts. */
    if (!reg || !free_ref || reg(&ref, 0, service.index, service.advertisement.name, "_airplay._tcp",
                                "local.", NULL, htons(r->port), (uint16_t)service.size,
                                service.bytes, NULL, NULL) || !ref) {
        if (ref && free_ref) free_ref(ref);
        dlclose(lib);
        return C703_AP_SINK;
    }
    *d = (struct c703_discovery){lib, ref, free_ref};
    return 0;
}

int c703_discovery_start_linked(struct c703_discovery *d, const struct c703_receiver *r,
                                const c703_endpoint *ep, const char *interface_name,
                                const struct c703_discovery_client *client, bool local_only) {
    struct registration service;
    if (!d || d->registration || !client || !client->register_airplay || !client->deallocate ||
        !registration(&service, r, ep, interface_name, local_only)) return C703_AP_INVALID;
    void *ref = NULL;
    int rc = client->register_airplay(&ref, service.index, service.advertisement.name,
                                      r->port, service.bytes, service.size);
    if (rc || !ref) {
        if (ref) client->deallocate(ref);
        return C703_AP_SINK;
    }
    *d = (struct c703_discovery){NULL, ref, client->deallocate};
    return 0;
}

void c703_discovery_stop(struct c703_discovery *d) {
    if (!d || !d->registration) return;
    d->deallocate(d->registration);
    if (d->library) dlclose(d->library);
    *d = (struct c703_discovery){0};
}
