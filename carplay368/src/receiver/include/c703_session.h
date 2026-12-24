/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_SESSION_H
#define C703_SESSION_H
#include "c703_net.h"
#include "c703_audio.h"
#include "c703_hid.h"
#include "c703_setup.h"
#include "c703_mfi_v3.h"
#include <stdatomic.h>

typedef int (*c703_tunnel_send)(void *connection, const uint8_t *bytes, size_t size);
struct c703_tunnel_ops {
    /* All callbacks run on the session thread. The sender is valid from
     * entry to start until stop, and can only be used on that thread. Use
     * zero for success. Receive data is borrowed until the callback returns. */
    int (*start)(void *context, c703_tunnel_send, void *connection);
    int (*receive)(void *context, const uint8_t *bytes, size_t size);
    void (*stop)(void *context);
    /* Optional link watchdog, in monotonic milliseconds. tick returns the
     * next absolute deadline or UINT64_MAX. Called with a live sender. */
    int (*tick)(void *context, uint64_t now, uint64_t *deadline);
    void (*handoff)(void *context);
};

struct c703_hid_source {
    /* A pollable local source. next returns one action, 0 for none or a
     * negative value on permanent failure. The callback must not block. */
    int fd;
    int (*next)(void *, enum c703_hid_action *);
    void *context;
};

/* Diagnostic outcomes only. They never replace the existing AP result code
 * or expose request bodies, peer identities or cryptographic material. */
enum c703_session_stop_reason {
    C703_SESSION_STOP_NONE,
    C703_SESSION_STOP_INVALID,
    C703_SESSION_STOP_INITIALIZATION,
    C703_SESSION_STOP_CANCELLED,
    C703_SESSION_STOP_HANDSHAKE_DEADLINE,
    C703_SESSION_STOP_IDLE_DEADLINE,
    C703_SESSION_STOP_POLL,
    C703_SESSION_STOP_CONTROL_EOF,
    C703_SESSION_STOP_CONTROL_IO,
    C703_SESSION_STOP_CONTROL_WRITE,
    C703_SESSION_STOP_SETUP_REJECTED,
    C703_SESSION_STOP_VERIFY_REJECTED,
    C703_SESSION_STOP_AUTH_SETUP_REJECTED,
    C703_SESSION_STOP_CONTROL_RECORD,
    C703_SESSION_STOP_RTSP_PARSE,
    C703_SESSION_STOP_RTSP_HANDLER,
    C703_SESSION_STOP_RTSP_CLOSED,
    C703_SESSION_STOP_EVENT_EOF,
    C703_SESSION_STOP_EVENT_IO,
    C703_SESSION_STOP_EVENT_WRITE,
    C703_SESSION_STOP_EVENT_RECORD,
    C703_SESSION_STOP_EVENT_PARSE,
    C703_SESSION_STOP_MEDIA,
    C703_SESSION_STOP_TIMING,
    C703_SESSION_STOP_TUNNEL,
    C703_SESSION_STOP_TUNNEL_EOF,
    C703_SESSION_STOP_TUNNEL_RECORD,
    C703_SESSION_STOP_TUNNEL_DEADLINE,
    C703_SESSION_STOP_HID,
    C703_SESSION_STOP_TEARDOWN,
    C703_SESSION_STOP_NO_PICTURE,
    C703_SESSION_STOP_UNKNOWN,
    C703_SESSION_STOP_REASON_COUNT
};
const char *c703_session_stop_name(enum c703_session_stop_reason);

/* What an owner on another thread can see of a running session. */
struct c703_session_pulse {
    atomic_bool verified;                   /* the two know each other: the connection is encrypted */
    atomic_uint_least64_t heard_ms;         /* when the phone last said something, monotonic */
};

struct c703_session_config {
    struct in_addr local, peer;
    const char *interface_name;
    const uint8_t *receiver_id, *signing_key;
    size_t receiver_id_size;
    c703_pv_lookup lookup;
    c703_setup_commit_fn save;
    void *pair_context;
    /* NULL for normal use. Set only for a user-authorized, one-peer iAP2
     * enrollment window. Caller handles attempt limits across connections. */
    const char *setup_pin;
    const uint8_t *info_plist;
    size_t info_plist_size;
    uint8_t *screen_buffer;
    size_t screen_capacity;
    c703_screen_output on_screen;
    void *screen_context;
    /* Optional, consumed on the session thread only when encrypted events
     * are available. Decoder overload can request a new reference chain. */
    bool (*take_keyframe_request)(void *screen_context);
    /* Optional: has a picture worth showing come? Asked for again and again
     * until then; a session that never has one ends (NO_PICTURE). */
    bool (*screen_seen)(void *screen_context);
    /* Optional: the phone sends no more pictures for now, but the session goes on. */
    void (*screen_ended)(void *context);
    const struct c703_audio_sink_ops *audio_ops;
    void *audio_context;
    uint32_t audio_formats;
    const struct c703_hid_source *hid;
    /* How long the phone may say nothing: until RECORD, and after it. What
     * counts is a complete control/event/tunnel message or bytes on the screen
     * stream. UDP keepalive does not. */
    uint32_t handshake_ms, idle_ms;
    struct c703_session_pulse *pulse;       /* optional */
    /* Optional, 0 for none: where more connections of the same phone come in. Until one of them
     * is verified the newest counts. It stays the caller's. */
    int listener;
    /* Optional MFi v3 for the already-verified encrypted /auth-setup.
     * The receiver checks that iAP2 used the same credential and signer. */
    const c703_mfi_identity *mfi;
    /* Supply all callbacks to accept Wi-Fi iAP2 DataStream SETUP. */
    const struct c703_tunnel_ops *tunnel_ops;
    void *tunnel_context;
    /* Optional, once at session return on its session thread. The AP result
     * remains unchanged. A callback is distinct from no session having run. */
    void (*on_stop)(void *context, enum c703_session_stop_reason, int result);
    void *stop_context;                     /* that of screen_ended too */
};

/* Owns and closes a connected TCP fd. Validates both endpoint addresses
 * against the selected AP and iAP2-authorized peer. One bounded session:
 * plaintext setup/verify, encrypted RTSP, same-peer media and teardown.
 * A refused pairing step is answered so and may be tried again on the same
 * connection. The end of the screen or iAP2 stream ends only that stream.
 * This function does not listen, announce itself, or persist keys.
 * Returned success is an orderly TEARDOWN, not proof of display output.
 * The owner stops rendering and clears pairing-window state on return.
 * UDP timing and one encrypted event channel are owned by this session.
 * Pass an MFi identity only after completing this peer's iAP2 handoff.
 * Inbound events are acknowledged but no vehicle actions are dispatched. */
int c703_session_run(int fd, const struct c703_session_config *);
/* A readable/closed cancellation descriptor ends control and all owned
 * media sockets. The descriptor itself remains owned by the caller. */
int c703_session_run_interruptible(int fd, const struct c703_session_config *, int cancel_fd);
#endif
