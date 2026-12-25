/* SPDX-License-Identifier: GPL-3.0-only */
#define _POSIX_C_SOURCE 200809L
#include "c703_wireless.h"
#include "c703_discovery.h"
#include "c703_h4.h"
#include "c703_trace.h"
#include "c703_usb_hci.h"
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <sodium.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

struct runtime_tunnel {
    const c703_bootstrap *bootstrap;
    c703_radio *radio;
    int ready_fd;
    bool handoff, notified;
};

struct media {
    struct c703_session_config cfg;
    int control, cancel_fd, completion_fd;
    int result;
};

struct platform_stream {
    int fd;
    c703_radio radio;
    uint8_t output[(C703_LINK_WINDOW + 1) * C703_LINK_FRAME_MAX];
    size_t written, size;
};

struct bluetooth {
    c703_usb_hci *usb;
    c703_h4 *h4;
    c703_hci *hci;
    struct platform_stream *stream;
};

enum bluetooth_transport { BT_USB, BT_H4, BT_RFCOMM };

/* A phone that is asked to start CarPlay may first have to ask its owner, or to change its Wi-Fi.
 * What it was asked before that it may have dropped by then. */
enum { SETUP_MAX_MS = 180000, START_AGAIN_MS = 10000, HANG_UP_MS = 1000 };

struct hci_receive {
    c703_hci *hci;
    uint64_t now;
};

static uint64_t now_ms(void) {
    struct timespec time;
    if (clock_gettime(CLOCK_MONOTONIC, &time)) return UINT64_MAX;
    return (uint64_t)time.tv_sec * 1000u + (uint64_t)time.tv_nsec / 1000000u;
}

static bool tunnel_endpoint_ready(void *context, const c703_endpoint *endpoint) {
    const struct runtime_tunnel *t = context;
    return t->radio && endpoint == t->bootstrap->endpoint;
}

static int runtime_start(void *context, c703_tunnel_send send, void *connection) {
    struct runtime_tunnel *t = context;
    t->radio = calloc(1, sizeof(*t->radio));
    if (!t->radio) return C703_AP_SINK;
    const uint64_t now = now_ms();
    if (now > UINT64_MAX - 15000) return C703_AP_SINK;
    c703_bootstrap boot = *t->bootstrap;
    boot.context = t;
    boot.endpoint_ready = tunnel_endpoint_ready;
    boot.deadline_ms = now + 15000;
    return c703_radio_start_tunnel(t->radio, &boot, send, connection, now);
}

static int runtime_receive(void *context, const uint8_t *data, size_t size) {
    struct runtime_tunnel *t = context;
    return c703_radio_feed(t->radio, data, size, now_ms());
}

static int runtime_tick(void *context, uint64_t now, uint64_t *deadline) {
    struct runtime_tunnel *t = context;
    int rc = c703_radio_tick(t->radio, now);
    if (rc) return rc;
    if (c703_radio_tunnel_authenticated(t->radio)) {
        t->radio->boot.deadline_ms = UINT64_MAX;
        if (t->handoff && !t->notified) {
            ssize_t size;
            do { size = write(t->ready_fd, "1", 1); } while (size < 0 && errno == EINTR);
            if (size != 1) return C703_AP_SINK;
            t->notified = true;
        }
    }
    *deadline = c703_radio_deadline(t->radio);
    return 0;
}

static void runtime_handoff(void *context) {
    struct runtime_tunnel *t = context;
    t->handoff = true;
}

static void runtime_stop(void *context) {
    struct runtime_tunnel *t = context;
    c703_radio_close(t->radio);
    free(t->radio);
    t->radio = NULL;
}

static const struct c703_tunnel_ops runtime_ops = {
    .start = runtime_start, .receive = runtime_receive, .stop = runtime_stop,
    .tick = runtime_tick, .handoff = runtime_handoff
};

static void notify(const c703_wireless_config *cfg, c703_wireless_state state, uint32_t number) {
    if (cfg->status) cfg->status(cfg->ui, state, number);
}

static int wait_time(uint64_t left, uint64_t now) {
    if (left <= now) return 0;
    return left - now >= 1000u ? 1000 : (int)(left - now);
}

static bool is_canceled(int stop_fd) {
    if (stop_fd < 0) return false;
    struct pollfd stop = {stop_fd, POLLIN, 0};
    return poll(&stop, 1, 0) > 0 && stop.revents;
}

static int dispatch_usb(c703_usb_hci *usb, c703_hci *hci, short revents, uint64_t now) {
    if (revents & (POLLNVAL | POLLERR | POLLHUP)) return C703_USB_GONE;
    int rc = 0;
    if (revents & POLLOUT) rc = c703_usb_hci_dispatch(usb, hci, now);
    if (!rc) rc = c703_hci_tick(hci, now);
    return rc;
}

static int queue_stream(void *context, const uint8_t *data, size_t size) {
    struct platform_stream *s = context;
    if (size > sizeof(s->output) - (s->size - s->written)) return C703_NO_SPACE;
    if (size > sizeof(s->output) - s->size) {
        const size_t previous_size = s->size;
        s->size -= s->written;
        memmove(s->output, s->output + s->written, s->size);
        sodium_memzero(s->output + s->size, previous_size - s->size);
        s->written = 0;
    }
    memcpy(s->output + s->size, data, size);
    s->size += size;
    return 0;
}

static int dispatch_stream(struct platform_stream *s, short revents, uint64_t now) {
    if (revents & (POLLNVAL | POLLERR)) return C703_AP_SINK;
    if ((revents & POLLOUT) && s->size > s->written) {
        ssize_t count = send(s->fd, s->output + s->written, s->size - s->written,
                             MSG_DONTWAIT | MSG_NOSIGNAL);
        if (count < 0 && errno == EPIPE) return C703_LINK_STOPPED;
        if (count < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR)
            return C703_AP_SINK;
        if (count > 0) {
            sodium_memzero(s->output + s->written, (size_t)count);
            s->written += (size_t)count;
            if (s->written == s->size) s->size = s->written = 0;
        }
    }
    if (revents & (POLLIN | POLLHUP)) {
        uint8_t input[C703_LINK_FRAME_MAX];
        ssize_t count = recv(s->fd, input, sizeof(input), MSG_DONTWAIT);
        if (!count) return C703_LINK_STOPPED;
        if (count < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR)
            return C703_AP_SINK;
        if (count > 0) {
            int rc = c703_radio_feed(&s->radio, input, (size_t)count, now);
            return rc == C703_LINK_STOPPED ? C703_AP_DENIED : rc;
        }
    }
    return c703_radio_tick(&s->radio, now);
}

static struct pollfd bluetooth_poll(const struct bluetooth *bt) {
    if (bt->h4) return c703_h4_poll(bt->h4);
    if (!bt->stream) return (struct pollfd){c703_usb_hci_fd(bt->usb), POLLOUT, 0};
    const struct platform_stream *s = bt->stream;
    short events = s->size > s->written ? POLLIN | POLLOUT : POLLIN;
    return (struct pollfd){s->fd, events, 0};
}

static uint64_t bluetooth_deadline(const struct bluetooth *bt) {
    if (bt->stream) return c703_radio_deadline(&bt->stream->radio);
    return bt->hci ? c703_hci_deadline(bt->hci) : UINT64_MAX;
}

static int receive_hci(void *context, uint8_t kind, const uint8_t *data, size_t size) {
    const struct hci_receive *rx = context;
    return c703_hci_feed(rx->hci, kind, data, size, rx->now);
}

static int bluetooth_dispatch(struct bluetooth *bt, short revents, uint64_t now) {
    if (bt->stream) return bt->stream->fd >= 0 ? dispatch_stream(bt->stream, revents, now) : 0;
    if (bt->h4 && bt->h4->fd >= 0) {
        struct hci_receive rx = {bt->hci, now};
        int rc = c703_h4_dispatch(bt->h4, revents, receive_hci, &rx);
        return rc ? rc : c703_hci_tick(bt->hci, now);
    }
    return bt->usb ? dispatch_usb(bt->usb, bt->hci, revents, now) : 0;
}

static int hung_up(void *context, uint8_t kind, const uint8_t *p, size_t size) {
    c703_hci *hci = context;
    if (kind == C703_HCI_EVENT && size == 6 && p[0] == 0x05 && (p[3] | p[4] << 8) == hci->handle)
        hci->connected = false;
    return 0;
}

/* A phone that is not told waits for the dash for up to 20 s more, and until then does not answer
 * when it calls again. */
static void hang_up(c703_h4 *h4, c703_hci *hci) {
    const uint8_t command[] = {0x06, 0x04, 3, (uint8_t)hci->handle, (uint8_t)(hci->handle >> 8), 0x13};
    const uint64_t end = now_ms() + HANG_UP_MS;
    int rc = c703_h4_write(h4, C703_HCI_COMMAND, command, sizeof(command));
    for (uint64_t now; !rc && hci->connected && (now = now_ms()) < end;) {
        struct pollfd p = c703_h4_poll(h4);
        const int events = poll(&p, 1, wait_time(end, now));
        if (events > 0) rc = c703_h4_dispatch(h4, p.revents, hung_up, hci);
        else if (events < 0 && errno != EINTR) break;
    }
    trace("HCI hung up %u", !hci->connected);
}

static void bluetooth_close(struct bluetooth *bt) {
    if (bt->h4 && bt->h4->fd >= 0 && bt->hci && bt->hci->connected) hang_up(bt->h4, bt->hci);
    if (bt->stream && bt->stream->fd >= 0) {
        (void)shutdown(bt->stream->fd, SHUT_RDWR);
        bt->stream->fd = -1;
        c703_radio_close(&bt->stream->radio);
        sodium_memzero(bt->stream->output, sizeof(bt->stream->output));
        bt->stream->written = bt->stream->size = 0;
    }
    c703_usb_hci_close(bt->usb);
    bt->usb = NULL;
    c703_h4_close(bt->h4);
    c703_hci_reset(bt->hci);
}

static int connect_phone(const c703_wireless_config *cfg, struct bluetooth *bt,
                         struct c703_receiver *r, const c703_bootstrap *boot, int stop_fd) {
    int rc;
    c703_hci *hci = bt->hci;
    if (bt->stream) {
        rc = c703_radio_start(&bt->stream->radio, boot, queue_stream, bt->stream, now_ms());
    } else {
        uint16_t transaction;
        randombytes_buf(&transaction, sizeof(transaction));
        c703_hci_write_fn writer = bt->h4 ? c703_h4_write : c703_usb_hci_write;
        void *transport = bt->h4 ? (void *)bt->h4 : bt->usb;
        rc = (cfg->bluetooth_calls ? c703_hci_answer : c703_hci_start_bonded)(hci, cfg->bluetooth_peer, boot, transaction, writer, transport, now_ms(),
                                   cfg->bluetooth_bond);
    }
    if (rc) return rc;
    bool number_visible = false, linked = false, authenticated = false, handed_off = false;
    uint64_t next_start = 0;
    uint32_t starts = 0;
    notify(cfg, C703_WIRELESS_BLUETOOTH, 0);
    for (;;) {
        if (is_canceled(stop_fd)) return C703_WIRELESS_STOPPED;
        uint64_t now = now_ms();
        if (now >= boot->deadline_ms) return C703_BOOT_EXPIRED;
        uint32_t number;
        bool pending = hci && c703_hci_confirmation(hci, &number);
        if (pending) {
            if (!number_visible) {
                notify(cfg, C703_WIRELESS_CONFIRM_NUMBER, number);
                number_visible = true;
            }
            int decision = cfg->confirmation(cfg->ui, number);
            if (decision) {
                rc = c703_hci_confirm(hci, number, decision > 0, now);
                if (rc && rc != C703_NO_SPACE) return rc;
                if (!rc) notify(cfg, C703_WIRELESS_BLUETOOTH, 0);
            }
        }
        c703_radio *radio = bt->stream ? &bt->stream->radio : &hci->classic.stream.radio;
        if (!linked && radio->live && radio->link.state == C703_LINK_READY) {
            notify(cfg, C703_WIRELESS_IAP2_READY, 0);
            linked = true;
        }
        if (!authenticated && radio->live && radio->boot.auth.state == C703_MFI_ACCEPTED) {
            notify(cfg, C703_WIRELESS_MFI_AUTHENTICATED, 0);
            authenticated = true;
        }
        bool eligible = c703_radio_handoff(radio);
        if (eligible) {
            if (!handed_off) {
                notify(cfg, C703_WIRELESS_WAIT_WIFI, 0);
                handed_off = true;
                next_start = now + START_AGAIN_MS;
            }
            int fd = c703_receiver_try_accept(r, radio);
            if (fd != C703_RECEIVER_AGAIN) return fd;
            if (now >= next_start) {
                next_start = now + START_AGAIN_MS;
                rc = c703_radio_start_again(radio, now);
                if (!rc) rc = bluetooth_dispatch(bt, 0, now_ms());
                if (rc) return rc;
                notify(cfg, C703_WIRELESS_WAIT_WIFI, ++starts);
                continue;
            }
        }
        struct pollfd fds[] = {
            bluetooth_poll(bt),
            {eligible ? r->listener : -1, POLLIN, 0},
            {stop_fd, POLLIN, 0},
        };
        int timeout = wait_time(bluetooth_deadline(bt), now);
        if (pending && timeout > 100) timeout = 100;
        int events = poll(fds, sizeof(fds) / sizeof(*fds), timeout);
        if (events < 0 && errno == EINTR) continue;
        if (events < 0) return C703_AP_SINK;
        if (fds[2].revents) return C703_WIRELESS_STOPPED;
        if (fds[1].revents & (POLLNVAL | POLLHUP | POLLERR)) return C703_AP_SINK;
        rc = bluetooth_dispatch(bt, fds[0].revents, now_ms());
        if (rc) return rc;
    }
}

static void close_pipe(int fds[2]) {
    for (unsigned i = 0; i < 2; ++i) {
        if (fds[i] >= 0) close(fds[i]);
        fds[i] = -1;
    }
}

static int make_pipe(int fds[2]) {
    if (pipe(fds)) return -1;
    if (fcntl(fds[0], F_SETFD, FD_CLOEXEC) || fcntl(fds[1], F_SETFD, FD_CLOEXEC)) {
        close_pipe(fds);
        return -1;
    }
    return 0;
}

static void *receive_media(void *arg) {
    struct media *m = arg;
    m->result = c703_session_run_interruptible(m->control, &m->cfg, m->cancel_fd);
    close(m->completion_fd);
    return NULL;
}

/* After verified iAP2 and AP admission, Pair Verify must still succeed on the
 * Wi-Fi control connection. Normal Bluetooth EOF can be part of handoff;
 * a security or transport error while its handle is live cancels both, but
 * not a session whose two sides know each other: that needs no Bluetooth. */
static int run_media(const c703_wireless_config *cfg, struct bluetooth *bt,
                      const struct c703_receiver *receiver, const c703_bootstrap *boot,
                      int control, int stop_fd) {
    int cancel[2] = {-1, -1}, completion[2] = {-1, -1};
    int handoff[2] = {-1, -1};
    if (make_pipe(cancel) || make_pipe(completion) || make_pipe(handoff)) {
        close_pipe(cancel);
        close_pipe(completion);
        close_pipe(handoff);
        close(control);
        return C703_AP_SINK;
    }
    struct media media = {receiver->cfg, control, cancel[0], completion[1], C703_AP_SINK};
    struct runtime_tunnel tunnel = {.bootstrap = boot, .ready_fd = handoff[1]};
    media.cfg.tunnel_context = &tunnel;
    media.cfg.tunnel_ops = &runtime_ops;
    media.cfg.listener = receiver->listener;
    struct c703_session_pulse pulse = {0};
    if (!media.cfg.pulse) media.cfg.pulse = &pulse;
    pthread_t thread;
    if (pthread_create(&thread, NULL, receive_media, &media)) {
        close_pipe(cancel);
        close_pipe(completion);
        close_pipe(handoff);
        close(control);
        return C703_AP_SINK;
    }
    /* The worker owns the write descriptor, not a second copy. */
    completion[1] = -1;
    notify(cfg, C703_WIRELESS_CONTROL, 0);
    int result = 0;
    bool handoff_seen = false;
    for (;;) {
        struct pollfd fds[] = {bluetooth_poll(bt), {completion[0], POLLIN, 0},
                              {stop_fd, POLLIN, 0}, {handoff_seen ? -1 : handoff[0], POLLIN, 0}};
        int timeout = fds[0].fd >= 0 ? wait_time(bluetooth_deadline(bt), now_ms()) : -1;
        int n = poll(fds, sizeof(fds) / sizeof(*fds), timeout);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) { result = C703_AP_SINK; break; }
        if (fds[2].revents) { result = C703_WIRELESS_STOPPED; break; }
        if (fds[1].revents) break;
        if (fds[3].revents & POLLIN) {
            handoff_seen = true;
            notify(cfg, C703_WIRELESS_WIFI_IAP2, 0);
            if (bt->stream) bluetooth_close(bt);
            if (fds[0].fd >= 0 && bt->hci) {
                int rc = c703_hci_disconnect(bt->hci, now_ms());
                if (rc && rc != C703_LINK_STOPPED) bluetooth_close(bt);
            }
        }
        int rc = bluetooth_dispatch(bt, fds[0].revents, now_ms());
        if (!rc) continue;
        bluetooth_close(bt);
        if (rc == C703_LINK_STOPPED || rc == C703_BOOT_EXPIRED || atomic_load(&media.cfg.pulse->verified)) continue;
        result = rc;
        break;
    }
    close(cancel[1]);
    cancel[1] = -1;
    (void)pthread_join(thread, NULL);
    close_pipe(cancel);
    close_pipe(completion);
    close_pipe(handoff);
    return result ? result : media.result;
}

static int run_wireless(const c703_wireless_config *cfg, enum bluetooth_transport transport,
                        int stream_fd, int stop_fd) {
    if (!cfg || (transport != BT_RFCOMM && !cfg->confirmation) || !cfg->setup_ms || cfg->setup_ms > SETUP_MAX_MS ||
        !cfg->ap_peer.interface_name || !cfg->ap_peer.hostapd_socket ||
        ((cfg->dns_sd_library == NULL) == (cfg->dns_sd_client == NULL)) ||
        !cfg->session.signing_key || !cfg->session.mfi || sodium_init() < 0)
        return C703_INVALID;
    if (is_canceled(stop_fd)) return C703_WIRELESS_STOPPED;
    uint64_t now = now_ms();
    if (now > UINT64_MAX - cfg->setup_ms) return C703_AP_SINK;
    struct bluetooth bt = {0};
    int result;
    if (transport == BT_RFCOMM) {
        bt.stream = calloc(1, sizeof(*bt.stream));
        if (!bt.stream) return C703_AP_SINK;
        bt.stream->fd = stream_fd;
    } else if (transport == BT_H4) {
        bt.h4 = malloc(sizeof(*bt.h4));
        if (!bt.h4) return C703_AP_SINK;
        result = c703_h4_init(bt.h4, stream_fd);
        if (result) { free(bt.h4); return result; }
        bt.hci = calloc(1, sizeof(*bt.hci));
    } else {
        result = c703_usb_hci_open(&bt.usb, cfg->usb_path, cfg->vendor, cfg->product);
        if (result) return result;
        bt.hci = calloc(1, sizeof(*bt.hci));
    }
    struct c703_receiver receiver = {0};
    struct c703_discovery discovery = {0};
    c703_bootstrap boot = {0};
    struct c703_session_config session = cfg->session;
    session.interface_name = cfg->ap_peer.interface_name;
    session.peer.s_addr = 0;
    const c703_mfi_identity *mfi = session.mfi;
    char address[INET_ADDRSTRLEN], public_key[65];
    const char *addresses[] = {address};
    if ((!bt.stream && !bt.hci) || !inet_ntop(AF_INET, &session.local, address, sizeof(address))) {
        result = C703_AP_SINK;
        goto done;
    }
    result = c703_receiver_open_ap(&receiver, &session, cfg->tcp_port,
                                    c703_ap_peer_matches, (void *)&cfg->ap_peer);
    if (result) goto done;
    sodium_bin2hex(public_key, sizeof(public_key), session.signing_key + C703_AP_KEY, C703_AP_KEY);
    const c703_endpoint endpoint = {.wifi = cfg->wifi, .addresses = addresses, .address_count = 1,
        .airplay_port = receiver.port, .device_identifier = receiver.device_id,
        .public_key = public_key, .source_version = receiver.source_version};
    result = c703_bootstrap_init(&boot, &cfg->accessory, &endpoint, mfi->certificate, mfi->size,
                                  mfi->sign, mfi->context, c703_receiver_ready, &receiver,
                                  now + cfg->setup_ms);
    if (result) goto done;
    if (cfg->dns_sd_client) {
        result = c703_discovery_start_linked(&discovery, &receiver, &endpoint, session.interface_name,
                                             cfg->dns_sd_client, false);
    } else {
        result = c703_discovery_start(&discovery, &receiver, &endpoint, session.interface_name,
                                      cfg->dns_sd_library, false);
    }
    if (result) goto done;
    int control = connect_phone(cfg, &bt, &receiver, &boot, stop_fd);
    if (control < 0) result = control;
    else result = run_media(cfg, &bt, &receiver, &boot, control, stop_fd);
done:
    c703_discovery_stop(&discovery);
    c703_receiver_close(&receiver);
    bluetooth_close(&bt);
    free(bt.hci);
    free(bt.h4);
    free(bt.stream);
    c703_bootstrap_close(&boot);
    notify(cfg, C703_WIRELESS_ENDED, 0);
    return result;
}

int c703_wireless_run(const c703_wireless_config *cfg, int stop_fd) {
    return run_wireless(cfg, BT_USB, -1, stop_fd);
}

int c703_wireless_run_rfcomm(const c703_wireless_config *cfg, int stream_fd, int stop_fd) {
    struct sockaddr_storage address;
    socklen_t length = sizeof(address);
    if (stream_fd < 0 || stream_fd == stop_fd || getpeername(stream_fd, (struct sockaddr *)&address, &length) ||
        address.ss_family != AF_UNIX) return C703_INVALID;
    int type;
    length = sizeof(type);
    if (getsockopt(stream_fd, SOL_SOCKET, SO_TYPE, &type, &length) || type != SOCK_STREAM)
        return C703_INVALID;
    return run_wireless(cfg, BT_RFCOMM, stream_fd, stop_fd);
}

int c703_wireless_run_h4(const c703_wireless_config *cfg, int tty_fd, int stop_fd) {
    if (tty_fd < 0 || tty_fd == stop_fd) return C703_INVALID;
    return run_wireless(cfg, BT_H4, tty_fd, stop_fd);
}
