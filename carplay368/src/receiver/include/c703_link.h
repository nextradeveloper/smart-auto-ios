/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_LINK_H
#define C703_LINK_H

#include "c703_iap2.h"
#include <stdbool.h>

#ifdef __cplusplus
extern "C" {
#endif

#define C703_LINK_FRAME_MAX 4096u
#define C703_LINK_PAYLOAD_MAX (C703_LINK_FRAME_MAX - 10u)
#define C703_LINK_WINDOW 4u
#define C703_LINK_CONTROL_SESSION 10u
#define C703_LINK_NO_DEADLINE UINT64_MAX

typedef enum {
    C703_LINK_IDLE, C703_LINK_DETECTING, C703_LINK_NEGOTIATING,
    C703_LINK_READY, C703_LINK_CLOSED
} c703_link_state;

enum { C703_LINK_STOPPED = -3, C703_LINK_NOT_READY = -4 };

/* A write accepts the whole frame or returns an error. A write error closes
 * the link. Both callbacks borrow their buffers and must not reenter the link.
 * Queue bytes in the transport if it can only accept a partial write. */
typedef int (*c703_link_write_fn)(void *context, const uint8_t *bytes, size_t size);
typedef void (*c703_link_data_fn)(void *context, uint8_t session,
                                  const uint8_t *bytes, size_t size);

typedef struct {
    uint64_t deadline;
    uint16_t size;
    uint8_t sequence, session, retries;
    uint8_t bytes[C703_LINK_PAYLOAD_MAX];
} c703_link_packet;

/* Transport-neutral state for one wireless RFCOMM stream and one owner thread.
 * Treat private fields as implementation storage. Allocate once per attempt;
 * close clears buffers, and init starts a fresh session. Use a monotonic clock.
 */
typedef struct {
    c703_link_state state;
    c703_link_write_fn write;
    c703_link_data_fn data;
    void *context;
    uint64_t handshake_deadline, retry_deadline, ack_deadline, frame_deadline;
    size_t marker_used, frame_used;
    uint16_t peer_payload, retry_ms;
    uint8_t tx_sequence, rx_sequence, peer_sync_sequence, peer_sessions;
    uint8_t tx_head, tx_count, tx_window, retry_limit;
    uint8_t received_since_ack;
    bool peer_sync, tunnel, tx_reliable, rx_reliable;
    uint8_t frame[C703_LINK_FRAME_MAX], output[C703_LINK_FRAME_MAX];
    c703_link_packet tx[C703_LINK_WINDOW], rx[C703_LINK_WINDOW];
} c703_link;

int c703_link_init(c703_link *link, c703_link_write_fn write,
                   c703_link_data_fn data, void *context);
int c703_link_start(c703_link *link, uint64_t now_ms);
int c703_link_start_tunnel(c703_link *link, uint64_t now_ms);
int c703_link_feed(c703_link *link, const uint8_t *bytes, size_t size, uint64_t now_ms);
int c703_link_tick(c703_link *link, uint64_t now_ms);
uint64_t c703_link_deadline(const c703_link *link);
/* Only negotiated sessions may send. NO_SPACE means the window is full;
 * the caller retains its data and can retry after receiving an ACK. */
size_t c703_link_max_payload(const c703_link *link);
int c703_link_send(c703_link *link, uint8_t session,
                   const uint8_t *bytes, size_t size, uint64_t now_ms);
void c703_link_close(c703_link *link);

#ifdef __cplusplus
}
#endif
#endif
