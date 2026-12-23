/* SPDX-License-Identifier: AGPL-3.0-or-later */
/* The H.264 decoding for fake_cedar.c, with libavcodec.
 *   gcc -O2 h264d368.c -lavcodec -lavutil -lpthread -o h264d368
 * With a file name it also appends every picture it decodes to that file, as I420. */
#include "fake_cedar.h"
#include <libavcodec/avcodec.h>
#include <pthread.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

static FILE *copy;

static bool all(int fd, void *data, size_t size, bool out) {
    char *p = data;
    while (size) {
        const ssize_t n = out ? send(fd, p, size, MSG_NOSIGNAL) : recv(fd, p, size, 0);
        if (n <= 0) return false;
        p += n;
        size -= (size_t)n;
    }
    return true;
}

static void *serve(void *argument) {
    const int fd = (int)(intptr_t)argument;
    AVCodecContext *c = avcodec_alloc_context3(avcodec_find_decoder(AV_CODEC_ID_H264));
    AVPacket *packet = av_packet_alloc();
    AVFrame *f = av_frame_alloc();
    c->thread_count = 1;
    c->flags |= AV_CODEC_FLAG_LOW_DELAY;
    if (avcodec_open2(c, NULL, NULL)) abort();
    uint32_t size;
    bool settings = true;
    while (all(fd, &size, 4, false)) {
        uint8_t *data = calloc(1, size + AV_INPUT_BUFFER_PADDING_SIZE);
        if (!data || !all(fd, data, size, false)) { free(data); break; }
        packet->data = data;
        packet->size = (int)size;
        const int sent = avcodec_send_packet(c, packet), got = sent ? sent : avcodec_receive_frame(c, f);
        free(data);
        if (settings) { settings = false; continue; }
        struct fake_picture h = {0};
        if (!got) h = (struct fake_picture){f->width, f->height, f->color_range == AVCOL_RANGE_JPEG, (int)f->colorspace};
        if (!all(fd, &h, sizeof(h), true)) break;
        for (int plane = 0; !got && plane < 3; ++plane) {
            const int w = plane ? (f->width + 1) / 2 : f->width, rows = plane ? (f->height + 1) / 2 : f->height;
            for (int y = 0; y < rows; ++y) {
                if (copy) fwrite(f->data[plane] + y * f->linesize[plane], 1, (size_t)w, copy);
                if (!all(fd, f->data[plane] + y * f->linesize[plane], (size_t)w, true)) break;
            }
        }
        if (copy) fflush(copy);
    }
    av_frame_free(&f);
    av_packet_free(&packet);
    avcodec_free_context(&c);
    close(fd);
    return NULL;
}

int main(int argc, char **argv) {
    struct sockaddr_un a = {.sun_family = AF_UNIX};
    strcpy(a.sun_path + 1, FAKE_CEDAR_SOCKET);
    const int listener = socket(AF_UNIX, SOCK_STREAM, 0);
    if (bind(listener, (struct sockaddr *)&a, (socklen_t)(sizeof(a.sun_family) + 1 + strlen(FAKE_CEDAR_SOCKET))) ||
        listen(listener, 4)) { perror("h264d368"); return 1; }
    if (argc > 1) copy = fopen(argv[1], "ab");
    for (;;) {
        const int fd = accept(listener, NULL, NULL);
        pthread_t t;
        if (fd >= 0 && !pthread_create(&t, NULL, serve, (void *)(intptr_t)fd)) pthread_detach(t);
    }
}
