/* SPDX-License-Identifier: GPL-3.0-only */
#ifdef __linux__
#define _GNU_SOURCE
#endif
#include "c703_net.h"
#include <errno.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

static bool transient(void) {
    return errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK;
}

static void close_fd(int *fd) {
    if (*fd >= 0) close(*fd);
    *fd = -1;
}

static int socket_flags(int fd) {
    if (fcntl(fd, F_SETFD, FD_CLOEXEC) < 0 || fcntl(fd, F_SETFL, O_NONBLOCK) < 0) {
        close(fd);
        return -1;
    }
    return fd;
}

int c703_net_bind_interface(int fd, const char *interface_name, struct in_addr local) {
    if (!interface_name) return 0;
    size_t length = strlen(interface_name);
    if (!length || length >= IF_NAMESIZE) return -1;
    unsigned index = if_nametoindex(interface_name);
    struct ifaddrs *interfaces = NULL;
    if (!index || getifaddrs(&interfaces)) return -1;
    bool match = false;
    for (const struct ifaddrs *i = interfaces; i; i = i->ifa_next) {
        if (!i->ifa_addr || i->ifa_addr->sa_family != AF_INET || !(i->ifa_flags & IFF_UP) ||
            strcmp(i->ifa_name, interface_name)) continue;
        const struct sockaddr_in *addr = (const void *)i->ifa_addr;
        if (addr->sin_addr.s_addr == local.s_addr) { match = true; break; }
    }
    freeifaddrs(interfaces);
    if (!match) return -1;
#if defined(SO_BINDTODEVICE)
    return setsockopt(fd, SOL_SOCKET, SO_BINDTODEVICE, interface_name, (socklen_t)(length + 1u));
#elif defined(IP_BOUND_IF)
    return setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &index, sizeof(index));
#else
    (void)fd;
    return -1;
#endif
}

static int endpoint(const struct c703_net_media *m, int type, uint16_t *port) {
    int fd = socket(AF_INET, type, 0);
    if (fd < 0 || socket_flags(fd) < 0) return -1;
    struct sockaddr_in addr = {.sin_family = AF_INET, .sin_addr = m->local};
    socklen_t n = sizeof(addr);
    if (c703_net_bind_interface(fd, m->interface_name, m->local) ||
        bind(fd, (struct sockaddr *)&addr, sizeof(addr)) < 0 ||
        (type == SOCK_STREAM && listen(fd, 4) < 0) ||
        getsockname(fd, (struct sockaddr *)&addr, &n) < 0 ||
        n != sizeof(addr) || addr.sin_port == 0) {
        close(fd);
        return -1;
    }
    *port = ntohs(addr.sin_port);
    return fd;
}

void c703_net_media_interface(struct c703_net_media *m, const char *interface_name) {
    if (m && m->initialized && m->timing < 0) m->interface_name = interface_name;
}

static int accept_peer(int listener, struct in_addr peer) {
    /* Bounded work even when another peer repeatedly opens connections. */
    for (unsigned i = 0; i < 4; ++i) {
        struct sockaddr_in addr = {0};
        socklen_t n = sizeof(addr);
        int fd = accept(listener, (struct sockaddr *)&addr, &n);
        if (fd < 0) return transient() ? -2 : -1;
        if (n == sizeof(addr) && addr.sin_family == AF_INET &&
            addr.sin_addr.s_addr == peer.s_addr) return socket_flags(fd);
        close(fd);
    }
    return -2;
}

static bool unicast(struct in_addr address) {
    uint32_t ip = ntohl(address.s_addr);
    return (ip >> 24) > 0u && (ip >> 24) < 224u;
}

int c703_net_media_init(struct c703_net_media *m, struct in_addr local, struct in_addr peer,
                         uint8_t *scratch, size_t cap, c703_screen_output output, void *context) {
    if (!m || !unicast(local) || !unicast(peer) || !scratch || !output ||
        cap < C703_SCREEN_TAG + 5u || cap > C703_SCREEN_MAX_BODY) return C703_AP_INVALID;
    *m = (struct c703_net_media){.local = local, .peer = peer, .timing = -1,
        .events = -1, .keepalive = -1, .screen_listener = -1, .screen_peer = -1, .tunnel_listener = -1,
        .scratch = scratch, .capacity = cap, .output = output, .context = context,
        .initialized = true};
    return 0;
}

void c703_net_media_close(struct c703_net_media *m) {
    if (!m || !m->initialized) return;
    close_fd(&m->screen_listener);
    close_fd(&m->screen_peer);
    close_fd(&m->tunnel_listener);
    close_fd(&m->timing);
    close_fd(&m->events);
    close_fd(&m->keepalive);
    c703_screen_close(&m->screen);
    m->initialized = false;
}

static int open_base(void *context, uint16_t peer_timing, bool keepalive, struct c703_rtsp_ports *out) {
    struct c703_net_media *m = context;
    if (!m || !m->initialized || m->timing >= 0) return -1;
    struct c703_rtsp_ports ports = {0};
    m->events = endpoint(m, SOCK_STREAM, &ports.event);
    m->timing = endpoint(m, SOCK_DGRAM, &ports.timing);
    if (keepalive) m->keepalive = endpoint(m, SOCK_DGRAM, &ports.keepalive);
    if (m->events < 0 || m->timing < 0 || (keepalive && m->keepalive < 0)) goto fail;
    m->peer_timing_port = peer_timing;
    *out = ports;
    return 0;
fail:
    c703_net_media_close(m);
    return -1;
}

static void close_screen(void *context) {
    struct c703_net_media *m = context;
    close_fd(&m->screen_listener);
    close_fd(&m->screen_peer);
    c703_screen_close(&m->screen);
    m->started = false;
}

static int open_screen(void *context, const uint8_t key[32], uint16_t *port) {
    struct c703_net_media *m = context;
    if (!m || !m->initialized || m->timing < 0) return -1;
    close_screen(m);
    m->screen_listener = endpoint(m, SOCK_STREAM, port);
    if (m->screen_listener < 0 ||
        c703_screen_init(&m->screen, key, m->scratch, m->capacity, m->output, m->context)) {
        c703_net_media_close(m);
        return -1;
    }
    m->started = true;
    return 0;
}

static void close_media(void *context) {
    c703_net_media_close(context);
}

static int open_tunnel(void *context, uint16_t *port) {
    struct c703_net_media *m = context;
    if (!m || !m->initialized || m->timing < 0) return -1;
    close_fd(&m->tunnel_listener);
    m->tunnel_listener = endpoint(m, SOCK_STREAM, port);
    return m->tunnel_listener < 0 ? -1 : 0;
}

const struct c703_rtsp_media_ops *c703_net_media_ops(void) {
    static const struct c703_rtsp_media_ops ops = {
        .open_base = open_base, .open_screen = open_screen, .close = close_media,
        .open_tunnel = open_tunnel, .close_screen = close_screen
    };
    return &ops;
}

int c703_net_accept_event(const struct c703_net_media *m) {
    /* -2 indicates no eligible connection currently queued. */
    if (!m || !m->initialized || m->events < 0) return -1;
    return accept_peer(m->events, m->peer);
}

int c703_net_accept_control(const struct c703_net_media *m, int listener) {
    return m && m->initialized && listener >= 0 ? accept_peer(listener, m->peer) : -1;
}

int c703_net_accept_tunnel(struct c703_net_media *m) {
    if (!m || !m->initialized || m->tunnel_listener < 0) return -1;
    int fd = accept_peer(m->tunnel_listener, m->peer);
    if (fd >= 0) close_fd(&m->tunnel_listener);
    return fd;
}

bool c703_net_screen_drained(const struct c703_net_media *m) {
    if (!m || !m->initialized || !m->started || m->screen_peer < 0 || m->screen.header_used) return false;
    uint8_t byte;
    const ssize_t size = recv(m->screen_peer, &byte, 1, MSG_PEEK | MSG_DONTWAIT);
    return size < 0 && (errno == EAGAIN || errno == EWOULDBLOCK);
}

int c703_net_screen_step(struct c703_net_media *m) {
    if (!m || !m->initialized || !m->started) return C703_SCREEN_INVALID;
    if (m->screen_peer < 0) {
        int fd = accept_peer(m->screen_listener, m->peer);
        if (fd == -2) return 0;
        if (fd < 0) goto fail;
        m->screen_peer = fd;
        close_fd(&m->screen_listener);
    }
    uint8_t buffer[16384];
    ssize_t n = recv(m->screen_peer, buffer, sizeof(buffer), 0);
    if (n < 0 && transient()) return 0;
    if (n <= 0) {
        if (!n) (void)c703_screen_end(&m->screen);
        goto fail;
    }
    int rc = c703_screen_feed(&m->screen, buffer, (size_t)n);
    if (rc) close_screen(m);
    return rc;
fail:
    close_screen(m);
    return C703_SCREEN_INVALID;
}
