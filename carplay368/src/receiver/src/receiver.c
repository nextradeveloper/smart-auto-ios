/* SPDX-License-Identifier: GPL-3.0-only */
#define _POSIX_C_SOURCE 200809L
#include "c703_receiver.h"
#include "c703_trace.h"
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <plist/plist.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static uint64_t ms(void) {
    struct timespec t;
    if (clock_gettime(CLOCK_MONOTONIC, &t)) return UINT64_MAX;
    return (uint64_t)t.tv_sec * 1000u + (uint64_t)t.tv_nsec / 1000000u;
}

static bool unicast(struct in_addr address) {
    unsigned top = ntohl(address.s_addr) >> 24;
    return top && top < 224;
}

void c703_receiver_close(struct c703_receiver *r) {
    if (!r || !r->open) return;
    close(r->listener);
    r->open = false;
    r->listener = -1;
    r->port = 0;
}

static int receiver_open(struct c703_receiver *r, const struct c703_session_config *cfg, uint16_t port,
                         c703_receiver_peer_fn matches, void *peer_context) {
    if (!r || r->open || !cfg || !unicast(cfg->local) || !cfg->lookup ||
        (matches ? (cfg->peer.s_addr || !cfg->interface_name) : !unicast(cfg->peer)) ||
        !cfg->signing_key || !cfg->receiver_id || !cfg->receiver_id_size ||
        cfg->receiver_id_size > C703_AP_ID_MAX ||
        memchr(cfg->receiver_id, 0, cfg->receiver_id_size) ||
        !cfg->handshake_ms || cfg->handshake_ms > 60000 ||
        !cfg->idle_ms || cfg->idle_ms > 120000 || !cfg->on_screen || !cfg->screen_buffer ||
        cfg->screen_capacity < C703_SCREEN_TAG + 5u || cfg->screen_capacity > C703_SCREEN_MAX_BODY ||
        (cfg->mfi && (!cfg->mfi->certificate || !cfg->mfi->sign || !cfg->mfi->size ||
                      cfg->mfi->size > C703_MFI_V3_CERT_MAX)) ||
        (cfg->setup_pin && !cfg->save) || !cfg->info_plist ||
        cfg->info_plist_size < 40 || cfg->info_plist_size > C703_RTSP_BODY) return C703_AP_INVALID;
    /* Local, caller-provisioned /info. The deviceID used for discovery
     * and endpoint handoff is distinct from the Ed25519 pairing ID. */
    plist_t info = NULL;
    if (plist_from_bin((const char *)cfg->info_plist, (uint32_t)cfg->info_plist_size, &info) ||
        plist_get_node_type(info) != PLIST_DICT) {
        plist_free(info);
        return C703_AP_INVALID;
    }
    char *device_id = NULL, *version = NULL;
    plist_get_string_val(plist_dict_get_item(info, "deviceID"), &device_id);
    plist_get_string_val(plist_dict_get_item(info, "sourceVersion"), &version);
    struct c703_receiver rx = {.listener = -1, .cfg = *cfg, .matches_peer = matches,
                               .peer_context = peer_context};
    bool valid = device_id && *device_id && strlen(device_id) < sizeof(rx.device_id) &&
                 version && *version && strlen(version) < sizeof(rx.source_version);
    if (valid) {
        memcpy(rx.device_id, device_id, strlen(device_id) + 1);
        memcpy(rx.source_version, version, strlen(version) + 1);
    }
    plist_mem_free(device_id);
    plist_mem_free(version);
    plist_free(info);
    if (!valid) return C703_AP_INVALID;
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return C703_AP_SINK;
    struct sockaddr_in local = {.sin_family = AF_INET, .sin_addr = cfg->local, .sin_port = htons(port)};
    socklen_t size = sizeof(local);
    if (fcntl(fd, F_SETFL, O_NONBLOCK) || fcntl(fd, F_SETFD, FD_CLOEXEC) ||
        c703_net_bind_interface(fd, cfg->interface_name, cfg->local) ||
        bind(fd, (const struct sockaddr *)&local, sizeof(local)) ||
        listen(fd, 4) || getsockname(fd, (struct sockaddr *)&local, &size) ||
        size != sizeof(local) || !local.sin_port) {
        trace("LISTEN errno %d", errno);
        close(fd);
        return C703_AP_SINK;
    }
    rx.listener = fd;
    rx.port = ntohs(local.sin_port);
    rx.open = true;
    *r = rx;
    return 0;
}

int c703_receiver_open(struct c703_receiver *r, const struct c703_session_config *cfg, uint16_t port) {
    return receiver_open(r, cfg, port, NULL, NULL);
}

int c703_receiver_open_ap(struct c703_receiver *r, const struct c703_session_config *cfg, uint16_t port,
                           c703_receiver_peer_fn matches, void *peer_context) {
    return matches ? receiver_open(r, cfg, port, matches, peer_context) : C703_AP_INVALID;
}

bool c703_receiver_ready(void *context, const c703_endpoint *ep) {
    const struct c703_receiver *r = context;
    if (!r || !r->open || !ep || !ep->device_identifier || !ep->source_version ||
        ep->airplay_port != r->port ||
        ep->address_count != 1 || !ep->addresses || !ep->addresses[0] || !ep->public_key ||
        strcmp(ep->device_identifier, r->device_id) ||
        strcmp(ep->source_version, r->source_version)) return false;
    struct in_addr ip;
    if (inet_pton(AF_INET, ep->addresses[0], &ip) != 1 || ip.s_addr != r->cfg.local.s_addr)
        return false;
    /* A libsodium Ed25519 secret stores the public key in its last 32
     * bytes. Compare the advertised 64 lowercase hex digits exactly. */
    if (strlen(ep->public_key) != 2u * C703_AP_KEY) return false;
    static const char hex[] = "0123456789abcdef";
    for (size_t i = 0; i < C703_AP_KEY; ++i) {
        const uint8_t b = r->cfg.signing_key[C703_AP_KEY + i];
        if (ep->public_key[2 * i] != hex[b >> 4] ||
            ep->public_key[2 * i + 1] != hex[b & 15]) return false;
    }
    return true;
}

static bool handoff_ready(struct c703_receiver *r, const c703_radio *radio) {
    if (!c703_radio_handoff(radio) || radio->boot.context != r ||
        radio->boot.endpoint_ready != c703_receiver_ready || !c703_receiver_ready(r, radio->boot.endpoint))
        return false;
    const c703_mfi_identity *identity = r->cfg.mfi;
    const c703_mfi_session *auth = &radio->boot.auth;
    if (identity && (auth->state != C703_MFI_ACCEPTED || !auth->certificate ||
        identity->size != auth->certificate_size || identity->sign != auth->sign ||
        identity->context != auth->context || memcmp(identity->certificate, auth->certificate, identity->size)))
        return false;
    return true;
}

int c703_receiver_try_accept(struct c703_receiver *r, const c703_radio *radio) {
    if (!r || !r->open) return C703_AP_INVALID;
    if (!handoff_ready(r, radio) || ms() >= radio->boot.deadline_ms) return C703_AP_DENIED;
    for (unsigned i = 0; i < 4; ++i) {
        struct sockaddr_in peer = {0};
        socklen_t size = sizeof(peer);
        int fd = accept(r->listener, (struct sockaddr *)&peer, &size);
        if (fd < 0) {
            if (errno == EINTR) continue;
            return errno == EAGAIN || errno == EWOULDBLOCK ? C703_RECEIVER_AGAIN : C703_AP_SINK;
        }
        if (size != sizeof(peer) || peer.sin_family != AF_INET || !unicast(peer.sin_addr) ||
            (r->matches_peer ? !r->matches_peer(r->peer_context, peer.sin_addr) :
                               peer.sin_addr.s_addr != r->cfg.peer.s_addr)) {
            close(fd);
            continue;
        }
        if (fcntl(fd, F_SETFD, FD_CLOEXEC) || ms() >= radio->boot.deadline_ms) {
            close(fd);
            return C703_AP_SINK;
        }
        r->cfg.peer = peer.sin_addr;
        return fd;              /* the listener stays: a phone may open another before it settles on one */
    }
    return C703_RECEIVER_AGAIN;
}

int c703_receiver_accept(struct c703_receiver *r, const c703_radio *radio, uint64_t deadline) {
    if (!r || !r->open) return C703_AP_INVALID;
    int result = C703_AP_DENIED;
    if (!handoff_ready(r, radio)) goto done;
    if (deadline > radio->boot.deadline_ms) deadline = radio->boot.deadline_ms;
    uint64_t now = ms();
    if (now >= deadline || deadline - now > 60000u) goto done;
    result = C703_AP_SINK;
    while ((now = ms()) < deadline) {
        struct pollfd event = {r->listener, POLLIN, 0};
        int rc = poll(&event, 1, (int)(deadline - now));
        if (rc < 0 && errno == EINTR) continue;
        if (rc <= 0 || !(event.revents & POLLIN)) break;
        int fd = c703_receiver_try_accept(r, radio);
        if (fd == C703_RECEIVER_AGAIN) continue;
        result = fd;
        if (fd >= 0 && ms() >= deadline) {
            close(fd);
            result = C703_AP_SINK;
        }
        break;
    }
done:
    c703_receiver_close(r);
    return result;
}
