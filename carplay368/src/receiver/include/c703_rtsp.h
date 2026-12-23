/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_RTSP_H
#define C703_RTSP_H

#include "c703_airplay.h"

enum {
    C703_RTSP_HEADER = 4096, C703_RTSP_BODY = 65536,
    C703_RTSP_MAIN_SCREEN = 110, C703_RTSP_DATA_STREAM = 130
};
struct c703_rtsp_request {
    char method[24], target[1024];
    uint32_t cseq;
    bool rtsp, response;
    unsigned status;
    const uint8_t *body;
    size_t length;
};
struct c703_rtsp_parser {
    uint8_t header[C703_RTSP_HEADER];
    uint8_t *body;
    size_t h_used, b_used, capacity;
    bool ready, failed, allow_response;
    struct c703_rtsp_request request;
};
typedef int (*c703_rtsp_request_fn)(void *, const struct c703_rtsp_request *);

/* Use one parser per transport mode; do not span the M4 encryption switch.
 * Only recognizes Content-Length, not chunked bodies. Callback arguments are
 * borrowed until return. Errors invalidate the parser. No socket or file I/O. */
int c703_rtsp_init(struct c703_rtsp_parser *, uint8_t *body_storage, size_t capacity);
int c703_rtsp_feed(struct c703_rtsp_parser *, const uint8_t *, size_t,
                    c703_rtsp_request_fn, void *);

struct c703_rtsp_ports { uint16_t timing, event, keepalive; };
struct c703_rtsp_media_ops {
    /* The owner binds listeners only on the selected AP, ties them to the
     * verified iPhone, and returns the actual bound ports. Copies borrowed
     * key bytes before returning. Zero means success. */
    int (*open_base)(void *, uint16_t peer_timing, bool keepalive, struct c703_rtsp_ports *);
    int (*open_screen)(void *, const uint8_t key[C703_AP_KEY], uint16_t *);
    void (*close)(void *);
    int (*open_tunnel)(void *, uint16_t *);
};
struct c703_rtsp_audio_ops {
    int (*open)(void *, const uint8_t key[C703_AP_KEY], unsigned sample_rate,
                uint16_t *data_port, uint16_t *control_port);
    void (*close)(void *);
};
struct c703_rtsp_session {
    const struct c703_pv *pair;
    const struct c703_rtsp_media_ops *ops;
    void *context;
    const struct c703_rtsp_audio_ops *audio_ops;
    void *audio_context;
    uint64_t audio_ids[64];
    size_t audio_count;
    uint32_t audio_formats;
    uint64_t screen_id, tunnel_seed;
    bool base, screen, audio, tunnel, tunnel_enabled, handoff_requested, recording, closed, teardown;
};

/* Start after Pair Verify/M4 and use with decrypted plaintext only.
 * Scope: session setup, one main H.264 screen, optional stereo LPCM,
 * RECORD, feedback and teardown. Unsupported streams are omitted.
 * The owner calls close as well on EOF, timeout and write failure. */
int c703_rtsp_session_init(struct c703_rtsp_session *, const struct c703_pv *,
                            const struct c703_rtsp_media_ops *, void *);
int c703_rtsp_respond(struct c703_rtsp_session *, const struct c703_rtsp_request *,
                       uint8_t *out, size_t capacity, size_t *written);
void c703_rtsp_stop_audio(struct c703_rtsp_session *);
void c703_rtsp_close(struct c703_rtsp_session *);

#endif
