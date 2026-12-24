/* SPDX-License-Identifier: GPL-3.0-only
 * Control exchange derived from DiPlay RtspMessage.kt and AirPlaySession.kt.
 */
#include "c703_rtsp.h"
#include "c703_audio.h"
#include "c703_trace.h"
#include <plist/plist.h>
#include <sodium.h>
#include <stdio.h>
#include <string.h>

static bool ascii_equal(const char *a, const char *b, size_t n) {
    if (strlen(b) != n) return false;
    for (size_t i = 0; i < n; ++i) {
        unsigned char c = (unsigned char)a[i];
        if (c >= 'A' && c <= 'Z') c = (unsigned char)(c + ('a' - 'A'));
        if (c != (unsigned char)b[i]) return false;
    }
    return true;
}

struct text { const char *p; size_t n; };

static bool named(struct text t, const char *name) { return ascii_equal(t.p, name, t.n); }

static bool decimal(struct text t, uint32_t max, uint32_t *result) {
    uint32_t value = 0;
    if (!t.n) return false;
    for (size_t i = 0; i < t.n; ++i) {
        if (t.p[i] < '0' || t.p[i] > '9') return false;
        uint32_t digit = (uint32_t)(t.p[i] - '0');
        if (digit > max || value > (max - digit) / 10u) return false;
        value = value * 10u + digit;
    }
    *result = value;
    return true;
}

static struct text cut_line(const char **at, const char *end) {
    const char *start = *at, *stop = memchr(start, '\n', (size_t)(end - start));
    *at = stop ? stop + 1 : end;
    if (!stop) stop = end;
    if (stop > start && stop[-1] == '\r') --stop;
    return (struct text){start, (size_t)(stop - start)};
}

static struct text cut_word(struct text *line) {
    const char *stop = memchr(line->p, ' ', line->n);
    const struct text word = {line->p, stop ? (size_t)(stop - line->p) : line->n};
    const size_t used = stop ? word.n + 1 : word.n;
    line->p += used;
    line->n -= used;
    return word;
}

static bool is_protocol(struct text t) {
    return t.n > 5 && (!memcmp(t.p, "RTSP/", 5) || !memcmp(t.p, "HTTP/", 5));
}

/* What keeps a header from being understood, or NULL. */
static const char *split_header(struct c703_rtsp_parser *s) {
    const char *at = (const char *)s->header, *const end = at + s->h_used - 4;  /* before the empty line */
    struct c703_rtsp_request req = {.body = s->body};
    struct text line = cut_line(&at, end), first = cut_word(&line);
    if (s->allow_response && is_protocol(first)) {
        uint32_t status;
        if (!decimal(cut_word(&line), 599, &status) || status < 100) return "status";
        req.response = true;
        req.rtsp = first.p[0] == 'R';
        req.status = status;
    } else {
        const struct text target = cut_word(&line);
        if (!first.n || first.n >= sizeof(req.method)) return "method";
        for (size_t i = 0; i < first.n; ++i)
            if ((first.p[i] < 'A' || first.p[i] > 'Z') && first.p[i] != '_') return "method";
        if (!target.n || target.n >= sizeof(req.target)) return "target";
        for (size_t i = 0; i < target.n; ++i)
            if ((unsigned char)target.p[i] < ' ') return "target";
        if (!is_protocol(line)) return "protocol";
        req.rtsp = line.p[0] == 'R';
        memcpy(req.method, first.p, first.n);
        memcpy(req.target, target.p, target.n);
    }
    bool sized = false;
    uint32_t size = 0;
    while (at < end) {
        line = cut_line(&at, end);
        const char *colon = memchr(line.p, ':', line.n);
        if (!colon) continue;
        const struct text name = {line.p, (size_t)(colon - line.p)};
        struct text value = {colon + 1, line.n - name.n - 1};
        while (value.n && (*value.p == ' ' || *value.p == '\t')) { ++value.p; --value.n; }
        while (value.n && (value.p[value.n - 1] == ' ' || value.p[value.n - 1] == '\t')) --value.n;
        uint32_t n = 0;
        if (named(name, "transfer-encoding")) return "encoding";
        if (named(name, "content-length")) {
            if (!decimal(value, C703_RTSP_SKIP, &n) || (sized && n != size)) return "length";
            size = n;
            sized = true;
        } else if (named(name, "cseq") && decimal(value, UINT32_MAX, &n)) {
            req.cseq = n;
            req.sequenced = true;
        }
    }
    if (size > s->capacity) req.skipped = size;
    else req.length = size;
    s->request = req;
    return NULL;
}

bool c703_rtsp_path(const struct c703_rtsp_request *r, const char *path) {
    const size_t used = strcspn(r->target, "?#"), n = strlen(path);
    return used >= n && ascii_equal(r->target + used - n, path, n);
}

int c703_rtsp_init(struct c703_rtsp_parser *s, uint8_t *body, size_t cap) {
    if (!s || !body || !cap || cap > C703_RTSP_BODY) return C703_AP_INVALID;
    *s = (struct c703_rtsp_parser){.body = body, .capacity = cap};
    return 0;
}

int c703_rtsp_feed(struct c703_rtsp_parser *s, const uint8_t *p, size_t n,
                    c703_rtsp_request_fn handle, void *context) {
    if (!s || s->failed || !s->body || (!p && n) || !handle) return C703_AP_INVALID;
    const char *why;
    while (n) {
        if (!s->ready) {
            s->header[s->h_used++] = *p++;
            --n;
            if (s->h_used >= 4 && !memcmp(s->header + s->h_used - 4, "\r\n\r\n", 4)) {
                if ((why = split_header(s))) goto invalid;
                s->ready = true;
            } else {
                why = "header size";
                if (s->h_used == sizeof(s->header)) goto invalid;
                continue;
            }
        }
        const size_t size = s->request.length + s->request.skipped;     /* one of them is 0 */
        size_t take = size - s->b_used;
        if (take > n) take = n;
        if (take && !s->request.skipped) memcpy(s->body + s->b_used, p, take);
        p += take; n -= take; s->b_used += take;
        if (s->b_used != size) continue;
        int rc = handle(context, &s->request);
        sodium_memzero(s->body, s->request.length);
        s->b_used = s->h_used = 0;
        s->ready = false;
        if (rc) { s->failed = true; return C703_AP_SINK; }
    }
    return 0;
invalid:
    trace("AIR request refused: %s", why);
    s->failed = true;
    return C703_AP_INVALID;
}

int c703_rtsp_session_init(struct c703_rtsp_session *s, const struct c703_pv *pair,
                            const struct c703_rtsp_media_ops *ops, void *context) {
    if (!s || !c703_pv_control_ready(pair) || !ops ||
        !ops->open_base || !ops->open_screen || !ops->close) return C703_AP_DENIED;
    *s = (struct c703_rtsp_session){.pair = pair, .ops = ops, .context = context};
    return 0;
}

void c703_rtsp_close(struct c703_rtsp_session *s) {
    if (!s || !s->ops || s->closed) return;
    s->closed = true;
    c703_rtsp_stop_audio(s);
    s->ops->close(s->context);
}

void c703_rtsp_stop_audio(struct c703_rtsp_session *s) {
    if (!s || !s->audio) return;
    s->audio = false;
    s->audio_ops->close(s->audio_context);
}

static bool number(plist_t node, uint64_t *out) {
    if (plist_get_node_type(node) != PLIST_INT) return false;
    plist_get_uint_val(node, out);
    return true;
}

/* A sound stream must not begin again under the keys of an earlier one. */
static bool used_audio_id(const struct c703_rtsp_session *s, uint64_t id) {
    for (size_t i = 0; i < s->audio_count; ++i)
        if (s->audio_ids[i] == id) return true;
    return false;
}

static unsigned audio_sample_rate(const struct c703_rtsp_session *s, plist_t entry) {
    uint64_t length = 0, format;
    const char *kind = plist_get_string_ptr(plist_dict_get_item(entry, "audioType"), &length);
    if (!s->audio_ops || !s->audio_ops->open || !s->audio_ops->close || !kind || length != 5 ||
        memcmp(kind, "media", 5) || !number(plist_dict_get_item(entry, "audioFormat"), &format) ||
        !(format & s->audio_formats)) return 0;
    if (format == C703_AUDIO_LPCM_44100) return 44100;
    return format == C703_AUDIO_LPCM_48000 ? 48000 : 0;
}

static uint64_t big_endian(const uint8_t *p, unsigned width) {
    uint64_t value = 0;
    while (width--) value = (value << 8) | *p++;
    return value;
}

struct plist_bounds {
    const uint8_t *data, *table;
    unsigned offset_width, reference_width, objects, budget;
    size_t payload_budget;
    bool path[512];
};

/* Preflight container traversal before libplist allocates nodes. The stored
 * object count alone does not limit repeated reference expansion. */
static bool plist_node_ok(struct plist_bounds *b, uint64_t index, unsigned depth) {
    if (index >= b->objects || depth > 12 || !b->budget || b->path[index]) return false;
    --b->budget;
    size_t available = (size_t)(b->table - b->data);
    uint64_t offset = big_endian(b->table + index * b->offset_width, b->offset_width);
    if (offset < 8 || offset >= available) return false;
    const uint8_t *at = b->data + offset;
    unsigned type = *at >> 4;
    uint64_t len = *at++ & 15u;
    if (type == 0) return len == 0 || len == 8 || len == 9;
    if (type == 1) {
        if (len > 4 || ((size_t)1 << len) > (size_t)(b->table - at)) return false;
        return len != 4 || big_endian(at, 8) == 0;
    }
    if (type == 2 || type == 3)
        return (len == 3 || (type == 2 && len == 2)) &&
               ((size_t)1 << len) <= (size_t)(b->table - at);
    if (type != 4 && type != 5 && type != 6 && type != 10 && type != 13) return false;
    if (len == 15) {
        if (at == b->table || (*at >> 4) != 1 || (*at & 15u) > 3) return false;
        unsigned width = 1u << (*at++ & 15u);
        if (width > (size_t)(b->table - at)) return false;
        len = big_endian(at, width);
        at += width;
    }
    if (type <= 6) {
        unsigned width = type == 6 ? 2u : 1u;
        if (len > (size_t)(b->table - at) / width || len > b->payload_budget / width) return false;
        b->payload_budget -= (size_t)len * width;
        return true;
    }
    size_t refs = type == 13 ? 2u : 1u;
    if (len > 128 || len > (size_t)(b->table - at) / (refs * b->reference_width)) return false;
    b->path[index] = true;
    for (size_t i = 0; i < len * refs; ++i, at += b->reference_width)
        if (!plist_node_ok(b, big_endian(at, b->reference_width), depth + 1)) return false;
    b->path[index] = false;
    return true;
}

static bool bplist_header_ok(const uint8_t *p, size_t n) {
    if (!p || n < 40 || n > C703_RTSP_BODY || memcmp(p, "bplist00", 8)) return false;
    unsigned offset_width = p[n - 26], reference_width = p[n - 25];
    uint64_t objects = big_endian(p + n - 24, 8), root = big_endian(p + n - 16, 8);
    uint64_t table = big_endian(p + n - 8, 8);
    if (!offset_width || offset_width > 8 || !reference_width || reference_width > 8 ||
        !objects || objects > 512 || table < 8 || table > n - 32 ||
        objects * offset_width > n - 32 - table) return false;
    struct plist_bounds b = {p, p + table, offset_width, reference_width,
                             (unsigned)objects, 1024, 262144, {0}};
    return plist_node_ok(&b, root, 0);
}

static plist_t body_dict(const struct c703_rtsp_request *r) {
    plist_t root = NULL;
    if (bplist_header_ok(r->body, r->length) && !plist_from_bin((const char *)r->body, (uint32_t)r->length, &root) &&
        plist_get_node_type(root) == PLIST_DICT) return root;
    plist_free(root);
    return NULL;
}

/* The session itself: the ports for its clock, its events and its sign of life. Said again on the
 * same connection it is an update of what was agreed: the same answer. */
static unsigned setup_session(struct c703_rtsp_session *s, plist_t root, plist_t response) {
    if (!s->base) {
        uint64_t timing_port = 0, flag = 0;
        uint8_t flag_bool = 0;
        if (!number(plist_dict_get_item(root, "timingPort"), &timing_port) || timing_port > UINT16_MAX) timing_port = 0;
        plist_t keep = plist_dict_get_item(root, "keepAliveLowPower");
        if (plist_get_node_type(keep) == PLIST_BOOLEAN) plist_get_bool_val(keep, &flag_bool);
        else if (!number(keep, &flag)) flag = 0;
        const bool keepalive = flag_bool || flag;
        struct c703_rtsp_ports ports = {0};
        if (s->ops->open_base(s->context, (uint16_t)timing_port, keepalive, &ports) ||
            (timing_port && !ports.timing) || !ports.event || (keepalive && !ports.keepalive)) {
            c703_rtsp_close(s);
            return 503;
        }
        s->ports = ports;
        s->base = true;
    }
    plist_dict_set_item(response, "timingPort", plist_new_uint(s->ports.timing));
    plist_dict_set_item(response, "eventPort", plist_new_uint(s->ports.event));
    if (s->ports.keepalive) plist_dict_set_item(response, "keepAlivePort", plist_new_uint(s->ports.keepalive));
    /* Without "iAPChannel" an iPhone opens no iAP2 stream here, and iAP2 stays on Bluetooth. */
    plist_t features = plist_new_array();
    if (s->tunnel_enabled && s->ops->open_tunnel) plist_array_append_item(features, plist_new_string("iAPChannel"));
    plist_array_append_item(features, plist_new_string("viewAreas"));
    plist_dict_set_item(response, "enabledFeatures", features);
    return 200;
}

static unsigned open_screen(struct c703_rtsp_session *s, uint64_t id, plist_t reply) {
    uint8_t key[C703_AP_KEY];
    uint16_t port = 0;
    if (s->screen && s->ops->close_screen) s->ops->close_screen(s->context);
    s->screen = false;
    int rc = c703_pv_screen_key(s->pair, id, key);
    if (!rc) rc = s->ops->open_screen(s->context, key, &port);
    sodium_memzero(key, sizeof(key));
    if (rc || !port) return 503;
    s->screen = true;
    ++s->screens;
    plist_t accepted = plist_new_dict();
    plist_dict_set_item(accepted, "type", plist_new_uint(C703_RTSP_MAIN_SCREEN));
    plist_dict_set_item(accepted, "dataPort", plist_new_uint(port));
    plist_array_append_item(reply, accepted);
    return 200;
}

static unsigned open_tunnel(struct c703_rtsp_session *s, uint64_t seed, plist_t connection, plist_t reply) {
    uint16_t port = 0;
    if (s->ops->open_tunnel(s->context, &port) || !port) return 503;
    s->tunnel = true;
    s->tunnel_seed = seed;
    ++s->tunnels;
    plist_t accepted = plist_new_dict();
    plist_dict_set_item(accepted, "type", plist_new_uint(C703_RTSP_DATA_STREAM));
    plist_dict_set_item(accepted, "streamID", plist_new_uint(1));
    plist_dict_set_item(accepted, "dataPort", plist_new_uint(port));
    if (connection) plist_dict_set_item(accepted, "streamConnectionID", plist_copy(connection));
    plist_array_append_item(reply, accepted);
    return 200;
}

static void open_audio(struct c703_rtsp_session *s, uint64_t id, unsigned rate, plist_t reply) {
    uint8_t key[C703_AP_KEY];
    uint16_t data = 0, control = 0;
    int rc = c703_pv_screen_key(s->pair, id, key);
    if (!rc) rc = s->audio_ops->open(s->audio_context, key, rate, &data, &control);
    sodium_memzero(key, sizeof(key));
    if (!rc && data && control) {
        s->audio = true;
        s->audio_ids[s->audio_count++] = id;
        plist_t accepted = plist_new_dict();
        plist_dict_set_item(accepted, "type", plist_new_uint(C703_AUDIO_MAIN));
        plist_dict_set_item(accepted, "dataPort", plist_new_uint(data));
        plist_dict_set_item(accepted, "controlPort", plist_new_uint(control));
        plist_dict_set_item(accepted, "streamConnectionID", plist_new_uint(id));
        plist_array_append_item(reply, accepted);
    } else if (!rc) {
        s->audio_ops->close(s->audio_context);
    }
}

/* The iAP2 stream, by its name; other data streams are not for this dash. */
static bool is_iap2(plist_t entry) {
    static const char iap_uuid[] = "e9459fd0-bcad-4c45-820f-1e72447ef2f2";
    uint64_t size = 0;
    const char *uuid = plist_get_string_ptr(plist_dict_get_item(entry, "clientTypeUUID"), &size);
    return uuid && size == sizeof(iap_uuid) - 1 && ascii_equal(uuid, iap_uuid, (size_t)size);
}

/* What cannot be opened is left out of the answer; the phone goes on without it. */
static unsigned setup_streams(struct c703_rtsp_session *s, plist_t streams, plist_t response) {
    if (!s->base) return 455;
    if (plist_get_node_type(streams) != PLIST_ARRAY) return 400;
    plist_t reply = plist_new_array();
    plist_dict_set_item(response, "streams", reply);
    unsigned status = 200;
    for (uint32_t i = 0; status == 200 && i < plist_array_get_size(streams); ++i) {
        plist_t entry = plist_array_get_item(streams, i);
        uint64_t type = 0, id = 0;
        if (plist_get_node_type(entry) != PLIST_DICT || !number(plist_dict_get_item(entry, "type"), &type)) continue;
        plist_t connection = plist_dict_get_item(entry, "streamConnectionID");
        const bool has_id = number(connection, &id);
        if (type == C703_RTSP_MAIN_SCREEN && has_id) {
            status = open_screen(s, id, reply);
        } else if (type == C703_RTSP_DATA_STREAM && s->tunnel_enabled && s->ops->open_tunnel && is_iap2(entry)) {
            uint64_t seed;
            if (number(plist_dict_get_item(entry, "seed"), &seed))
                status = open_tunnel(s, seed, has_id ? connection : NULL, reply);
        } else if (type == C703_AUDIO_MAIN && has_id) {
            const unsigned rate = audio_sample_rate(s, entry);
            if (rate && !s->audio && !used_audio_id(s, id) &&
                s->audio_count < sizeof(s->audio_ids) / sizeof(*s->audio_ids)) open_audio(s, id, rate, reply);
        }
        trace("AIR stream %u of the phone, %u in the answer", (unsigned)type, plist_array_get_size(reply));
    }
    if (status == 503) c703_rtsp_close(s);
    return status;
}

static unsigned setup(struct c703_rtsp_session *s, const struct c703_rtsp_request *req, plist_t response) {
    plist_t root = body_dict(req);
    if (!root) return 400;
    plist_t streams = plist_dict_get_item(root, "streams");
    const unsigned status = streams ? setup_streams(s, streams, response) : setup_session(s, root, response);
    plist_free(root);
    return status;
}

/* The phone ends what it names. If it names no stream, the session. */
static void teardown(struct c703_rtsp_session *s, const struct c703_rtsp_request *r) {
    plist_t root = body_dict(r), streams = plist_dict_get_item(root, "streams");
    const uint32_t count = plist_get_node_type(streams) == PLIST_ARRAY ? plist_array_get_size(streams) : 0;
    unsigned known = 0;
    for (uint32_t i = 0; i < count; ++i) {
        uint64_t type = 0, id = 1;
        plist_t entry = plist_array_get_item(streams, i);
        if (plist_get_node_type(entry) != PLIST_DICT || !number(plist_dict_get_item(entry, "type"), &type)) continue;
        ++known;
        trace("AIR the phone ends stream %u", (unsigned)type);
        if (type == C703_RTSP_MAIN_SCREEN && s->screen) {
            if (s->ops->close_screen) s->ops->close_screen(s->context);
            s->screen = false;
        } else if (type == C703_AUDIO_MAIN) c703_rtsp_stop_audio(s);
        else if (type == C703_RTSP_DATA_STREAM) {
            /* Only the first of them is iAP2. */
            (void)number(plist_dict_get_item(entry, "streamID"), &id);
            if (id == 1) s->tunnel = false;
        }
    }
    plist_free(root);
    if (known) return;
    s->teardown = true;
    c703_rtsp_close(s);
}

/* What the phone tells the car. Everything is taken note of; one thing matters here: iAP2 leaves
 * Bluetooth. The names are for the log. */
static void command(struct c703_rtsp_session *s, const struct c703_rtsp_request *r) {
    static const char *const known[] = {"modesChanged", "disableBluetooth", "requestUI", "duckAudio", "unduckAudio",
                                        "hidSetInputMode", "updateVehicleInformation", "iAPSendMessage", "flushAudio"};
    plist_t root = body_dict(r);
    uint64_t size = 0;
    const char *type = plist_get_string_ptr(plist_dict_get_item(root, "type"), &size);
    s->command = "another";
    for (size_t i = 0; type && i < sizeof(known) / sizeof(*known); ++i)
        if (size == strlen(known[i]) && !memcmp(type, known[i], (size_t)size)) s->command = known[i];
    if (type && s->tunnel_enabled && (ascii_equal(type, "disablebluetooth", (size_t)size) ||
                                      ascii_equal(type, "disable-bluetooth", (size_t)size))) s->handoff_requested = true;
    plist_free(root);
}

int c703_rtsp_respond(struct c703_rtsp_session *s, const struct c703_rtsp_request *r,
                       uint8_t *out, size_t cap, size_t *written) {
    if (written) *written = 0;
    if (!s || s->closed || !c703_pv_control_ready(s->pair) || !r || !out || !written)
        return C703_AP_DENIED;
    unsigned status = 200;
    char *body = NULL;
    uint32_t n = 0;
    s->command = NULL;
    if (!strcmp(r->method, "SETUP")) {
        plist_t response = plist_new_dict();
        status = setup(s, r, response);
        if (status == 200 && plist_to_bin(response, &body, &n)) status = 503;
        plist_free(response);
    } else if (!strcmp(r->method, "RECORD")) {
        status = s->base ? 200u : 455u;
        if (status == 200) s->recording = true;
    } else if (!strcmp(r->method, "TEARDOWN")) {
        teardown(s, r);
    } else if (c703_rtsp_path(r, "/command")) {
        command(s, r);
    }
    s->status = status;
    bool success_plist = status == 200 && body;
    if (!success_plist) n = 0;
    s->length = n;
    char sequence[32] = {0};
    if (r->sequenced) (void)snprintf(sequence, sizeof(sequence), "CSeq: %u\r\n", r->cseq);
    const char *phrase = status == 200 ? "OK" : status == 400 ? "Bad Request" :
                         status == 455 ? "Method Not Valid in This State" : "Service Unavailable";
    int h = snprintf((char *)out, cap, "%s %u %s\r\n%s%sContent-Length: %u\r\n\r\n",
                     r->rtsp ? "RTSP/1.0" : "HTTP/1.1", status, phrase, sequence,
                     success_plist ? "Content-Type: application/x-apple-binary-plist\r\n" : "", n);
    int rc = C703_AP_NO_SPACE;
    if (h >= 0 && (size_t)h < cap && n <= cap - (size_t)h) {
        if (n) memcpy(out + (size_t)h, body, n);
        *written = (size_t)h + n;
        rc = 0;
    }
    plist_mem_free(body);
    if (rc || status == 503) c703_rtsp_close(s);
    return rc;
}
