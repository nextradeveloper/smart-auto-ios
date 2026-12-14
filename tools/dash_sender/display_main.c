/* Linux host adapter. Only consumes projection navigation events on a pipe supplied by the
 * dashboard application. Never opens a hardware input device or reads other processes. */
#define _POSIX_C_SOURCE 200809L
#include "smartauto_display.h"
#include <errno.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

static uint32_t now_ms(void) {
    struct timespec t;
    if (clock_gettime(CLOCK_MONOTONIC, &t) != 0) exit(1);
    return (uint32_t)t.tv_sec * 1000u + (uint32_t)(t.tv_nsec / 1000000);
}

static uint16_t positive_id(const char *s) {
    if (*s < '1' || *s > '9') return 0;
    char *end;
    errno = 0;
    unsigned long value = strtoul(s, &end, 10);
    return errno || *end || value > UINT16_MAX ? 0 : (uint16_t)value;
}

static int process(sa_display *d, char *line, int controls) {
    static const char *const names[] = {"MOD", "SET", "OK", "UP", "DOWN", "LEFT", "RIGHT"};
    uint32_t now = now_ms();
    if (!strcmp(line, "READY")) sa_display_source(d, SA_READY, now);
    else if (!strcmp(line, "WAITING")) sa_display_source(d, SA_WAITING, now);
    else if (!strcmp(line, "UNSUPPORTED")) sa_display_source(d, SA_UNSUPPORTED, now);
    else {
        int edge = !strncmp(line, "EDGE ", 5);
        if (!edge && strncmp(line, "PRESS ", 6)) return 0;
        char *id = line + (edge ? 5 : 6), *end;
        if (*id < '0' || *id > '9') return 0;
        errno = 0;
        unsigned long number = strtoul(id, &end, 10);
        if (errno || number > UINT32_MAX || *end != ' ') return 0;
        char *key = end + 1, *gesture = strchr(key, ' ');
        if (!gesture) return 0;
        *gesture++ = 0;
        if (edge) {
            if (strcmp(gesture, "DOWN") && strcmp(gesture, "UP")) return 0;
        } else if (strcmp(gesture, "SHORT") && strcmp(gesture, "LONG")) return 0;
        if (controls) {
            uint16_t code = positive_id(key);
            if (!code) return 0;
            if (edge)
                sa_display_control_edge(d, code, *gesture == 'D' ? SA_PRESSED : SA_RELEASED, (uint32_t)number, now);
            else
                sa_display_control_press(d, code, *gesture == 'S' ? SA_SHORT : SA_LONG, (uint32_t)number, now);
            return 1;
        }
        for (int i = 0; i < SA_KEY_COUNT; ++i) {
            if (!strcmp(key, names[i])) {
                if (edge)
                    sa_display_edge(d, (sa_key)i, *gesture == 'D' ? SA_PRESSED : SA_RELEASED, (uint32_t)number, now);
                else
                    sa_display_press(d, (sa_key)i, *gesture == 'S' ? SA_SHORT : SA_LONG, (uint32_t)number, now);
                return 1;
            }
        }
        return 0;
    }
    return 1;
}

static int run(sa_display *d, int controls) {
    char line[64], input[256];
    size_t used = 0;
    struct pollfd source = {STDIN_FILENO, POLLIN, 0};
    while (sa_display_poll(d, now_ms())) {
        int count = poll(&source, 1, 40);
        if (count < 0 && errno == EINTR) continue;
        if (count < 0 || (source.revents & (POLLNVAL | POLLERR))) return 1;
        if (!count) continue;
        ssize_t size = read(STDIN_FILENO, input, sizeof input);
        if (size < 0 && errno == EINTR) continue;
        if (size <= 0) return size == 0 && used == 0 ? 0 : 1;
        for (ssize_t i = 0; i < size; ++i) {
            char c = input[i];
            if (c == '\n') {
                line[used] = 0;
                if (!process(d, line, controls)) return 1;
                used = 0;
            } else {
                if (used >= sizeof line - 1 || c < 32 || c > 126) return 1;
                line[used++] = c;
            }
        }
    }
    return 1;
}

int main(int argc, char **argv) {
    static const char *const models[SA_MODEL_COUNT] = {
        "368G", "368G-ETC-2026", "368D", "368K", "368E-ETC", "703F", "350D", "350E", "150X"
    };
    int controls = (argc == 8 || argc == 11) && !strcmp(argv[4], "--controls");
    if ((argc != 4 && !controls) || isatty(STDIN_FILENO)) {
        fputs("Expected a host event pipe and arguments MODEL LOCAL_IPV4 PHONE_IPV4 [--controls LAYOUT ID_A ID_B [ID_C ID_D ID_E]].\n", stderr);
        return 2;
    }
    int index = 0;
    while (index < SA_MODEL_COUNT && strcmp(models[index], argv[1])) ++index;
    if (index == SA_MODEL_COUNT) return 2;
    uint16_t codes[5] = {0};
    size_t count = controls ? (size_t)argc - 6 : 0;
    for (size_t i = 0; i < count; ++i) codes[i] = positive_id(argv[i + 6]);
    sa_display *d = controls
        ? sa_display_create_controls((sa_model)index, argv[2], argv[3], 7790,
                                     positive_id(argv[5]), codes, count)
        : sa_display_create((sa_model)index, argv[2], argv[3], 7790);
    if (!d) { fputs("Display stream unavailable.\n", stderr); return 1; }
    int result = run(d, controls);
    sa_display_destroy(d);
    return result;
}
