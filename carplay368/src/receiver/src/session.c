/* SPDX-License-Identifier: GPL-3.0-only */
#define _POSIX_C_SOURCE 200809L
#include "c703_session.h"
#include "c703_mfi_sap.h"
#include "c703_clock.h"
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <netinet/tcp.h>
#include <plist/plist.h>
#include <sodium.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

enum { TUNNEL_HEADER = 32, TUNNEL_MAX_PACKAGE = 65536, TUNNEL_CONNECT_MS = 15000 };
struct tunnel {
    struct c703_control receive;
    uint8_t package[TUNNEL_MAX_PACKAGE];
    size_t used;
    int fd;
    bool started, failed;
};

struct session {
    const struct c703_session_config *cfg;
    struct c703_pv pv;
    struct c703_setup *setup;
    struct c703_control control;
    struct c703_control events;
    struct c703_rtsp_parser parser;
    struct c703_rtsp_parser event_parser;
    struct c703_rtsp_session rtsp;
    struct c703_net_media media;
    struct c703_audio audio;
    struct c703_clock clock;
    struct tunnel *tunnel;
    uint8_t body[C703_RTSP_BODY], reply[C703_AP_CONTROL_MAX];
    uint8_t event_body[8192];
    uint8_t cipher[C703_AP_CONTROL_MAX + C703_AP_CONTROL_OVERHEAD];
    int fd, event_fd, cancel_fd;
    uint32_t event_sequence;
    uint64_t deadline, tunnel_deadline, input_refresh_after;
    enum c703_session_stop_reason stop_reason;
    bool verifying, setup_used, sap_used, clock_started, control_progress, handoff_reported, hid_failed;
    bool keyframe_pending;
};

const char *c703_session_stop_name(enum c703_session_stop_reason reason) {
    static const char *const names[] = {
        "none", "invalid_config", "initialization", "cancelled", "handshake_deadline", "idle_deadline",
        "poll_error", "control_eof", "control_io", "control_write", "pair_setup_rejected",
        "pair_verify_rejected", "auth_setup_rejected", "control_record", "rtsp_parse", "rtsp_handler",
        "rtsp_closed", "event_eof", "event_io", "event_write", "event_record", "event_parse", "media",
        "timing", "tunnel", "tunnel_eof", "tunnel_record", "tunnel_deadline", "hid_send", "teardown", "unknown"
    };
    return (unsigned)reason < C703_SESSION_STOP_REASON_COUNT ? names[reason] : "unknown";
}

/* Keep the concrete inner failure when an outer parser/feed also fails. */
static int stopped(struct session *s, enum c703_session_stop_reason reason) {
    if (s->stop_reason == C703_SESSION_STOP_NONE) s->stop_reason = reason;
    return -1;
}

static uint64_t ms(void) {
    struct timespec t;
    if (clock_gettime(CLOCK_MONOTONIC, &t)) return UINT64_MAX;
    return (uint64_t)t.tv_sec * 1000u + (uint64_t)t.tv_nsec / 1000000u;
}

static uint64_t ntp(void) {
    struct timespec t;
    if (clock_gettime(CLOCK_REALTIME, &t)) return 0;
    return (((uint64_t)t.tv_sec + UINT64_C(2208988800)) << 32) |
           (((uint64_t)t.tv_nsec << 32) / 1000000000u);
}

static bool endpoint_matches(int fd, struct in_addr local, struct in_addr peer) {
    struct sockaddr_in addr;
    socklen_t n = sizeof(addr);
    if (getsockname(fd, (struct sockaddr *)&addr, &n) || n != sizeof(addr) ||
        addr.sin_family != AF_INET || addr.sin_addr.s_addr != local.s_addr) return false;
    n = sizeof(addr);
    return !getpeername(fd, (struct sockaddr *)&addr, &n) && n == sizeof(addr) &&
           addr.sin_family == AF_INET && addr.sin_addr.s_addr == peer.s_addr;
}

static int write_all_fd(struct session *s, int fd, const uint8_t *p, size_t n) {
#ifdef MSG_NOSIGNAL
    const int flags = MSG_NOSIGNAL;
#else
    const int flags = 0;
#endif
    uint64_t timeout = ms() + 2000;
    if (timeout > s->deadline) timeout = s->deadline;
    while (n) {
        uint64_t now = ms();
        if (now >= timeout) return stopped(s, fd == s->fd ? C703_SESSION_STOP_CONTROL_WRITE : C703_SESSION_STOP_EVENT_WRITE);
        ssize_t count = send(fd, p, n, flags);
        if (count > 0) { p += count; n -= (size_t)count; continue; }
        if (count == 0) return stopped(s, fd == s->fd ? C703_SESSION_STOP_CONTROL_WRITE : C703_SESSION_STOP_EVENT_WRITE);
        if (errno == EINTR) continue;
        if (errno != EAGAIN && errno != EWOULDBLOCK)
            return stopped(s, fd == s->fd ? C703_SESSION_STOP_CONTROL_WRITE : C703_SESSION_STOP_EVENT_WRITE);
        struct pollfd events[] = {{fd, POLLOUT, 0}, {s->cancel_fd, POLLIN, 0}};
        int rc = poll(events, sizeof(events) / sizeof(*events), (int)(timeout - now));
        if (rc < 0 && errno == EINTR) continue;
        if (rc <= 0 || events[1].revents || !(events[0].revents & POLLOUT))
            return stopped(s, events[1].revents ? C703_SESSION_STOP_CANCELLED :
                (fd == s->fd ? C703_SESSION_STOP_CONTROL_WRITE : C703_SESSION_STOP_EVENT_WRITE));
    }
    return 0;
}

static int write_all(struct session *s, const uint8_t *p, size_t n) {
    return write_all_fd(s, s->fd, p, n);
}

static int response_header(uint8_t *header, size_t capacity, const struct c703_rtsp_request *r,
                           unsigned status, const char *mime, size_t n) {
    char sequence[32] = {0};
    if (r->rtsp) (void)snprintf(sequence, sizeof(sequence), "CSeq: %u\r\n", r->cseq);
    const char *reason = status == 200 ? "OK" : status == 403 ? "Forbidden" : "Not Found";
    int h = snprintf((char *)header, capacity, "%s %u %s\r\n%s%s%s%sContent-Length: %zu\r\n\r\n",
                     r->rtsp ? "RTSP/1.0" : "HTTP/1.1", status, reason, sequence,
                     mime ? "Content-Type: " : "", mime ? mime : "", mime ? "\r\n" : "", n);
    return h < 0 || (size_t)h >= capacity ? -1 : h;
}

static int respond_plain(struct session *s, const struct c703_rtsp_request *r,
                         unsigned status, const char *mime, const uint8_t *body, size_t n) {
    uint8_t header[256];
    int h = response_header(header, sizeof(header), r, status, mime, n);
    if (h < 0) return stopped(s, C703_SESSION_STOP_RTSP_HANDLER);
    return write_all(s, header, (size_t)h) || (n && write_all(s, body, n)) ? -1 : 0;
}

static const char plist_mime[] = "application/x-apple-binary-plist";

static bool info_requested(const struct c703_rtsp_request *r, const struct c703_session_config *cfg) {
    return cfg->info_plist_size && !strcmp(r->target, "/info") &&
           (!strcmp(r->method, "GET") || !strcmp(r->method, "POST"));
}

static int open_audio(void *context, const uint8_t key[C703_AP_KEY], unsigned sample_rate,
                      uint16_t *data_port, uint16_t *control_port) {
    struct session *s = context;
    const struct c703_session_config *cfg = s->cfg;
    return c703_audio_open(&s->audio, cfg->audio_ops, cfg->audio_context, sample_rate,
                          key, cfg->local, cfg->peer, cfg->interface_name, data_port, control_port);
}

static void close_audio(void *context) { c703_audio_close(&((struct session *)context)->audio); }

/* The step a pairing message names, or 0. */
static unsigned pairing_step(const struct c703_rtsp_request *r) {
    for (size_t i = 0; i + 2 < r->length; i += 2u + r->body[i + 1])
        if (r->body[i] == 6 && r->body[i + 1] == 1) return r->body[i + 2];
    return 0;
}

static int request_plain(void *context, const struct c703_rtsp_request *r) {
    struct session *s = context;
    const struct c703_session_config *cfg = s->cfg;
    static const char mime[] = "application/pairing+tlv8";
    size_t n = 0;
    /* A phone that remembers a receiver this one no longer is (it was removed and installed
     * again) learns so from our first answer, and may begin anew on the same connection. */
    if (s->verifying && !strcmp(r->method, "POST") && pairing_step(r) == 1 &&
        (!strcmp(r->target, "/pair-setup") || !strcmp(r->target, "/pair-verify"))) {
        c703_pv_close(&s->pv);
        s->pv = (struct c703_pv){0};
        s->verifying = false;
    }
    if (!strcmp(r->method, "OPTIONS"))
        return respond_plain(s, r, 200, NULL, NULL, 0);
    if (info_requested(r, cfg))
        return respond_plain(s, r, 200, plist_mime, cfg->info_plist, cfg->info_plist_size);
    if (!strcmp(r->method, "POST") && !strcmp(r->target, "/pair-setup") &&
        cfg->setup_pin && cfg->save && !s->verifying && !s->setup_used) {
        if (!s->setup) {
            s->setup = c703_setup_new(cfg->setup_pin);
            if (!s->setup) return stopped(s, C703_SESSION_STOP_INITIALIZATION);
        }
        if (c703_setup_step(s->setup, r->body, r->length, cfg->receiver_id, cfg->receiver_id_size,
                            cfg->signing_key, s->reply, sizeof(s->reply), &n)) {
            (void)stopped(s, C703_SESSION_STOP_SETUP_REJECTED);
            goto deny;
        }
        if (respond_plain(s, r, 200, mime, s->reply, n)) return -1;
        /* The setup API emits its state in this checked TLV prefix. */
        if (n >= 3 && s->reply[0] == 6 && s->reply[1] == 1 && s->reply[2] == 6) {
            if (c703_setup_commit(s->setup, cfg->save, cfg->pair_context))
                return stopped(s, C703_SESSION_STOP_SETUP_REJECTED);
            c703_setup_free(s->setup);
            s->setup = NULL;
            s->setup_used = true;
        }
        return 0;
    }
    if (!strcmp(r->method, "POST") && !strcmp(r->target, "/pair-verify") && !s->setup) {
        if (!s->verifying) {
            if (c703_pv_m1(&s->pv, r->body, r->length, cfg->receiver_id, cfg->receiver_id_size,
                           cfg->signing_key, s->reply, sizeof(s->reply), &n)) {
                (void)stopped(s, C703_SESSION_STOP_VERIFY_REJECTED);
                goto deny;
            }
            s->verifying = true;
            return respond_plain(s, r, 200, mime, s->reply, n);
        }
        if (c703_pv_m3(&s->pv, r->body, r->length, cfg->lookup, cfg->pair_context,
                       s->reply, sizeof(s->reply), &n)) {
            (void)stopped(s, C703_SESSION_STOP_VERIFY_REJECTED);
            goto deny;
        }
        if (respond_plain(s, r, 200, mime, s->reply, n)) return -1;
        if (c703_control_init(&s->control, &s->pv)) return stopped(s, C703_SESSION_STOP_INITIALIZATION);
        int rc = c703_rtsp_session_init(&s->rtsp, &s->pv, c703_net_media_ops(), &s->media);
        if (!rc) {
            s->rtsp.tunnel_enabled = cfg->tunnel_ops != NULL;
            if (cfg->audio_ops && cfg->audio_formats) {
                static const struct c703_rtsp_audio_ops ops = {open_audio, close_audio};
                s->rtsp.audio_ops = &ops;
                s->rtsp.audio_context = s;
                s->rtsp.audio_formats = cfg->audio_formats & C703_AUDIO_LPCM_FORMATS;
            }
        }
        if (rc) (void)stopped(s, C703_SESSION_STOP_INITIALIZATION);
        return rc;
    }
    return respond_plain(s, r, 404, NULL, NULL, 0);
deny:
    (void)respond_plain(s, r, 403, NULL, NULL, 0);
    return -1;
}

static int write_control_record(struct session *s, const uint8_t *plain, size_t size) {
    size_t sealed;
    if (c703_control_seal(&s->control, plain, size, s->cipher, sizeof(s->cipher), &sealed))
        return stopped(s, C703_SESSION_STOP_CONTROL_RECORD);
    return write_all(s, s->cipher, sealed);
}

static int secure_info(struct session *s, const struct c703_rtsp_request *r) {
    const uint8_t *body = s->cfg->info_plist;
    const size_t body_size = s->cfg->info_plist_size;
    int prefix = response_header(s->reply, sizeof(s->reply), r, 200, plist_mime, body_size);
    if (prefix < 0) return stopped(s, C703_SESSION_STOP_RTSP_HANDLER);
    size_t count = sizeof(s->reply) - (size_t)prefix;
    if (count > body_size) count = body_size;
    memcpy(s->reply + (size_t)prefix, body, count);
    if (write_control_record(s, s->reply, (size_t)prefix + count)) return -1;
    for (size_t offset = count; offset < body_size; offset += count) {
        size_t remaining = body_size - offset;
        count = remaining < C703_AP_CONTROL_MAX ? remaining : C703_AP_CONTROL_MAX;
        if (write_control_record(s, body + offset, count)) return -1;
    }
    s->control_progress = true;
    return 0;
}

static int request_secure(void *context, const struct c703_rtsp_request *r) {
    struct session *s = context;
    size_t size = 0;
    if (info_requested(r, s->cfg)) return secure_info(s, r);
    if (!strcmp(r->method, "POST") && !strcmp(r->target, "/auth-setup")) {
        enum { HEADER = 192 };
        if (s->sap_used || !s->cfg->mfi ||
            c703_mfi_sap_v3(s->cfg->mfi, r->body, r->length, s->reply + HEADER,
                             sizeof(s->reply) - HEADER, &size))
            return stopped(s, C703_SESSION_STOP_AUTH_SETUP_REJECTED);
        int prefix = response_header(s->reply, HEADER, r, 200, "application/octet-stream", size);
        if (prefix < 0) return stopped(s, C703_SESSION_STOP_RTSP_HANDLER);
        memmove(s->reply + (size_t)prefix, s->reply + HEADER, size);
        size += (size_t)prefix;
        s->sap_used = true;
    } else if (c703_rtsp_respond(&s->rtsp, r, s->reply, sizeof(s->reply), &size)) {
        return stopped(s, C703_SESSION_STOP_RTSP_HANDLER);
    }
    if (s->rtsp.tunnel && !s->tunnel) {
        s->tunnel = calloc(1, sizeof(*s->tunnel));
        if (!s->tunnel) return stopped(s, C703_SESSION_STOP_INITIALIZATION);
        s->tunnel->fd = -1;
        s->tunnel_deadline = ms() + TUNNEL_CONNECT_MS;
        if (c703_datastream_init(&s->tunnel->receive, &s->pv, s->rtsp.tunnel_seed))
            return stopped(s, C703_SESSION_STOP_TUNNEL);
    }
    if (write_control_record(s, s->reply, size)) return -1;
    if (s->rtsp.handoff_requested && !s->handoff_reported) {
        s->handoff_reported = true;
        if (s->cfg->tunnel_ops->handoff) s->cfg->tunnel_ops->handoff(s->cfg->tunnel_context);
    }
    s->control_progress = true;
    return 0;
}

static int open_records(void *context, const uint8_t *p, size_t n) {
    struct session *s = context;
    return c703_rtsp_feed(&s->parser, p, n, request_secure, s) ?
        stopped(s, C703_SESSION_STOP_RTSP_PARSE) : 0;
}

static int request_event(void *context, const struct c703_rtsp_request *r) {
    struct session *s = context;
    /* Complete authenticated event messages are session activity too, even
     * when the phone has no new RTSP control request to send. */
    s->deadline = ms() + s->cfg->idle_ms;
    if (r->response) return 0;
    char reply[128];
    int n = r->rtsp ? snprintf(reply, sizeof(reply),
        "RTSP/1.0 200 OK\r\nCSeq: %u\r\nContent-Length: 0\r\n\r\n", r->cseq) :
        snprintf(reply, sizeof(reply), "HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n");
    size_t sealed = 0;
    if (n < 0 || (size_t)n >= sizeof(reply) ||
        c703_control_seal(&s->events, (const uint8_t *)reply, (size_t)n,
                           s->cipher, sizeof(s->cipher), &sealed))
        return stopped(s, C703_SESSION_STOP_EVENT_WRITE);
    return write_all_fd(s, s->event_fd, s->cipher, sealed);
}

static int event_records(void *context, const uint8_t *p, size_t n) {
    struct session *s = context;
    return c703_rtsp_feed(&s->event_parser, p, n, request_event, s) ?
        stopped(s, C703_SESSION_STOP_EVENT_PARSE) : 0;
}

static int event_step(struct session *s, uint8_t *buf, size_t size) {
    if (s->event_fd < 0) {
        s->event_fd = c703_net_accept_event(&s->media);
        if (s->event_fd == -2) { s->event_fd = -1; return 0; }
        if (s->event_fd < 0) return stopped(s, C703_SESSION_STOP_EVENT_IO);
        const int one = 1;
#ifdef SO_NOSIGPIPE
        if (setsockopt(s->event_fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one)))
            return stopped(s, C703_SESSION_STOP_EVENT_IO);
#endif
        if (setsockopt(s->event_fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one)) ||
            c703_events_init(&s->events, &s->pv) ||
            c703_rtsp_init(&s->event_parser, s->event_body, sizeof(s->event_body)))
            return stopped(s, C703_SESSION_STOP_EVENT_IO);
        s->event_parser.allow_response = true;
        int listener = s->media.events;
        s->media.events = -1;
        (void)close(listener);
    }
    ssize_t n = recv(s->event_fd, buf, size, 0);
    if (n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR)) return 0;
    if (n <= 0) return stopped(s, n ? C703_SESSION_STOP_EVENT_IO : C703_SESSION_STOP_EVENT_EOF);
    return c703_control_feed(&s->events, buf, (size_t)n, event_records, s) ?
        stopped(s, C703_SESSION_STOP_EVENT_RECORD) : 0;
}

static int event_command(struct session *s, const void *body, size_t length) {
    enum { HEADER = 192 };
    if (!body || !length || length > sizeof(s->reply) - HEADER || !s->events.live ||
        s->event_fd < 0 || s->event_sequence == UINT32_MAX)
        return stopped(s, C703_SESSION_STOP_EVENT_WRITE);
    int head = snprintf((char *)s->reply, HEADER,
        "POST /command RTSP/1.0\r\nCSeq: %u\r\n"
        "Content-Type: application/x-apple-binary-plist\r\nContent-Length: %zu\r\n\r\n",
        ++s->event_sequence, length);
    if (head < 0 || head >= HEADER) return stopped(s, C703_SESSION_STOP_EVENT_WRITE);
    memcpy(s->reply + (size_t)head, body, length);
    size_t sealed = 0;
    if (c703_control_seal(&s->events, s->reply, (size_t)head + length,
                           s->cipher, sizeof(s->cipher), &sealed))
        return stopped(s, C703_SESSION_STOP_EVENT_WRITE);
    return write_all_fd(s, s->event_fd, s->cipher, sealed);
}

static int tunnel_send(void *context, const uint8_t *bytes, size_t size) {
    struct session *s = context;
    struct tunnel *t = s->tunnel;
    if (!t->started || t->failed || !bytes || !size || size > 8192)
        return stopped(s, C703_SESSION_STOP_TUNNEL);
    plist_t command = plist_new_dict(), params = plist_new_dict();
    plist_dict_set_item(command, "type", plist_new_string("iAPSendMessage"));
    plist_dict_set_item(params, "data", plist_new_data((const char *)bytes, size));
    plist_dict_set_item(command, "params", params);
    char *body = NULL;
    uint32_t length = 0;
    int rc = plist_to_bin(command, &body, &length);
    plist_free(command);
    if (!rc) rc = event_command(s, body, length);
    if (body) sodium_memzero(body, length);
    plist_mem_free(body);
    if (rc) { t->failed = true; (void)stopped(s, C703_SESSION_STOP_TUNNEL); }
    return rc;
}

static int refresh_video(struct session *s) {
    if (!s->cfg->take_keyframe_request || !s->rtsp.recording || !s->events.live || s->event_fd < 0) return 0;
    if (s->cfg->take_keyframe_request(s->cfg->screen_context)) s->keyframe_pending = true;
    const bool input_due = s->input_refresh_after && ms() >= s->input_refresh_after;
    if ((!s->keyframe_pending && !input_due) || !c703_net_screen_drained(&s->media)) return 0;
    plist_t command = plist_new_dict();
    plist_dict_set_item(command, "type", plist_new_string("forceKeyFrame"));
    char *body = NULL;
    uint32_t length = 0;
    int result = plist_to_bin(command, &body, &length);
    plist_free(command);
    if (!result) result = event_command(s, body, length);
    if (body) plist_mem_free(body);
    if (!result) {
        const bool recovery = s->keyframe_pending;
        s->keyframe_pending = false;
        s->input_refresh_after = 0;
        if (recovery && s->cfg->screen_caught_up) s->cfg->screen_caught_up(s->cfg->screen_context);
    }
    return result;
}

static int send_hid_report(struct session *s, enum c703_hid_action action) {
    uint8_t report[C703_HID_REPORT_SIZE], *body = NULL;
    size_t size = 0;
    if (!c703_hid_report(action, report) || c703_hid_build_command(report, &body, &size))
        return stopped(s, C703_SESSION_STOP_HID);
    int result = event_command(s, body, size);
    c703_hid_free_command(body);
    return result;
}

static int request_siri(struct session *s) {
    /* Match the existing iOS receiver's momentary Siri press/release. */
    for (uint64_t action = 2; action <= 3; ++action) {
        plist_t command = plist_new_dict(), params = plist_new_dict();
        plist_dict_set_item(command, "type", plist_new_string("requestSiri"));
        plist_dict_set_item(params, "siriAction", plist_new_uint(action));
        plist_dict_set_item(command, "params", params);
        char *body = NULL;
        uint32_t size = 0;
        int result = plist_to_bin(command, &body, &size);
        plist_free(command);
        if (!result) result = event_command(s, body, size);
        plist_mem_free(body);
        if (result) return stopped(s, C703_SESSION_STOP_HID);
    }
    return 0;
}

static int hid_step(struct session *s, short events, bool ready) {
    const struct c703_hid_source *source = s->cfg->hid;
    if (!(events & POLLIN)) { s->hid_failed = true; return 0; }
    enum c703_hid_action action = C703_HID_NONE;
    int got = source->next(source->context, &action);
    if (got < 0) s->hid_failed = true;
    if (got != 1 || action <= C703_HID_NONE || action >= C703_HID_ACTION_COUNT || !ready ||
        !s->rtsp.recording || !s->events.live || s->event_fd < 0) return 0;
    int result;
    if (action == C703_HID_SIRI) result = request_siri(s);
    else {
        if (send_hid_report(s, action)) return -1;
        result = send_hid_report(s, C703_HID_NONE);
    }
    /* Stock Cedar published only 23/24 finite frames until another input.
     * After owned input/animation settles, request one fresh authenticated
     * picture. Do not flush EOS (which broke continuation), change reference
     * buffers, or turn the key-frame response into another refresh request. */
    if (!result && s->cfg->take_keyframe_request) s->input_refresh_after = ms() + 100u;
    return result;
}

static int tunnel_records(void *context, const uint8_t *data, size_t size) {
    struct session *s = context;
    struct tunnel *t = s->tunnel;
    while (size) {
        size_t target = 4;
        if (t->used >= 4) {
            const uint8_t *p = t->package;
            target = (size_t)p[0] << 24 | (size_t)p[1] << 16 | (size_t)p[2] << 8 | (size_t)p[3];
            if (target < TUNNEL_HEADER || target > sizeof(t->package))
                return stopped(s, C703_SESSION_STOP_TUNNEL_RECORD);
        }
        size_t n = target - t->used;
        if (n > size) n = size;
        memcpy(t->package + t->used, data, n);
        t->used += n;
        data += n;
        size -= n;
        if (target == 4 || t->used != target) continue;
        s->deadline = ms() + s->cfg->idle_ms;
        if (target > TUNNEL_HEADER && !memcmp(t->package + 16, "comm", 4) &&
            (s->cfg->tunnel_ops->receive(s->cfg->tunnel_context, t->package + TUNNEL_HEADER,
                                         target - TUNNEL_HEADER) || t->failed))
            return stopped(s, C703_SESSION_STOP_TUNNEL);
        sodium_memzero(t->package, t->used);
        t->used = 0;
    }
    return 0;
}

static int tunnel_step(struct session *s, uint8_t *buffer, size_t size) {
    struct tunnel *t = s->tunnel;
    if (t->fd < 0) {
        int fd = c703_net_accept_tunnel(&s->media);
        if (fd == -2) return 0;
        if (fd < 0) return stopped(s, C703_SESSION_STOP_TUNNEL);
        t->fd = fd;
        return 0;
    }
    ssize_t n = recv(t->fd, buffer, size, 0);
    if (n < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK)) return 0;
    if (n <= 0) return stopped(s, n ? C703_SESSION_STOP_TUNNEL : C703_SESSION_STOP_TUNNEL_EOF);
    return c703_control_feed(&t->receive, buffer, (size_t)n, tunnel_records, s) ?
        stopped(s, C703_SESSION_STOP_TUNNEL_RECORD) : 0;
}

static int input(struct session *s, const uint8_t *p, size_t n) {
    while (n && !s->control.live) {
        /* Bytewise only until M4; honour the boundary even when the first
         * encrypted record arrives in the same recv as the final plaintext. */
        if (c703_rtsp_feed(&s->parser, p++, 1, request_plain, s))
            return stopped(s, C703_SESSION_STOP_RTSP_PARSE);
        --n;
        if (s->control.live && c703_rtsp_init(&s->parser, s->body, sizeof(s->body)))
            return stopped(s, C703_SESSION_STOP_INITIALIZATION);
    }
    if (n && c703_control_feed(&s->control, p, n, open_records, s))
        return stopped(s, C703_SESSION_STOP_CONTROL_RECORD);
    return 0;
}

int c703_session_run_interruptible(int fd, const struct c703_session_config *cfg, int cancel_fd) {
    int result = C703_AP_INVALID;
    enum c703_session_stop_reason reason = C703_SESSION_STOP_INVALID;
    struct session *s = NULL;
    if (fd < 0) return result;
    if (!cfg || !cfg->receiver_id || !cfg->signing_key || !cfg->lookup ||
        !cfg->handshake_ms || cfg->handshake_ms > 60000 ||
        !cfg->idle_ms || cfg->idle_ms > 120000 ||
        (cfg->tunnel_ops && (!cfg->tunnel_ops->start || !cfg->tunnel_ops->receive ||
                            !cfg->tunnel_ops->stop)) ||
        cfg->info_plist_size > C703_RTSP_BODY || (cfg->info_plist_size && !cfg->info_plist) ||
        !endpoint_matches(fd, cfg->local, cfg->peer)) goto done;
    reason = C703_SESSION_STOP_INITIALIZATION;
#ifdef SO_NOSIGPIPE
    const int enabled = 1;
    if (setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled))) goto done;
#endif
    if (fcntl(fd, F_SETFL, O_NONBLOCK) || fcntl(fd, F_SETFD, FD_CLOEXEC)) goto done;
    s = calloc(1, sizeof(*s));
    if (!s) goto done;
    s->fd = fd;
    s->event_fd = -1;
    s->cancel_fd = cancel_fd;
    s->cfg = cfg;
    if (c703_rtsp_init(&s->parser, s->body, sizeof(s->body)) ||
        c703_net_media_init(&s->media, cfg->local, cfg->peer, cfg->screen_buffer,
                            cfg->screen_capacity, cfg->on_screen, cfg->screen_context))
        goto done;
    c703_net_media_interface(&s->media, cfg->interface_name);
    s->deadline = ms() + cfg->handshake_ms;
    uint8_t buffer[8192];
    result = C703_AP_SINK;
    reason = C703_SESSION_STOP_UNKNOWN;
    for (;;) {
        const uint64_t now = ms();
        if (now >= s->deadline) {
            (void)stopped(s, s->control.live ? C703_SESSION_STOP_IDLE_DEADLINE : C703_SESSION_STOP_HANDSHAKE_DEADLINE);
            break;
        }
        const int mediafd = s->media.screen_peer >= 0 ? s->media.screen_peer : s->media.screen_listener;
        const int eventfd = s->event_fd >= 0 ? s->event_fd : s->media.events;
        int timing = s->media.timing, keepalive = s->media.keepalive;
        int tunnelfd = -1;
        uint64_t next = s->deadline;
        if (s->tunnel) {
            struct tunnel *t = s->tunnel;
            if (!t->started && t->fd >= 0 && s->event_fd >= 0) {
                t->started = true;
                if (cfg->tunnel_ops->start(cfg->tunnel_context, tunnel_send, s) || t->failed) {
                    (void)stopped(s, C703_SESSION_STOP_TUNNEL);
                    break;
                }
            }
            tunnelfd = t->started ? t->fd : s->media.tunnel_listener;
            if (t->started && cfg->tunnel_ops->tick) {
                uint64_t tunnel_next = UINT64_MAX;
                if (cfg->tunnel_ops->tick(cfg->tunnel_context, ms(), &tunnel_next) || t->failed) {
                    (void)stopped(s, C703_SESSION_STOP_TUNNEL);
                    break;
                }
                if (tunnel_next < next) next = tunnel_next > now ? tunnel_next : now;
            }
        }
        if (timing >= 0 && !s->clock_started) {
            c703_clock_init(&s->clock, cfg->peer, s->media.peer_timing_port, now, ntp());
            s->clock_started = true;
        }
        if (s->tunnel && !s->tunnel->started) {
            if (now >= s->tunnel_deadline) { (void)stopped(s, C703_SESSION_STOP_TUNNEL_DEADLINE); break; }
            if (s->tunnel_deadline < next) next = s->tunnel_deadline;
        }
        if (timing >= 0) {
            if (c703_clock_tick(&s->clock, timing, now)) { (void)stopped(s, C703_SESSION_STOP_TIMING); break; }
            if (s->clock.port && s->clock.next_ms < next) next = s->clock.next_ms;
        }
        if (s->input_refresh_after > now && s->input_refresh_after < next)
            next = s->input_refresh_after;
        const int audio_data = s->audio.active ? s->audio.data : -1;
        const int audio_control = s->audio.active ? s->audio.control : -1;
        const int hidfd = cfg->hid && cfg->hid->next && !s->hid_failed ? cfg->hid->fd : -1;
        const bool audio_ready = s->rtsp.recording;
        const bool hid_ready = s->rtsp.recording && s->events.live && s->event_fd >= 0;
        struct pollfd fds[] = {{fd, POLLIN, 0}, {mediafd, POLLIN, 0},
                                {timing, POLLIN, 0}, {keepalive, POLLIN, 0}, {eventfd, POLLIN, 0},
                                {cancel_fd, POLLIN, 0}, {tunnelfd, POLLIN, 0},
                                {audio_data, POLLIN, 0}, {audio_control, POLLIN, 0}, {hidfd, POLLIN, 0}};
        int poll_result = poll(fds, sizeof(fds) / sizeof(*fds), (int)(next - now));
        if (poll_result < 0 && errno == EINTR) continue;
        if (poll_result < 0) { (void)stopped(s, C703_SESSION_STOP_POLL); break; }
        if (!poll_result) {
            if (refresh_video(s)) { (void)stopped(s, C703_SESSION_STOP_EVENT_WRITE); break; }
            continue;
        }
        if (fds[5].revents) { (void)stopped(s, C703_SESSION_STOP_CANCELLED); break; }
        if (fds[0].revents) {
            ssize_t n = recv(fd, buffer, sizeof(buffer), 0);
            if (n < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK)) continue;
            const bool already_verified = s->control.live;
            s->control_progress = false;
            if (n <= 0) { (void)stopped(s, n ? C703_SESSION_STOP_CONTROL_IO : C703_SESSION_STOP_CONTROL_EOF); break; }
            if (input(s, buffer, (size_t)n)) break;
            if (s->rtsp.closed) {
                result = s->rtsp.teardown ? 0 : C703_AP_SINK;
                (void)stopped(s, s->rtsp.teardown ? C703_SESSION_STOP_TEARDOWN : C703_SESSION_STOP_RTSP_CLOSED);
                break;
            }
            if (s->control.live && (!already_verified || s->control_progress))
                s->deadline = ms() + cfg->idle_ms;
        }
        /* Hardware decode is synchronous. Send already queued input before
         * consuming another video batch, while retaining control/cancel order. */
        if (fds[9].revents && hid_step(s, fds[9].revents, hid_ready)) {
            (void)stopped(s, C703_SESSION_STOP_HID); break;
        }
        if (fds[1].revents && s->media.initialized) {
            const uint64_t before = s->media.screen.counter;
            if (c703_net_screen_step(&s->media)) {
                (void)stopped(s, C703_SESSION_STOP_MEDIA); break;
            }
            /* Only successfully authenticated frames extend idle time;
             * accepting a socket or receiving partial bytes does not. */
            if (s->media.screen.counter != before) {
                const uint64_t arrived = ms();
                s->deadline = arrived + cfg->idle_ms;
                if (s->input_refresh_after) s->input_refresh_after = arrived + 100u;
            }
        }
        if (fds[2].revents && c703_clock_receive(&s->clock, timing, ms())) {
            (void)stopped(s, C703_SESSION_STOP_TIMING); break;
        }
        /* Keepalive is a one-way signal. Discard it without replying or
         * extending the authenticated TCP session deadline. */
        if (fds[3].revents) (void)recv(keepalive, buffer, sizeof(buffer), 0);
        if (fds[4].revents && event_step(s, buffer, sizeof(buffer))) break;
        if (s->tunnel && fds[6].revents && tunnel_step(s, buffer, sizeof(buffer))) break;
        if (s->audio.active && audio_data == s->audio.data && fds[7].revents &&
            (!(fds[7].revents & POLLIN) || c703_audio_receive(&s->audio, audio_ready && s->rtsp.recording)))
            c703_rtsp_stop_audio(&s->rtsp);
        if (s->audio.active && audio_control == s->audio.control && fds[8].revents) {
            if (fds[8].revents & POLLIN) c703_audio_consume_control(&s->audio);
            else c703_rtsp_stop_audio(&s->rtsp);
        }
        if (refresh_video(s)) { (void)stopped(s, C703_SESSION_STOP_EVENT_WRITE); break; }
    }
done:
    if (s) {
        if (s->stop_reason != C703_SESSION_STOP_NONE) reason = s->stop_reason;
        if (s->tunnel) {
            struct tunnel *t = s->tunnel;
            if (t->started) {
                t->started = false;
                cfg->tunnel_ops->stop(cfg->tunnel_context);
            }
            if (t->fd >= 0) close(t->fd);
            sodium_memzero(t, sizeof(*t));
            free(t);
        }
        if (s->event_fd >= 0) close(s->event_fd);
        c703_rtsp_close(&s->rtsp);
        c703_audio_close(&s->audio);
        c703_net_media_close(&s->media);
        c703_setup_free(s->setup);
        sodium_memzero(s, sizeof(*s));
        free(s);
    }
    close(fd);
    if (cfg && cfg->on_stop) cfg->on_stop(cfg->stop_context, reason, result);
    return result;
}

int c703_session_run(int fd, const struct c703_session_config *cfg) {
    return c703_session_run_interruptible(fd, cfg, -1);
}
