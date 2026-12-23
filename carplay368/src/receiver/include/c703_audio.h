/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_AUDIO_H
#define C703_AUDIO_H

#include "c703_airplay.h"
#include <netinet/in.h>

enum {
    C703_AUDIO_MAIN = 100,
    C703_AUDIO_LPCM_44100 = 0x800,
    C703_AUDIO_LPCM_48000 = 0x8000,
    C703_AUDIO_LPCM_FORMATS = C703_AUDIO_LPCM_44100 | C703_AUDIO_LPCM_48000,
};

/* Return 0 for success, or a negative value to decline/stop audio. The write
 * callback must not block. Each buffer holds complete stereo S16LE frames.
 * A full sink may drop a buffer and return success. */
struct c703_audio_sink_ops {
    int (*start)(void *, unsigned sample_rate);
    int (*write)(void *, const uint8_t *, size_t);
    void (*stop)(void *);
};

/* Caller owns a connected, private Unix datagram descriptor. One message
 * carries one PCM packet. The consumer knows this fixed sample rate. */
struct c703_audio_fd_sink { int fd; unsigned sample_rate; };
extern const struct c703_audio_sink_ops c703_audio_fd_ops;

struct c703_audio {
    const struct c703_audio_sink_ops *sink;
    void *sink_context;
    struct in_addr peer;
    uint8_t key[C703_AP_KEY];
    uint64_t nonce, replay;
    uint32_t until, source;
    int data, control;
    bool active;
};

int c703_audio_open(struct c703_audio *, const struct c703_audio_sink_ops *, void *, unsigned sample_rate,
                     const uint8_t key[C703_AP_KEY], struct in_addr local, struct in_addr peer,
                     const char *interface_name, uint16_t *data_port, uint16_t *control_port);
/* Nonblocking and bounded to one datagram. Wrong peer, malformed packet,
 * authentication failure and replay are discarded without output. */
int c703_audio_receive(struct c703_audio *, bool play);
void c703_audio_consume_control(const struct c703_audio *);
void c703_audio_close(struct c703_audio *);

#endif
