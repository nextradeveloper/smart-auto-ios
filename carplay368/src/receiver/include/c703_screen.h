/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_SCREEN_H
#define C703_SCREEN_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define C703_SCREEN_HEADER 128u
#define C703_SCREEN_KEY 32u
#define C703_SCREEN_TAG 16u
#define C703_SCREEN_MAX_BODY (8u * 1024u * 1024u)
#define C703_SCREEN_SETTINGS 1024u

typedef enum { C703_SCREEN_CONFIG, C703_SCREEN_FRAME } c703_screen_kind;
enum { C703_SCREEN_INVALID = -1, C703_SCREEN_AUTH = -2, C703_SCREEN_SINK = -3 };

/* Zero from the callback accepts the item. The borrowed buffer holds Annex B
 * until the callback returns. Use one owner, no reentry and no blocking work
 * on a display thread. The first video item after configuration is an IDR. */
typedef int (*c703_screen_output)(void *context, c703_screen_kind kind, bool idr,
                                 uint64_t sender_ns, const uint8_t *data, size_t size);

typedef struct {
    uint8_t header[C703_SCREEN_HEADER];
    uint8_t key[C703_SCREEN_KEY];
    uint8_t *body;
    size_t capacity, header_used, body_used, body_size;
    uint64_t counter;
    unsigned length_size;
    bool live;
    /* The settings go out right before the whole picture they are for, and
     * again only if they change or something was lost. */
    uint8_t settings[C703_SCREEN_SETTINGS];
    size_t settings_size;
    bool configured;
    bool lost;                      /* a whole picture is needed */
    uint64_t total;                 /* bytes received */
    c703_screen_output output;
    void *context;
} c703_screen;

/* Feed bytes only from the peer selected by an authenticated CarPlay control
 * session. Its distinct screen-stream key comes from the caller. Config is
 * sent clear by the peer. This implementation negotiates H.264 only.
 * Caller provides 1 reusable body buffer, sets the read/idle deadline, and
 * calls close on teardown. Do not reuse a stream key with a reset counter.
 * What is not a picture is passed over. Only a stream that is no longer
 * understood ends: a wrong tag, a size out of bounds, or the output's word.
 * Object, key, storage and input bytes must not alias each other.
 */
int c703_screen_init(c703_screen *screen, const uint8_t key[C703_SCREEN_KEY],
                      uint8_t *storage, size_t capacity, c703_screen_output output,
                      void *context);
int c703_screen_feed(c703_screen *screen, const uint8_t *data, size_t size);
/* EOF must be on a message boundary; either way all pending data is discarded. */
int c703_screen_end(c703_screen *screen);
void c703_screen_close(c703_screen *screen);

#endif
