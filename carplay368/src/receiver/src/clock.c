/* SPDX-License-Identifier: GPL-3.0-only
 * AirPlay timing header and timestamps from DiPlay NtpClock.kt.
 */
#include "c703_clock.h"
#include <errno.h>
#include <stddef.h>
#include <sys/socket.h>

enum { LEN = 32, REQUEST = 210, RESPONSE = 211, ORIGIN = 8, RECEIVED = 16, SENT = 24 };
#define NTP_SECOND (UINT64_C(1) << 32)

static uint64_t get(const uint8_t *p) {
    uint64_t v = 0;
    for (unsigned i = 0; i < 8; ++i) v = (v << 8) | p[i];
    return v;
}

static void put(uint8_t *p, uint64_t v) {
    for (unsigned i = 8; i > 0; --i) { p[i - 1] = (uint8_t)v; v >>= 8; }
}

static void packet(uint8_t p[LEN], uint8_t code) {
    for (size_t i = 0; i < LEN; ++i) p[i] = 0;
    p[0] = 0x80;
    p[1] = code;
    p[3] = 7;
}

/* NTP uses ring arithmetic across the era boundary. Reject samples farther
 * than 12 hours from the local clock, and never change the OS clock. */
static bool delta(uint64_t a, uint64_t b, int64_t *out) {
    uint64_t forward = a - b;
    const uint64_t bound = NTP_SECOND * 43200u;
    if (forward <= bound) { *out = (int64_t)forward; return true; }
    uint64_t reverse = b - a;
    if (reverse <= bound) { *out = -(int64_t)reverse; return true; }
    return false;
}

void c703_clock_init(struct c703_clock *c, struct in_addr peer, uint16_t port,
                     uint64_t monotonic_ms, uint64_t wall_ntp) {
    *c = (struct c703_clock){.peer = peer, .port = port, .epoch_ntp = wall_ntp,
                             .epoch_ms = monotonic_ms, .next_ms = monotonic_ms};
}

uint64_t c703_clock_now(const struct c703_clock *c, uint64_t now_ms) {
    uint64_t elapsed = now_ms >= c->epoch_ms ? now_ms - c->epoch_ms : 0;
    return c->epoch_ntp + (elapsed / 1000u) * NTP_SECOND +
           (elapsed % 1000u) * NTP_SECOND / 1000u + (uint64_t)c->correction;
}

static bool recoverable(void) {
    return errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR ||
           errno == ECONNREFUSED || errno == ENETUNREACH || errno == EHOSTUNREACH;
}

int c703_clock_tick(struct c703_clock *c, int fd, uint64_t now) {
    if (!c->port || now < c->next_ms) return 0;
    uint8_t data[LEN];
    packet(data, REQUEST);
    c->request = c703_clock_now(c, now);
    put(data + SENT, c->request);
    struct sockaddr_in peer = {.sin_family = AF_INET, .sin_addr = c->peer,
                               .sin_port = htons(c->port)};
    c->next_ms = now + 1000u;
    ssize_t n = sendto(fd, data, sizeof(data), 0, (struct sockaddr *)&peer, sizeof(peer));
    c->pending = n == LEN;
    return n == LEN || (n < 0 && recoverable()) ? 0 : -1;
}

int c703_clock_receive(struct c703_clock *c, int fd, uint64_t now) {
    uint8_t data[LEN + 1];
    struct sockaddr_in source = {0};
    socklen_t nsource = sizeof(source);
    ssize_t n = recvfrom(fd, data, sizeof(data), 0, (struct sockaddr *)&source, &nsource);
    if (n < 0) return recoverable() ? 0 : -1;
    if (n != LEN || nsource != sizeof(source) || source.sin_family != AF_INET ||
        source.sin_addr.s_addr != c->peer.s_addr || !source.sin_port ||
        (c->port && source.sin_port != htons(c->port)) ||
        data[0] != 0x80 || data[2] != 0 || data[3] != 7) return 0;
    uint64_t current = c703_clock_now(c, now);
    if (data[1] == REQUEST) {
        uint64_t origin = get(data + SENT);
        packet(data, RESPONSE);
        put(data + ORIGIN, origin);
        put(data + RECEIVED, current);
        put(data + SENT, current);
        n = sendto(fd, data, LEN, 0, (struct sockaddr *)&source, sizeof(source));
        return n == LEN || (n < 0 && recoverable()) ? 0 : -1;
    }
    if (data[1] == RESPONSE && c->pending && get(data + ORIGIN) == c->request) {
        uint64_t t2 = get(data + RECEIVED), t3 = get(data + SENT);
        int64_t age, travel, a, b;
        if (!delta(current, c->request, &age) || !delta(t3, t2, &travel) ||
            !delta(t2, c->request, &a) || !delta(t3, current, &b) ||
            age < 0 || age > (int64_t)NTP_SECOND || travel < 0 || travel > age) return 0;
        int64_t offset = (a + b) / 2;
        c->pending = false;
        /* Limit corrections to the same domain chosen at initialization. */
        int64_t change = c->synced ? offset / 8 : offset;
        const int64_t limit = (int64_t)(NTP_SECOND * 43200u);
        if (c->correction + change >= -limit && c->correction + change <= limit) {
            c->correction += change;
            c->synced = true;
        }
    }
    return 0;
}
