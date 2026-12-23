/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_CLOCK_H
#define C703_CLOCK_H
#include <netinet/in.h>
#include <stdbool.h>
#include <stdint.h>

struct c703_clock {
    struct in_addr peer;
    uint16_t port;
    uint64_t request, next_ms;
    uint64_t epoch_ntp, epoch_ms;
    int64_t correction;
    bool pending, synced;
};

/* Uses a borrowed nonblocking timing socket, bound to the session's local
 * address. Only the observed control peer address may query/respond. The
 * optional peer port constrains accepted packets and enables outbound sync.
 * now values are milliseconds from the same monotonic clock. */
void c703_clock_init(struct c703_clock *, struct in_addr, uint16_t,
                     uint64_t monotonic_ms, uint64_t wall_ntp);
uint64_t c703_clock_now(const struct c703_clock *, uint64_t now_ms);
int c703_clock_tick(struct c703_clock *, int fd, uint64_t now_ms);
int c703_clock_receive(struct c703_clock *, int fd, uint64_t now_ms);
#endif
