/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_AIRPLAY_H
#define C703_AIRPLAY_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum {
    C703_AP_KEY = 32, C703_AP_SIGN_SECRET = 64, C703_AP_ID_MAX = 64,
    C703_AP_PV_MAX = 224, C703_AP_CONTROL_MAX = 16384, C703_AP_CONTROL_OVERHEAD = 18,
    C703_AP_INVALID = -1, C703_AP_DENIED = -2, C703_AP_NO_SPACE = -3, C703_AP_SINK = -4
};

/* Lookup in the local store of explicitly paired controllers. No TOFU:
 * return true only for an existing trusted pairing and copy out its key. */
typedef bool (*c703_pv_lookup)(void *, const uint8_t *, size_t, uint8_t key[C703_AP_KEY]);

struct c703_pv {
    unsigned state;
    bool events_started;
    uint8_t shared[C703_AP_KEY], peer[C703_AP_KEY], local[C703_AP_KEY];
    uint8_t verify_key[C703_AP_KEY];
};

/* Fresh zeroed state per control connection. Pass the locally provisioned
 * AirPlay key to M1 only; not an accessory/MFi key. The M3 result is accepted
 * only after a trusted controller signature. Keep state on the session owner
 * thread, set I/O deadlines outside this layer and wipe state on teardown.
 * Input/output must not overlap. Negative results other than NO_SPACE are
 * terminal; the caller may emit a generic failure, then closes transport. */
int c703_pv_m1(struct c703_pv *pv, const uint8_t *request, size_t length,
                const uint8_t *receiver_id, size_t id_length,
                const uint8_t signing_key[C703_AP_SIGN_SECRET],
                uint8_t *reply, size_t capacity, size_t *written);
int c703_pv_m3(struct c703_pv *pv, const uint8_t *request, size_t length,
                c703_pv_lookup lookup, void *context,
                uint8_t *reply, size_t capacity, size_t *written);
/* The caller must accept a streamConnectionID only once for each verified
 * connection; a restarted screen stream must not reuse the key and counter. */
int c703_pv_screen_key(const struct c703_pv *pv, uint64_t stream_connection_id,
                       uint8_t output[C703_AP_KEY]);
void c703_pv_close(struct c703_pv *pv);
bool c703_pv_control_ready(const struct c703_pv *pv);

struct c703_control {
    uint8_t rx_key[C703_AP_KEY], tx_key[C703_AP_KEY];
    uint64_t rx_counter, tx_counter;
    uint8_t record[C703_AP_CONTROL_MAX + C703_AP_CONTROL_OVERHEAD];
    size_t used;
    bool live, receive_only;
};
typedef int (*c703_control_plain_fn)(void *, const uint8_t *, size_t);

/* Start exactly once after writing M4 /pair-verify response in plaintext.
 * Subsequent records carry encrypted control messages. The callback borrows
 * plaintext until return, must not reenter the channel, and accepts it with
 * zero. A failed authentication or sink invalidates the channel. */
int c703_control_init(struct c703_control *control, struct c703_pv *verified);
/* Distinct event keys and counters; each verified session may open one event
 * channel. Never restart counters under the same negotiated keys. */
int c703_events_init(struct c703_control *events, struct c703_pv *verified);
/* Receive-only DataStream records use a separately negotiated seed. The
 * session must prevent collisions with other DataStream key identifiers. */
int c703_datastream_init(struct c703_control *, const struct c703_pv *, uint64_t seed);
int c703_control_feed(struct c703_control *control, const uint8_t *data, size_t size,
                       c703_control_plain_fn receive, void *context);
/* Seal one record, max 16 KiB. After success, send the complete output or
 * close the connection. Split larger plaintext upstream; never reuse a nonce.
 * Output cannot overlap the input or internal buffers. */
int c703_control_seal(struct c703_control *control, const uint8_t *data, size_t size,
                       uint8_t *out, size_t capacity, size_t *written);
void c703_control_close(struct c703_control *control);

#endif
