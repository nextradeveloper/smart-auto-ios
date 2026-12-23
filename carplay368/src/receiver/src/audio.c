/* SPDX-License-Identifier: GPL-3.0-only */
#define _POSIX_C_SOURCE 200809L
#ifdef __APPLE__
#define _DARWIN_C_SOURCE
#endif
#include "c703_audio.h"
#include "c703_net.h"

#include <errno.h>
#include <fcntl.h>
#include <sodium.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

enum { RTP_HEADER = 12, SHORT_NONCE = 8, TAG = 16, MAX_WIRE = 4096 };

static bool transient(void) {
    return errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK;
}

static int udp_socket(struct in_addr local, const char *interface_name, uint16_t *port) {
    const int fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) return -1;
    struct sockaddr_in address = {.sin_family = AF_INET, .sin_addr = local};
    socklen_t length = sizeof(address);
    if (fcntl(fd, F_SETFD, FD_CLOEXEC) || fcntl(fd, F_SETFL, O_NONBLOCK) ||
        c703_net_bind_interface(fd, interface_name, local) ||
        bind(fd, (struct sockaddr *)&address, length) ||
        getsockname(fd, (struct sockaddr *)&address, &length) || length != sizeof(address) ||
        !address.sin_port) {
        close(fd);
        return -1;
    }
    *port = ntohs(address.sin_port);
    return fd;
}

int c703_audio_open(struct c703_audio *audio, const struct c703_audio_sink_ops *sink, void *context,
                     unsigned rate, const uint8_t key[C703_AP_KEY], struct in_addr local,
                     struct in_addr peer, const char *interface_name, uint16_t *data, uint16_t *control) {
    if (!audio || audio->active || !sink || !sink->start || !sink->write || !sink->stop || !key ||
        (rate != 44100 && rate != 48000) || !local.s_addr || !peer.s_addr || !data || !control ||
        data == control) return -1;
    uint16_t data_port = 0, control_port = 0;
    int data_fd = udp_socket(local, interface_name, &data_port);
    if (data_fd < 0) return -1;
    int control_fd = udp_socket(local, interface_name, &control_port);
    if (control_fd < 0 || sink->start(context, rate)) {
        if (control_fd >= 0) close(control_fd);
        close(data_fd);
        return -1;
    }
    *audio = (struct c703_audio){.sink = sink, .sink_context = context, .peer = peer,
                                 .data = data_fd, .control = control_fd, .active = true};
    memcpy(audio->key, key, sizeof(audio->key));
    *data = data_port;
    *control = control_port;
    return 0;
}

void c703_audio_close(struct c703_audio *audio) {
    if (!audio || !audio->active) return;
    close(audio->data);
    close(audio->control);
    audio->sink->stop(audio->sink_context);
    sodium_memzero(audio, sizeof(*audio));
}

static uint32_t be32(const uint8_t *p) {
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}

static uint64_t le64(const uint8_t *p) {
    uint64_t value = 0;
    for (unsigned i = 0; i < SHORT_NONCE; ++i) value |= (uint64_t)p[i] << (8 * i);
    return value;
}

int c703_audio_receive(struct c703_audio *audio, bool play) {
    if (!audio || !audio->active) return -1;
    uint8_t wire[MAX_WIRE + 1], pcm[MAX_WIRE - RTP_HEADER - SHORT_NONCE - TAG];
    struct sockaddr_in from;
    socklen_t address_size = sizeof(from);
    ssize_t n = recvfrom(audio->data, wire, sizeof(wire), MSG_DONTWAIT,
                         (struct sockaddr *)&from, &address_size);
    if (n < 0) return transient() ? 0 : -1;
    if (!play || address_size != sizeof(from) || from.sin_family != AF_INET ||
        from.sin_addr.s_addr != audio->peer.s_addr || n > MAX_WIRE ||
        n <= RTP_HEADER + SHORT_NONCE + TAG || wire[0] != 0x80) return 0;
    size_t size = (size_t)n - RTP_HEADER - SHORT_NONCE - TAG;
    if (size % 4) return 0;
    const uint8_t *nonce_field = wire + (size_t)n - SHORT_NONCE;
    uint64_t counter = le64(nonce_field);
    uint64_t behind = audio->nonce - counter;
    if (audio->replay && counter <= audio->nonce &&
        (behind >= 64 || (audio->replay & (UINT64_C(1) << behind)))) return 0;

    uint8_t nonce[12] = {0};
    memcpy(nonce + 4, nonce_field, SHORT_NONCE);
    unsigned long long clear_size;
    if (crypto_aead_chacha20poly1305_ietf_decrypt(pcm, &clear_size, NULL, wire + RTP_HEADER,
                                                size + TAG, wire + 4, 8, nonce, audio->key) ||
        clear_size != size) return 0;
    const uint32_t timestamp = be32(wire + 4), source = be32(wire + 8);
    if (audio->replay && (source != audio->source || timestamp - audio->until > INT32_MAX)) {
        sodium_memzero(pcm, size);
        return 0;
    }
    if (!audio->replay || counter > audio->nonce) {
        uint64_t shift = counter - audio->nonce;
        audio->replay = (shift < 64 ? audio->replay << shift : 0) | 1;
        audio->nonce = counter;
    } else {
        audio->replay |= UINT64_C(1) << behind;
    }
    audio->source = source;
    audio->until = timestamp + (uint32_t)(size / 4);
    for (size_t i = 0; i < size; i += 2) {
        uint8_t high = pcm[i];
        pcm[i] = pcm[i + 1];
        pcm[i + 1] = high;
    }
    int result = audio->sink->write(audio->sink_context, pcm, size);
    sodium_memzero(pcm, size);
    return result;
}

void c703_audio_consume_control(const struct c703_audio *audio) {
    uint8_t discard[MAX_WIRE];
    if (audio && audio->active) (void)recv(audio->control, discard, sizeof(discard), MSG_DONTWAIT);
}

static int fd_start(void *context, unsigned rate) {
    const struct c703_audio_fd_sink *sink = context;
    if (!sink || sink->fd < 3 || rate != sink->sample_rate) return -1;
    struct sockaddr_storage peer;
    socklen_t length = sizeof(peer);
    if (getpeername(sink->fd, (struct sockaddr *)&peer, &length) || peer.ss_family != AF_UNIX)
        return -1;
    int type;
    length = sizeof(type);
    return !getsockopt(sink->fd, SOL_SOCKET, SO_TYPE, &type, &length) && type == SOCK_DGRAM ? 0 : -1;
}

static int fd_write(void *context, const uint8_t *data, size_t size) {
    const struct c703_audio_fd_sink *sink = context;
    ssize_t written = send(sink->fd, data, size, MSG_DONTWAIT);
    return written == (ssize_t)size || (written < 0 && transient()) ? 0 : -1;
}

static void fd_stop(void *context) { (void)context; }

const struct c703_audio_sink_ops c703_audio_fd_ops = {fd_start, fd_write, fd_stop};
