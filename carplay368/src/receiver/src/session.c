/* SPDX-License-Identifier: GPL-3.0-only */
#define _POSIX_C_SOURCE 200809L
#include "c703_session.h"
#include "c703_mfi_sap.h"
#include "c703_clock.h"
#include "c703_trace.h"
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
enum {
    PAIRING_TRIES = 12,         /* refused steps, on one connection */
    LOG_LINES = 160,            /* of one session */
    PICTURE_MS = 2000,          /* nothing to see yet: a whole picture is asked for, */
    PICTURE_TRIES = 6,          /* so often, and then the session ends: the phone calls again */
    QUIET_MS = 100,             /* after the last picture: does the decoder keep one back? */
    KEYFRAME_MS = 500,          /* and never faster than this */
    ANOTHER_MS = 5000,          /* a connection ended before it was verified: for the next */
    SCREEN_AGAIN_MS = 8000,     /* the phone begins a stream that broke off anew, or the session ends */
    CLOCK_ERRORS = 100
};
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
    unsigned tunnels, screens;      /* those of rtsp that were seen here */
    uint8_t body[C703_RTSP_BODY], reply[C703_AP_CONTROL_MAX], record[C703_AP_CONTROL_MAX];
    uint8_t event_body[8192];
    uint8_t cipher[C703_AP_CONTROL_MAX + C703_AP_CONTROL_OVERHEAD];
    int fd, event_fd, cancel_fd;
    uint32_t event_sequence;
    uint64_t deadline, tunnel_deadline, quiet_at;
    uint64_t screen_deadline, picture_due, keyframe_next;   /* 0: none */
    enum c703_session_stop_reason stop_reason;
    unsigned refusals, lines, picture_tries, clock_errors;
    bool clock_started, handoff_reported, hid_failed, feedback_told;
    bool keyframe_pending;
};

const char *c703_session_stop_name(enum c703_session_stop_reason reason) {
    static const char *const names[] = {
        "none", "invalid_config", "initialization", "cancelled", "handshake_deadline", "idle_deadline",
        "poll_error", "control_eof", "control_io", "control_write", "pair_setup_rejected",
        "pair_verify_rejected", "auth_setup_rejected", "control_record", "rtsp_parse", "rtsp_handler",
        "rtsp_closed", "event_eof", "event_io", "event_write", "event_record", "event_parse", "media",
        "timing", "tunnel", "tunnel_eof", "tunnel_record", "tunnel_deadline", "hid_send", "teardown", "no_picture", "unknown"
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

/* The phone is there. */
static void heard(struct session *s) {
    const uint64_t now = ms();
    s->deadline = now + (s->rtsp.recording ? s->cfg->idle_ms : s->cfg->handshake_ms);
    if (s->cfg->pulse) atomic_store(&s->cfg->pulse->heard_ms, now);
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
    if (r->sequenced) (void)snprintf(sequence, sizeof(sequence), "CSeq: %u\r\n", r->cseq);
    const char *reason = status == 200 ? "OK" : status == 400 ? "Bad Request" :
                         status == 470 ? "Connection Authorization Required" : "Not Found";
    int h = snprintf((char *)header, capacity, "%s %u %s\r\n%s%s%s%sContent-Length: %zu\r\n\r\n",
                     r->rtsp ? "RTSP/1.0" : "HTTP/1.1", status, reason, sequence,
                     mime ? "Content-Type: " : "", mime ? mime : "", mime ? "\r\n" : "", n);
    return h < 0 || (size_t)h >= capacity ? -1 : h;
}

/* A line for each request: words of the protocol and numbers. A path that could hold anything else
 * is not written, and nothing of what the phone says in it. */
static void answered(struct session *s, const struct c703_rtsp_request *r, unsigned status, size_t size) {
    static const char plain[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-/";
    const bool feedback = c703_rtsp_path(r, "/feedback");
    if ((feedback && s->feedback_told && status == 200) || s->lines >= LOG_LINES) return;
    s->feedback_told |= feedback;
    ++s->lines;
    const size_t n = strlen(r->target);
    const bool known = r->target[0] == '/' && n <= 32 && strspn(r->target, plain) == n;
    const char *command = c703_rtsp_path(r, "/command") && s->rtsp.command ? s->rtsp.command : "";
    trace("AIR %s %s%s%s %zu: %u %zu", r->method, known ? r->target : "*", *command ? " " : "", command,
          r->length + r->skipped, status, size);
}

static int write_control_record(struct session *s, const uint8_t *plain, size_t size) {
    size_t sealed;
    if (c703_control_seal(&s->control, plain, size, s->cipher, sizeof(s->cipher), &sealed))
        return stopped(s, C703_SESSION_STOP_CONTROL_RECORD);
    return write_all(s, s->cipher, sealed);
}

/* In clear until the two know each other, then in records: the header with as much of the body as
 * there is room for, and the rest. */
static int respond(struct session *s, const struct c703_rtsp_request *r, unsigned status,
                   const char *mime, const uint8_t *body, size_t n) {
    const int prefix = response_header(s->record, sizeof(s->record), r, status, mime, n);
    if (prefix < 0) return stopped(s, C703_SESSION_STOP_RTSP_HANDLER);
    const size_t h = (size_t)prefix;
    answered(s, r, status, n);
    if (!s->control.live) return write_all(s, s->record, h) || (n && write_all(s, body, n)) ? -1 : 0;
    size_t count = sizeof(s->record) - h;
    if (count > n) count = n;
    if (count) memcpy(s->record + h, body, count);
    if (write_control_record(s, s->record, h + count)) return -1;
    for (size_t offset = count; offset < n; offset += count) {
        count = n - offset < C703_AP_CONTROL_MAX ? n - offset : C703_AP_CONTROL_MAX;
        if (write_control_record(s, body + offset, count)) return -1;
    }
    return 0;
}

static const char plist_mime[] = "application/x-apple-binary-plist", pairing_mime[] = "application/pairing+tlv8";

static bool info_requested(const struct c703_rtsp_request *r, const struct c703_session_config *cfg) {
    return cfg->info_plist_size && c703_rtsp_path(r, "/info") &&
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

/* A step that cannot be is answered in the pairing's own words (state, "authentication"), and the
 * phone may begin again on the same connection. That is how it learns that this receiver no longer
 * is the one it remembers. */
static int pairing_refused(struct session *s, const struct c703_rtsp_request *r, unsigned step) {
    const uint8_t body[] = {6, 1, (uint8_t)(step ? step + 1 : 2), 7, 1, 2};
    trace("AIR pairing step %u refused", step);
    if (++s->refusals > PAIRING_TRIES)
        return stopped(s, c703_rtsp_path(r, "/pair-setup") ? C703_SESSION_STOP_SETUP_REJECTED : C703_SESSION_STOP_VERIFY_REJECTED);
    return respond(s, r, 200, pairing_mime, body, sizeof(body));
}

static int pair_setup(struct session *s, const struct c703_rtsp_request *r) {
    const struct c703_session_config *cfg = s->cfg;
    const unsigned step = pairing_step(r);
    size_t n = 0;
    if (!cfg->setup_pin || !cfg->save) return respond(s, r, 404, NULL, NULL, 0);
    if (step == 1) {
        c703_setup_free(s->setup);
        s->setup = c703_setup_new(cfg->setup_pin);
        if (!s->setup) return stopped(s, C703_SESSION_STOP_INITIALIZATION);
    }
    int rc = !s->setup || c703_setup_step(s->setup, r->body, r->length, cfg->receiver_id, cfg->receiver_id_size,
                                          cfg->signing_key, s->reply, sizeof(s->reply), &n);
    /* Kept before the last answer is sent: a phone that has it takes the two for paired. */
    if (!rc && step == 5 && (rc = c703_setup_commit(s->setup, cfg->save, cfg->pair_context)))
        trace("AIR the pairing cannot be kept");
    if (rc || step == 5) {
        c703_setup_free(s->setup);
        s->setup = NULL;
    }
    return rc ? pairing_refused(s, r, step) : respond(s, r, 200, pairing_mime, s->reply, n);
}

static int pair_verify(struct session *s, const struct c703_rtsp_request *r) {
    const struct c703_session_config *cfg = s->cfg;
    const unsigned step = pairing_step(r);
    size_t n = 0;
    if (step != 3) {
        c703_pv_close(&s->pv);
        s->pv = (struct c703_pv){0};
        return c703_pv_m1(&s->pv, r->body, r->length, cfg->receiver_id, cfg->receiver_id_size, cfg->signing_key,
                          s->reply, sizeof(s->reply), &n) ?
            pairing_refused(s, r, step) : respond(s, r, 200, pairing_mime, s->reply, n);
    }
    if (c703_pv_m3(&s->pv, r->body, r->length, cfg->lookup, cfg->pair_context, s->reply, sizeof(s->reply), &n))
        return pairing_refused(s, r, step);
    if (respond(s, r, 200, pairing_mime, s->reply, n)) return -1;
    if (c703_control_init(&s->control, &s->pv) ||
        c703_rtsp_session_init(&s->rtsp, &s->pv, c703_net_media_ops(), &s->media))
        return stopped(s, C703_SESSION_STOP_INITIALIZATION);
    s->rtsp.tunnel_enabled = cfg->tunnel_ops != NULL;
    if (cfg->audio_ops && cfg->audio_formats) {
        static const struct c703_rtsp_audio_ops ops = {open_audio, close_audio};
        s->rtsp.audio_ops = &ops;
        s->rtsp.audio_context = s;
        s->rtsp.audio_formats = cfg->audio_formats & C703_AUDIO_LPCM_FORMATS;
    }
    if (cfg->pulse) atomic_store(&cfg->pulse->verified, true);
    return 0;
}

/* The accessory shows who it is once more. This changes nothing in the session. */
static int auth_setup(struct session *s, const struct c703_rtsp_request *r) {
    size_t n = 0;
    if (!s->cfg->mfi || c703_mfi_sap_v3(s->cfg->mfi, r->body, r->length, s->reply, sizeof(s->reply), &n))
        return respond(s, r, 400, NULL, NULL, 0);
    return respond(s, r, 200, "application/octet-stream", s->reply, n);
}

/* What changes the session needs a phone that has shown who it is. */
static bool needs_pairing(const struct c703_rtsp_request *r) {
    static const char *const methods[] = {"SETUP", "RECORD", "TEARDOWN", "SET_PARAMETER"};
    for (size_t i = 0; i < sizeof(methods) / sizeof(*methods); ++i)
        if (!strcmp(r->method, methods[i])) return true;
    return c703_rtsp_path(r, "/command") || c703_rtsp_path(r, "/feedback");
}

static int request_plain(void *context, const struct c703_rtsp_request *r) {
    struct session *s = context;
    heard(s);
    if (c703_rtsp_path(r, "/pair-setup")) return pair_setup(s, r);
    if (c703_rtsp_path(r, "/pair-verify")) return pair_verify(s, r);
    if (c703_rtsp_path(r, "/auth-setup")) return auth_setup(s, r);
    if (info_requested(r, s->cfg)) return respond(s, r, 200, plist_mime, s->cfg->info_plist, s->cfg->info_plist_size);
    return respond(s, r, needs_pairing(r) ? 470 : 200, NULL, NULL, 0);
}

/* The iAP2 stream ends, the session goes on. Not from inside a callback of the stream. */
static void tunnel_close(struct session *s) {
    struct tunnel *t = s->tunnel;
    if (!t) return;
    if (t->started) {
        t->started = false;
        s->cfg->tunnel_ops->stop(s->cfg->tunnel_context);
    }
    s->tunnel = NULL;
    if (t->fd >= 0) close(t->fd);
    sodium_memzero(t, sizeof(*t));
    free(t);
}

/* What went wrong with the iAP2 stream is not the end of the session, unless the events, which it
 * speaks through, are gone too. */
static int tunnel_failed(struct session *s, const char *what) {
    if (s->stop_reason != C703_SESSION_STOP_NONE) return -1;
    trace("AIR iAP2 stream: %s", what);
    s->rtsp.tunnel = false;
    tunnel_close(s);
    return 0;
}

static void screen_ended(struct session *s) {
    s->picture_due = 0;
    s->quiet_at = 0;
    s->keyframe_pending = false;
    if (s->cfg->screen_ended) s->cfg->screen_ended(s->cfg->stop_context);
}

/* What the last request changed in the streams. */
static int streams_changed(struct session *s, bool screen_before) {
    if (screen_before && (!s->rtsp.screen || s->screens != s->rtsp.screens)) screen_ended(s);
    if (s->screens != s->rtsp.screens) {
        s->screens = s->rtsp.screens;
        s->screen_deadline = 0;
        s->picture_tries = 0;
        s->picture_due = ms() + PICTURE_MS;
    }
    if (s->tunnel && (!s->rtsp.tunnel || s->tunnels != s->rtsp.tunnels)) tunnel_close(s);
    if (s->tunnels == s->rtsp.tunnels) return 0;
    s->tunnels = s->rtsp.tunnels;
    s->tunnel = calloc(1, sizeof(*s->tunnel));
    if (!s->tunnel) return stopped(s, C703_SESSION_STOP_INITIALIZATION);
    s->tunnel->fd = -1;
    s->tunnel_deadline = ms() + TUNNEL_CONNECT_MS;
    return c703_datastream_init(&s->tunnel->receive, &s->pv, s->rtsp.tunnel_seed) ?
        stopped(s, C703_SESSION_STOP_TUNNEL) : 0;
}

static int request_secure(void *context, const struct c703_rtsp_request *r) {
    struct session *s = context;
    const bool screen_before = s->rtsp.screen;
    size_t size = 0;
    if (info_requested(r, s->cfg)) {
        heard(s);
        return respond(s, r, 200, plist_mime, s->cfg->info_plist, s->cfg->info_plist_size);
    }
    if (c703_rtsp_path(r, "/auth-setup")) {
        heard(s);
        return auth_setup(s, r);
    }
    if (c703_rtsp_respond(&s->rtsp, r, s->reply, sizeof(s->reply), &size))
        return stopped(s, C703_SESSION_STOP_RTSP_HANDLER);
    heard(s);
    answered(s, r, s->rtsp.status, s->rtsp.length);
    if (!s->rtsp.closed && streams_changed(s, screen_before)) return -1;
    if (write_control_record(s, s->reply, size)) return -1;
    if (s->rtsp.handoff_requested && !s->handoff_reported) {
        s->handoff_reported = true;
        if (s->cfg->tunnel_ops->handoff) s->cfg->tunnel_ops->handoff(s->cfg->tunnel_context);
    }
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
    heard(s);
    if (r->response) return 0;
    uint8_t reply[256];
    const int n = response_header(reply, sizeof(reply), r, 200, NULL, 0);
    size_t sealed = 0;
    if (n < 0 ||
        c703_control_seal(&s->events, reply, (size_t)n,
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
    if (!t->started || t->failed || !bytes || !size || size > 8192) return -1;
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
    if (rc) t->failed = true;
    return rc;
}

static bool screen_seen(const struct session *s) {
    return s->cfg->screen_seen ? s->cfg->screen_seen(s->cfg->screen_context) : s->media.screen.configured;
}

/* A whole picture is asked for when one was lost, when the decoder keeps one back, and as long as a
 * new stream shows nothing. */
static int refresh_video(struct session *s) {
    const uint64_t now = ms();
    if (s->picture_due && now >= s->picture_due) {
        if (++s->picture_tries > PICTURE_TRIES) return stopped(s, C703_SESSION_STOP_NO_PICTURE);
        trace("AIR no picture yet, bytes %llu", (unsigned long long)s->media.screen.total);
        s->picture_due = now + PICTURE_MS;
        s->keyframe_pending = true;
    }
    if (s->quiet_at && now >= s->quiet_at) s->quiet_at = 0;
    if (!s->rtsp.screen || !s->rtsp.recording || !s->events.live || s->event_fd < 0) return 0;
    if (s->media.screen.lost || (s->cfg->take_keyframe_request && s->cfg->take_keyframe_request(s->cfg->screen_context)))
        s->keyframe_pending = true;
    s->media.screen.lost = false;
    if (!s->keyframe_pending || now < s->keyframe_next || !c703_net_screen_drained(&s->media)) return 0;
    s->keyframe_next = now + KEYFRAME_MS;
    plist_t command = plist_new_dict();
    plist_dict_set_item(command, "type", plist_new_string("forceKeyFrame"));
    char *body = NULL;
    uint32_t length = 0;
    int result = plist_to_bin(command, &body, &length);
    plist_free(command);
    if (!result) result = event_command(s, body, length);
    if (body) plist_mem_free(body);
    if (!result) s->keyframe_pending = false;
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
            if (target < TUNNEL_HEADER || target > sizeof(t->package)) return -1;
        }
        size_t n = target - t->used;
        if (n > size) n = size;
        memcpy(t->package + t->used, data, n);
        t->used += n;
        data += n;
        size -= n;
        if (target == 4 || t->used != target) continue;
        heard(s);
        if (target > TUNNEL_HEADER && !memcmp(t->package + 16, "comm", 4) &&
            (s->cfg->tunnel_ops->receive(s->cfg->tunnel_context, t->package + TUNNEL_HEADER,
                                         target - TUNNEL_HEADER) || t->failed)) return -1;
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
        if (fd < 0) return tunnel_failed(s, "no connection");
        t->fd = fd;
        return 0;
    }
    ssize_t n = recv(t->fd, buffer, size, 0);
    if (n < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK)) return 0;
    if (n <= 0) return tunnel_failed(s, "ended by the phone");
    return c703_control_feed(&t->receive, buffer, (size_t)n, tunnel_records, s) ? tunnel_failed(s, "record") : 0;
}

/* Its clock. Called before each wait; *next is when to be back. */
static int tunnel_tick(struct session *s, uint64_t now, uint64_t *next) {
    const struct c703_session_config *cfg = s->cfg;
    struct tunnel *t = s->tunnel;
    if (!t->started && t->fd >= 0 && s->event_fd >= 0) {
        t->started = true;
        if (cfg->tunnel_ops->start(cfg->tunnel_context, tunnel_send, s) || t->failed) return tunnel_failed(s, "start");
    }
    if (!t->started) {
        if (now >= s->tunnel_deadline) return tunnel_failed(s, "the phone does not open it");
        if (s->tunnel_deadline < *next) *next = s->tunnel_deadline;
    } else if (cfg->tunnel_ops->tick) {
        uint64_t due = UINT64_MAX;
        if (cfg->tunnel_ops->tick(cfg->tunnel_context, ms(), &due) || t->failed) return tunnel_failed(s, "link");
        if (due < *next) *next = due > now ? due : now;
    }
    return 0;
}

static void screen_step(struct session *s) {
    const uint64_t before = s->media.screen.counter, bytes = s->media.screen.total;
    const int rc = c703_net_screen_step(&s->media);
    if (rc) {
        /* The phone may begin another; that is up to it for some seconds. */
        trace("AIR screen stream ended %d", rc);
        s->rtsp.screen = false;
        s->screen_deadline = ms() + SCREEN_AGAIN_MS;
        screen_ended(s);
        return;
    }
    if (s->media.screen.total != bytes) heard(s);
    if (s->media.screen.counter == before) return;
    if (s->picture_due && screen_seen(s)) s->picture_due = 0;
    s->quiet_at = ms() + QUIET_MS + 1u;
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

static int session_open(struct session *s, int fd, const struct c703_session_config *cfg, int cancel_fd) {
    s->fd = fd;
    s->event_fd = -1;
    s->cancel_fd = cancel_fd;
    s->cfg = cfg;
    if (c703_rtsp_init(&s->parser, s->body, sizeof(s->body)) ||
        c703_net_media_init(&s->media, cfg->local, cfg->peer, cfg->screen_buffer,
                            cfg->screen_capacity, cfg->on_screen, cfg->screen_context)) return -1;
    c703_net_media_interface(&s->media, cfg->interface_name);
    heard(s);
    return 0;
}

static void session_close(struct session *s) {
    tunnel_close(s);
    if (s->event_fd >= 0) close(s->event_fd);
    c703_rtsp_close(&s->rtsp);
    c703_audio_close(&s->audio);
    c703_net_media_close(&s->media);
    c703_setup_free(s->setup);
    if (s->fd >= 0) close(s->fd);
    sodium_memzero(s, sizeof(*s));
}

/* An iPhone may open more than one connection before it settles on one: another part of it asks
 * what this is, or the first is given up. Until one is verified the newest counts, and one that
 * ends is waited for a moment. `fd` below 0: that. */
static int start_over(struct session *s, int fd) {
    const struct c703_session_config *cfg = s->cfg;
    const int cancel_fd = s->cancel_fd;
    session_close(s);
    if (session_open(s, fd, cfg, cancel_fd)) return stopped(s, C703_SESSION_STOP_INITIALIZATION);
    if (fd < 0) s->deadline = ms() + ANOTHER_MS;
    trace("AIR %s", fd < 0 ? "connection ended before it was verified" : "another connection");
    return 0;
}

static int another(struct session *s) {
    const int fd = c703_net_accept_control(&s->media, s->cfg->listener);
    if (fd < 0) return 0;
    /* Once one is verified the others are closed at once, as if nobody listened. */
    if (endpoint_matches(fd, s->cfg->local, s->cfg->peer) && !fcntl(fd, F_SETFL, O_NONBLOCK) &&
        !fcntl(fd, F_SETFD, FD_CLOEXEC) && !s->control.live) return start_over(s, fd);
    close(fd);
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
    const int opened = session_open(s, fd, cfg, cancel_fd);
    fd = -1;                    /* it is the session's now */
    if (opened) goto done;
    uint8_t buffer[8192];
    result = C703_AP_SINK;
    reason = C703_SESSION_STOP_UNKNOWN;
    for (;;) {
        const uint64_t now = ms();
        if (now >= s->deadline) {
            (void)stopped(s, s->fd < 0 ? C703_SESSION_STOP_CONTROL_EOF : s->rtsp.recording ? C703_SESSION_STOP_IDLE_DEADLINE :
                             C703_SESSION_STOP_HANDSHAKE_DEADLINE);
            break;
        }
        if (s->screen_deadline && now >= s->screen_deadline) { (void)stopped(s, C703_SESSION_STOP_MEDIA); break; }
        uint64_t next = s->deadline;
        if (s->screen_deadline && s->screen_deadline < next) next = s->screen_deadline;
        if (s->tunnel && tunnel_tick(s, now, &next)) break;
        const int mediafd = s->media.screen_peer >= 0 ? s->media.screen_peer : s->media.screen_listener;
        const int eventfd = s->event_fd >= 0 ? s->event_fd : s->media.events;
        const int timing = s->media.timing, keepalive = s->media.keepalive;
        const int tunnelfd = s->tunnel ? s->tunnel->fd >= 0 ? s->tunnel->fd : s->media.tunnel_listener : -1;
        if (timing >= 0 && !s->clock_started) {
            c703_clock_init(&s->clock, cfg->peer, s->media.peer_timing_port, now, ntp());
            s->clock_started = true;
        }
        if (timing >= 0) {
            if (c703_clock_tick(&s->clock, timing, now) && ++s->clock_errors > CLOCK_ERRORS) {
                (void)stopped(s, C703_SESSION_STOP_TIMING); break;
            }
            if (s->clock.port && s->clock.next_ms < next) next = s->clock.next_ms;
        }
        if (s->quiet_at > now && s->quiet_at < next) next = s->quiet_at;
        if (s->picture_due > now && s->picture_due < next) next = s->picture_due;
        if (s->keyframe_pending && s->keyframe_next > now && s->keyframe_next < next) next = s->keyframe_next;
        const int audio_data = s->audio.active ? s->audio.data : -1;
        const int audio_control = s->audio.active ? s->audio.control : -1;
        const int hidfd = cfg->hid && cfg->hid->next && !s->hid_failed ? cfg->hid->fd : -1;
        const bool audio_ready = s->rtsp.recording;
        const bool hid_ready = s->rtsp.recording && s->events.live && s->event_fd >= 0;
        const int listener = cfg->listener > 0 ? cfg->listener : -1;
        struct pollfd fds[] = {{s->fd, POLLIN, 0}, {mediafd, POLLIN, 0},
                                {timing, POLLIN, 0}, {keepalive, POLLIN, 0}, {eventfd, POLLIN, 0},
                                {cancel_fd, POLLIN, 0}, {tunnelfd, POLLIN, 0},
                                {audio_data, POLLIN, 0}, {audio_control, POLLIN, 0}, {hidfd, POLLIN, 0},
                                {listener, POLLIN, 0}};
        int poll_result = poll(fds, sizeof(fds) / sizeof(*fds), (int)(next - now));
        if (poll_result < 0 && errno == EINTR) continue;
        if (poll_result < 0) { (void)stopped(s, C703_SESSION_STOP_POLL); break; }
        if (!poll_result) {
            if (refresh_video(s)) { (void)stopped(s, C703_SESSION_STOP_EVENT_WRITE); break; }
            continue;
        }
        if (fds[5].revents) { (void)stopped(s, C703_SESSION_STOP_CANCELLED); break; }
        if (fds[10].revents) {
            if (another(s)) break;
            continue;
        }
        if (fds[0].revents) {
            ssize_t n = recv(s->fd, buffer, sizeof(buffer), 0);
            if (n < 0 && (errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK)) continue;
            if (n <= 0 && listener >= 0 && !s->control.live) {
                if (start_over(s, -1)) break;
                continue;
            }
            if (n <= 0) { (void)stopped(s, n ? C703_SESSION_STOP_CONTROL_IO : C703_SESSION_STOP_CONTROL_EOF); break; }
            if (input(s, buffer, (size_t)n)) break;
            if (s->rtsp.closed) {
                result = s->rtsp.teardown ? 0 : C703_AP_SINK;
                (void)stopped(s, s->rtsp.teardown ? C703_SESSION_STOP_TEARDOWN : C703_SESSION_STOP_RTSP_CLOSED);
                break;
            }
        }
        /* Hardware decode is synchronous. Send already queued input before
         * consuming another video batch, while retaining control/cancel order. */
        if (fds[9].revents && hid_step(s, fds[9].revents, hid_ready)) {
            (void)stopped(s, C703_SESSION_STOP_HID); break;
        }
        if (fds[1].revents && s->media.started &&
            (mediafd == s->media.screen_peer || mediafd == s->media.screen_listener)) screen_step(s);
        if (fds[2].revents && c703_clock_receive(&s->clock, timing, ms()) && ++s->clock_errors > CLOCK_ERRORS) {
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
        session_close(s);
        free(s);
    }
    if (fd >= 0) close(fd);
    if (cfg && cfg->on_stop) cfg->on_stop(cfg->stop_context, reason, result);
    return result;
}

int c703_session_run(int fd, const struct c703_session_config *cfg) {
    return c703_session_run_interruptible(fd, cfg, -1);
}
