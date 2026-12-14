#include "smartauto_display.h"
#include <stdlib.h>
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <ws2tcpip.h>
typedef SOCKET channel;
typedef int address_length;
#define INVALID INVALID_SOCKET
#define release_socket closesocket
static int nonblocking(channel fd) { u_long yes = 1; return ioctlsocket(fd, FIONBIO, &yes) == 0; }
static int would_block(void) { return WSAGetLastError() == WSAEWOULDBLOCK; }
#define SEND_FLAGS 0
#else
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <sys/socket.h>
#include <unistd.h>
typedef int channel;
typedef socklen_t address_length;
#define INVALID (-1)
#define release_socket close
static int nonblocking(channel fd) {
    int flags = fcntl(fd, F_GETFL, 0);
    return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0;
}
static int would_block(void) { return errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR; }
#define SEND_FLAGS MSG_NOSIGNAL
#endif

/* CarPlay, status and diagnostics can have simultaneous subscriptions from one phone. */
enum { SUBSCRIBERS = 4 };
typedef struct { channel fd; sa_buttons stream; int held; } subscriber;
struct sa_display {
    channel listener;
    uint16_t port;
    struct in_addr phone;
    sa_model model;
    uint16_t layout, controls[5];
    size_t control_count;
    sa_source_state state;
    int has_id;
    uint32_t last_id;
    unsigned held;
    uint32_t down_at;
    subscriber clients[SUBSCRIBERS];
};

static void drop(subscriber *client) {
    if (client->fd != INVALID) release_socket(client->fd);
    client->fd = INVALID;
    client->held = 0;
    sa_buttons_close(&client->stream);
}

/* Do not block the display or replay old commands after reconnect. */
static int transmit(void *context, const char *record, size_t size) {
    subscriber *client = context;
    if (send(client->fd, record, (int)size, SEND_FLAGS) == (int)size) return 1;
    drop(client);
    return 0;
}

static int private_address(uint32_t a) {
    return (a >> 24) == 10 || (a >> 20) == 0xac1 || (a >> 16) == 0xc0a8;
}

sa_display *sa_display_create(sa_model model, const char *local, const char *phone, uint16_t port) {
    struct sockaddr_in addr = {0};
    struct in_addr peer;
    if ((unsigned)model >= SA_MODEL_COUNT || !local || !phone) return NULL;
    if (inet_pton(AF_INET, local, &addr.sin_addr) != 1 || inet_pton(AF_INET, phone, &peer) != 1) return NULL;
    uint32_t host = ntohl(addr.sin_addr.s_addr), remote = ntohl(peer.s_addr);
    if (!(host == INADDR_LOOPBACK && remote == INADDR_LOOPBACK) &&
        !(private_address(host) && private_address(remote) && host != remote)) return NULL;
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    channel fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (fd == INVALID) return NULL;
    address_length len = sizeof addr;
    if (!nonblocking(fd) || bind(fd, (struct sockaddr *)&addr, len) != 0 ||
        getsockname(fd, (struct sockaddr *)&addr, &len) != 0 || listen(fd, SUBSCRIBERS) != 0) {
        release_socket(fd);
        return NULL;
    }
    sa_display *d = calloc(1, sizeof *d);
    if (!d) { release_socket(fd); return NULL; }
    d->listener = fd;
    d->port = ntohs(addr.sin_port);
    d->model = model;
    d->phone = peer;
    d->state = SA_WAITING;
    for (int i = 0; i < SUBSCRIBERS; i++) d->clients[i].fd = INVALID;
    return d;
}

sa_display *sa_display_create_controls(sa_model model, const char *local, const char *phone,
                                       uint16_t port, uint16_t layout, const uint16_t *codes, size_t count) {
    if (!sa_buttons_valid_controls(model, layout, codes, count)) return NULL;
    sa_display *d = sa_display_create(model, local, phone, port);
    if (d) {
        d->layout = layout;
        d->control_count = count;
        for (size_t i = 0; i < count; ++i) d->controls[i] = codes[i];
    }
    return d;
}

uint16_t sa_display_port(const sa_display *d) { return d ? d->port : 0; }

int sa_display_poll(sa_display *d, uint32_t now) {
    if (!d) return 0;
    for (int i = 0; i < SUBSCRIBERS; i++) {
        subscriber *client = &d->clients[i];
        if (client->fd == INVALID) continue;
        /* One way only. EOF, errors and any inbound bytes terminate the subscription. */
        char byte;
        if (recv(client->fd, &byte, 1, MSG_PEEK) >= 0 || !would_block()) drop(client);
        else sa_buttons_tick(&client->stream, now);
    }
    for (int n = 0; n < SUBSCRIBERS; n++) {
        struct sockaddr_in peer = {0};
        address_length len = sizeof peer;
        channel fd = accept(d->listener, (struct sockaddr *)&peer, &len);
        if (fd == INVALID) return would_block();
        int i = 0;
        while (i < SUBSCRIBERS && d->clients[i].fd != INVALID) ++i;
        if (i == SUBSCRIBERS || peer.sin_addr.s_addr != d->phone.s_addr || !nonblocking(fd)) {
            release_socket(fd);
            continue;
        }
        subscriber *client = &d->clients[i];
        client->fd = fd;
        int opened = d->layout
            ? sa_buttons_open_controls(&client->stream, d->model, transmit, client, now,
                                       d->layout, d->controls, d->control_count)
            : sa_buttons_open(&client->stream, d->model, transmit, client, now);
        if (opened) sa_buttons_state(&client->stream, d->state, now);
        else drop(client);
    }
    return 1;
}

void sa_display_source(sa_display *d, sa_source_state state, uint32_t now) {
    if (!d) return;
    d->state = (unsigned)state <= SA_UNSUPPORTED ? state : SA_UNSUPPORTED;
    if (d->state != SA_READY) d->held = 0;
    for (int i = 0; i < SUBSCRIBERS; i++) {
        if (d->state != SA_READY) d->clients[i].held = 0;
        sa_buttons_state(&d->clients[i].stream, d->state, now);
    }
}

/* Consume the ID even with no subscribers or without focus. A later subscriber
 * must never see a command from before the connection. */
static int accept_event(sa_display *d, sa_key key, uint32_t id) {
    if (!d || !sa_buttons_accepts_key(d->model, key)) return 0;
    if (d->has_id && (id == d->last_id || id - d->last_id >= 0x80000000u)) return 0;
    d->has_id = 1;
    d->last_id = id;
    return d->state == SA_READY;
}

static int edge_slot(sa_display *d, sa_key key, sa_edge edge, uint32_t id, uint32_t now) {
    enum { MIN_PRESS_MS = 20, HOLD_MS = 600, MAX_PRESS_MS = 10000 };
    if ((unsigned)edge > SA_PRESSED || !accept_event(d, key, id)) return 0;
    unsigned mask = 1u << key;
    if (edge == SA_PRESSED) {
        if (d->held & mask) return 0;
        for (int i = 0; i < SUBSCRIBERS; i++)
            d->clients[i].held = !d->held && d->clients[i].fd != INVALID;
        d->held |= mask;
        d->down_at = now;
        return 0;
    }
    if (!(d->held & mask)) return 0;
    d->held &= ~mask;
    uint32_t duration = now - d->down_at;
    int delivered = 0;
    for (int i = 0; i < SUBSCRIBERS; i++) {
        subscriber *client = &d->clients[i];
        if (client->held && duration >= MIN_PRESS_MS && duration <= MAX_PRESS_MS)
            delivered += sa_buttons_press(&client->stream, key, duration >= HOLD_MS ? SA_LONG : SA_SHORT, id, now);
        client->held = 0;
    }
    return delivered;
}

static int press_slot(sa_display *d, sa_key key, sa_press press, uint32_t id, uint32_t now) {
    if ((unsigned)press > SA_LONG || !accept_event(d, key, id) || d->held) return 0;
    int delivered = 0;
    for (int i = 0; i < SUBSCRIBERS; i++)
        delivered += sa_buttons_press(&d->clients[i].stream, key, press, id, now);
    return delivered;
}

int sa_display_edge(sa_display *d, sa_key key, sa_edge edge, uint32_t id, uint32_t now) {
    return d && !d->layout ? edge_slot(d, key, edge, id, now) : 0;
}

int sa_display_press(sa_display *d, sa_key key, sa_press press, uint32_t id, uint32_t now) {
    return d && !d->layout ? press_slot(d, key, press, id, now) : 0;
}

static sa_key control_slot(const sa_display *d, uint16_t code) {
    if (d && d->layout) {
        size_t first = d->control_count == 5 ? SA_OK : SA_MOD;
        for (size_t i = 0; i < d->control_count; ++i)
            if (code == d->controls[i]) return (sa_key)(first + i);
    }
    return SA_KEY_COUNT;
}

int sa_display_control_edge(sa_display *d, uint16_t code, sa_edge edge, uint32_t id, uint32_t now) {
    return edge_slot(d, control_slot(d, code), edge, id, now);
}

int sa_display_control_press(sa_display *d, uint16_t code, sa_press press, uint32_t id, uint32_t now) {
    return press_slot(d, control_slot(d, code), press, id, now);
}

void sa_display_destroy(sa_display *d) {
    if (!d) return;
    for (int i = 0; i < SUBSCRIBERS; i++) drop(&d->clients[i]);
    release_socket(d->listener);
    free(d);
}
