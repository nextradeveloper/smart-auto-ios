/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_RTSP_H
#define C703_RTSP_H

#include "c703_airplay.h"

enum {
    C703_RTSP_HEADER = 16384, C703_RTSP_BODY = 65536, C703_RTSP_SKIP = 16 * 1024 * 1024,
    C703_RTSP_MAIN_SCREEN = 110, C703_RTSP_DATA_STREAM = 130
};
struct c703_rtsp_request {
    char method[24], target[1024];
    uint32_t cseq;
    bool rtsp, response, sequenced; /* sequenced: it has a CSeq, which the answer repeats */
    unsigned status;
    const uint8_t *body;
    size_t length, skipped;         /* skipped: so much was there instead, too large to be kept */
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
 * Only recognizes Content-Length, not chunked bodies. Only the first line and
 * the lines that say how long a message is have to be understood: a phone puts
 * its name, as its owner wrote it, into the header, and a later iOS may say
 * more. Callback arguments are borrowed until return. Errors invalidate the
 * parser. No socket or file I/O. */
int c703_rtsp_init(struct c703_rtsp_parser *, uint8_t *body_storage, size_t capacity);
int c703_rtsp_feed(struct c703_rtsp_parser *, const uint8_t *, size_t,
                    c703_rtsp_request_fn, void *);
/* The target is this path, or a URL that ends in it. */
bool c703_rtsp_path(const struct c703_rtsp_request *, const char *path);

struct c703_rtsp_ports { uint16_t timing, event, keepalive; };
struct c703_rtsp_media_ops {
    /* The owner binds listeners only on the selected AP, ties them to the
     * verified iPhone, and returns the actual bound ports. Copies borrowed
     * key bytes before returning. Zero means success. */
    int (*open_base)(void *, uint16_t peer_timing, bool keepalive, struct c703_rtsp_ports *);
    int (*open_screen)(void *, const uint8_t key[C703_AP_KEY], uint16_t *);
    void (*close)(void *);
    int (*open_tunnel)(void *, uint16_t *);
    /* The phone ended the screen stream, or begins it anew with other keys. */
    void (*close_screen)(void *);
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
    uint64_t tunnel_seed;
    unsigned tunnels, screens;      /* so many were opened */
    struct c703_rtsp_ports ports;
    bool base, screen, audio, tunnel, tunnel_enabled, handoff_requested, recording, closed, teardown;
    /* For the log: the last answer, and what the phone's command was. */
    unsigned status;
    size_t length;
    const char *command;
};

/* Start after Pair Verify/M4 and use with decrypted plaintext only.
 * Scope: session setup, one main H.264 screen, optional stereo LPCM,
 * RECORD, feedback and teardown. Unsupported streams are omitted, and what
 * it does not know it answers with an empty 200, as DiPlay does: an iPhone
 * ends the session over a refusal, not over an answer without a meaning.
 * The owner calls close as well on EOF, timeout and write failure. */
int c703_rtsp_session_init(struct c703_rtsp_session *, const struct c703_pv *,
                            const struct c703_rtsp_media_ops *, void *);
int c703_rtsp_respond(struct c703_rtsp_session *, const struct c703_rtsp_request *,
                       uint8_t *out, size_t capacity, size_t *written);
void c703_rtsp_stop_audio(struct c703_rtsp_session *);
void c703_rtsp_close(struct c703_rtsp_session *);

#endif
