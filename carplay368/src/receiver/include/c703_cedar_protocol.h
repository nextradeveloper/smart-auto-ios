/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_CEDAR_PROTOCOL_H
#define C703_CEDAR_PROTOCOL_H

#include <errno.h>
#include <stdint.h>
#include <stddef.h>
#include <sys/socket.h>

/* Private socketpair protocol. LE request: length:u32, kind:u8, IDR:u8,
 * flags:u8 (bit 0: late, shown only if nothing follows at once), zero:u8,
 * sender_ns:u64; then Annex B bytes. CONFIG makes the decoder anew and is
 * followed by an IDR; the last image stays meanwhile.
 * Zero-length requests: FORGET takes the image off, and black pictures are
 * passed over again until a real one comes. STOP does so and ends the worker.
 * Reply: status:u32 (zero succeeds), then the numbers below, each u32.
 * Descriptor 3 is this full-duplex socket, descriptor 4 the existing frame bridge. */
enum { C703_CEDAR_STOP = 2, C703_CEDAR_FORGET = 3,
       C703_CEDAR_SOCKET_FD = 3, C703_CEDAR_FRAME_FD = 4, C703_CEDAR_LATE = 1 };
enum c703_cedar_number {
    C703_CEDAR_STATUS, C703_CEDAR_WIDTH, C703_CEDAR_HEIGHT,
    C703_CEDAR_SHOWN, C703_CEDAR_BLACK,     /* pictures since the reply before */
    C703_CEDAR_HELD,                        /* given to the decoder and not out yet */
    C703_CEDAR_DECODE_US, C703_CEDAR_COLOURS_US, C703_CEDAR_SCREEN_US, /* of the last one shown since then, or 0 */
    C703_CEDAR_BACK_US,                     /* giving that one back to the decoder */
    C703_CEDAR_ALL_US,                      /* this request, from its last byte to this reply */
    C703_CEDAR_NUMBERS
};
enum { C703_CEDAR_HEADER = 16, C703_CEDAR_REPLY = C703_CEDAR_NUMBERS * 4 };

static inline uint32_t c703_cedar_u32(const uint8_t *p) {
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}
static inline void c703_cedar_put32(uint8_t *p, uint32_t value) {
    for (unsigned i = 0; i < 4; ++i) p[i] = (uint8_t)(value >> (i * 8u));
}
static inline uint64_t c703_cedar_u64(const uint8_t *p) {
    return (uint64_t)c703_cedar_u32(p) | (uint64_t)c703_cedar_u32(p + 4) << 32;
}
static inline void c703_cedar_put64(uint8_t *p, uint64_t value) {
    c703_cedar_put32(p, (uint32_t)value);
    c703_cedar_put32(p + 4, (uint32_t)(value >> 32));
}
static inline int c703_cedar_send(int fd, const uint8_t *p, size_t size) {
    while (size) {
#ifdef MSG_NOSIGNAL
        ssize_t n = send(fd, p, size, MSG_NOSIGNAL);
#else
        ssize_t n = send(fd, p, size, 0);
#endif
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return -1;
        p += (size_t)n;
        size -= (size_t)n;
    }
    return 0;
}
static inline int c703_cedar_receive(int fd, uint8_t *p, size_t size) {
    while (size) {
        ssize_t n = recv(fd, p, size, 0);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return -1;
        p += (size_t)n;
        size -= (size_t)n;
    }
    return 0;
}

#endif
