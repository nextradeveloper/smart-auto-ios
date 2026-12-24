/* SPDX-License-Identifier: GPL-3.0-only */
#define _GNU_SOURCE
#include "c703_ap_peer.h"
#include "c703_trace.h"
#include <arpa/inet.h>
#include <string.h>

static int digit(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    return -1;
}

static bool address_matches(const char *text, size_t length, const uint8_t station[6]) {
    if (length != 17 || !station) return false;
    for (size_t i = 0; i < 6; ++i) {
        int hi = digit(text[i * 3]), lo = digit(text[i * 3 + 1]);
        if (hi < 0 || lo < 0 || hi * 16 + lo != station[i] ||
            (i != 5 && text[i * 3 + 2] != ':')) return false;
    }
    return true;
}

bool c703_ap_arp_station(FILE *file, const char *iface, struct in_addr candidate,
                         uint8_t station[6]) {
    if (!file || !iface || !*iface || !station) return false;
    char line[256];
    unsigned found = 0;
    while (fgets(line, sizeof(line), file)) {
        char ip[16], mac[18], mask[16], name[16], extra;
        unsigned hw = 0, flags = 0;
        if (!strchr(line, '\n')) return false;
        if (sscanf(line, "%15s %x %x %17s %15s %15s %c", ip, &hw, &flags,
                   mac, mask, name, &extra) != 6 || strcmp(iface, name)) continue;
        struct in_addr address;
        if (inet_pton(AF_INET, ip, &address) != 1 || address.s_addr != candidate.s_addr) continue;
        if (++found != 1 || hw != 1 || !(flags & 2u) || strlen(mac) != 17)
            return false;
        for (size_t i = 0; i < 6; ++i) {
            const int hi = digit(mac[3 * i]), lo = digit(mac[3 * i + 1]);
            if (hi < 0 || lo < 0 || (i != 5 && mac[3 * i + 2] != ':')) return false;
            station[i] = (uint8_t)(hi * 16 + lo);
        }
        static const uint8_t zero[6];
        if ((station[0] & 1u) || !memcmp(station, zero, sizeof(zero))) return false;
    }
    return !ferror(file) && found == 1;
}

bool c703_ap_sta_authorized(const char *reply, const uint8_t station[6]) {
    const char *end = reply ? strchr(reply, '\n') : NULL;
    if (!end || !address_matches(reply, (size_t)(end - reply), station)) return false;
    const char *p = end + 1;
    bool flags = false;
    while (*p) {
        end = strchr(p, '\n');
        if (!end) end = p + strlen(p);
        if ((size_t)(end - p) >= 6 && !memcmp(p, "flags=", 6)) {
            if (flags) return false;
            static const char *const need[] = {"[AUTH]", "[ASSOC]", "[AUTHORIZED]"};
            for (size_t i = 0; i < sizeof(need) / sizeof(*need); ++i) {
                const char *flag = strstr(p + 6, need[i]);
                if (!flag || flag >= end || strlen(need[i]) > (size_t)(end - flag)) return false;
            }
            flags = true;
        }
        p = *end ? end + 1 : end;
    }
    return flags;
}

#ifdef __linux__
#include <fcntl.h>
#include <poll.h>
#include <stddef.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <unistd.h>

static bool trusted_control(const c703_ap_peer *peer, struct sockaddr_un *server) {
    const char *path = peer->hostapd_socket;
    if (!path || path[0] != '/' || strlen(path) >= sizeof(server->sun_path)) return false;
    const char *last = strrchr(path, '/');
    if (last == path || strcmp(last + 1, peer->interface_name)) return false;
    char directory[sizeof(server->sun_path)];
    size_t prefix = (size_t)(last - path);
    memcpy(directory, path, prefix);
    directory[prefix] = 0;
    struct stat st;
    if (stat(directory, &st) || !S_ISDIR(st.st_mode) || st.st_uid != 0 ||
        (st.st_mode & S_IWOTH) || ((st.st_mode & S_IWGRP) && st.st_gid != 0) ||
        lstat(path, &st) || !S_ISSOCK(st.st_mode) || st.st_uid != 0) return false;
    memcpy(server->sun_path, path, strlen(path) + 1u);
    return true;
}

static bool poll_station(int fd, const uint8_t station[6]) {
    char command[32], reply[4096];
    int count = snprintf(command, sizeof(command), "STA %02x:%02x:%02x:%02x:%02x:%02x",
                          station[0], station[1], station[2], station[3], station[4], station[5]);
    if (count < 0 || (size_t)count >= sizeof(command) ||
        send(fd, command, (size_t)count, 0) != count) return false;
    struct pollfd poll_fd = {fd, POLLIN, 0};
    if (poll(&poll_fd, 1, 150) != 1 || !(poll_fd.revents & POLLIN)) return false;
    union {
        struct cmsghdr align;
        char data[CMSG_SPACE(sizeof(struct ucred))];
    } ancillary;
    struct iovec data = {.iov_base = reply, .iov_len = sizeof(reply) - 1u};
    struct msghdr message = {.msg_iov = &data, .msg_iovlen = 1,
                             .msg_control = ancillary.data, .msg_controllen = sizeof(ancillary.data)};
    ssize_t n = recvmsg(fd, &message, 0);
    if (n <= 0 || (message.msg_flags & (MSG_TRUNC | MSG_CTRUNC)) ||
        (size_t)n >= sizeof(reply) || memchr(reply, 0, (size_t)n)) return false;
    struct cmsghdr *cred = CMSG_FIRSTHDR(&message);
    if (!cred || cred->cmsg_level != SOL_SOCKET || cred->cmsg_type != SCM_CREDENTIALS ||
        cred->cmsg_len != CMSG_LEN(sizeof(struct ucred))) return false;
    struct ucred value;
    memcpy(&value, CMSG_DATA(cred), sizeof(value));
    if (value.uid != 0) return false;
    reply[n] = 0;
    return c703_ap_sta_authorized(reply, station);
}

static bool hostapd_knows(const c703_ap_peer *p, const uint8_t station[6]) {
    struct sockaddr_un server = {.sun_family = AF_UNIX}, local = {.sun_family = AF_UNIX};
    if (!trusted_control(p, &server)) return false;
    int fd = socket(AF_UNIX, SOCK_DGRAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
    if (fd < 0) return false;
    const int enable = 1;
    /* A family-only Linux bind autobinds an abstract local address. */
    bool ok = !setsockopt(fd, SOL_SOCKET, SO_PASSCRED, &enable, sizeof(enable)) &&
              !bind(fd, (const struct sockaddr *)&local, offsetof(struct sockaddr_un, sun_path)) &&
              !connect(fd, (const struct sockaddr *)&server, sizeof(server)) &&
              poll_station(fd, station);
    close(fd);
    return ok;
}

bool c703_ap_peer_matches(void *context, struct in_addr candidate) {
    const c703_ap_peer *p = context;
    if (!p || !p->interface_name || !*p->interface_name) return false;
    FILE *arp = fopen("/proc/net/arp", "re");
    if (!arp) return false;
    uint8_t station[6];
    bool resolved = c703_ap_arp_station(arp, p->interface_name, candidate, station);
    fclose(arp);
    /* The listener is bound to the hotspot's interface: whoever is here knows its password, and
     * has yet to prove its pairing. What hostapd says is for the log only. Its answer can be late,
     * and a phone that was turned away does not come again. */
    trace("VISITOR %u, on the hotspot %u, known to hostapd %u", (unsigned)(ntohl(candidate.s_addr) & 255u),
          resolved, resolved && hostapd_knows(p, station));
    return resolved;
}
#else
bool c703_ap_peer_matches(void *context, struct in_addr candidate) {
    (void)context;
    (void)candidate;
    return false;
}
#endif
