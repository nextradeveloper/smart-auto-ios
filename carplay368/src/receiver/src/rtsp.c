/* SPDX-License-Identifier: GPL-3.0-only
 * Control exchange derived from DiPlay RtspMessage.kt and AirPlaySession.kt.
 */
#include "c703_rtsp.h"
#include "c703_audio.h"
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

static bool decimal(const char *p, uint32_t max, uint32_t *result) {
    uint32_t value = 0;
    if (!*p) return false;
    for (; *p; ++p) {
        if (*p < '0' || *p > '9') return false;
        uint32_t digit = (uint32_t)(*p - '0');
        if (digit > max || value > (max - digit) / 10u) return false;
        value = value * 10u + digit;
    }
    *result = value;
    return true;
}

static bool split_header(struct c703_rtsp_parser *s) {
    char *data = (char *)s->header;
    data[s->h_used - 2] = 0; /* last blank CRLF */
    for (size_t i = 0; i < s->h_used - 2; ++i) {
        unsigned char c = s->header[i];
        if ((c < ' ' && c != '\r' && c != '\n' && c != '\t') || c >= 127) return false;
        if (c == '\r' && s->header[i + 1] != '\n') return false;
        if (c == '\n' && (!i || s->header[i - 1] != '\r')) return false;
    }
    char *line_end = strstr(data, "\r\n");
    if (!line_end) return false;
    *line_end = 0;
    char *target = strchr(data, ' ');
    if (!target) return false;
    *target++ = 0;
    char *protocol = strchr(target, ' ');
    if (!protocol || protocol == target) return false;
    *protocol++ = 0;
    struct c703_rtsp_request req = {.body = s->body};
    if (s->allow_response && (!strcmp(data, "RTSP/1.0") || !strcmp(data, "HTTP/1.1"))) {
        req.response = true;
        req.rtsp = data[0] == 'R';
        uint32_t status;
        if (strlen(target) != 3 || !decimal(target, 599, &status) || status < 100) return false;
        req.status = status;
    } else {
        size_t method_n = strlen(data), target_n = strlen(target);
        if (!method_n || method_n >= sizeof(req.method) || target_n >= sizeof(req.target))
            return false;
        for (size_t i = 0; i < method_n; ++i)
            if (data[i] < 'A' || data[i] > 'Z') { if (data[i] != '_') return false; }
        if (strchr(target, '\t')) return false;
        if (!strcmp(protocol, "RTSP/1.0")) req.rtsp = true;
        else if (strcmp(protocol, "HTTP/1.1")) return false;
        memcpy(req.method, data, method_n + 1);
        memcpy(req.target, target, target_n + 1);
    }
    bool cseq = false, length = false;
    for (char *line = line_end + 2; *line; line = line_end + 2) {
        line_end = strstr(line, "\r\n");
        if (!line_end) return false;
        *line_end = 0;
        char *colon = strchr(line, ':');
        if (!colon || colon == line) return false;
        for (char *p = line; p < colon; ++p)
            if (!(('A' <= *p && *p <= 'Z') || ('a' <= *p && *p <= 'z') ||
                  ('0' <= *p && *p <= '9') || *p == '-')) return false;
        char *value = colon + 1, *end = line_end;
        while (*value == ' ' || *value == '\t') ++value;
        while (end > value && (end[-1] == ' ' || end[-1] == '\t')) *--end = 0;
        size_t name_n = (size_t)(colon - line);
        if (ascii_equal(line, "transfer-encoding", name_n)) return false;
        if (ascii_equal(line, "cseq", name_n)) {
            if (cseq || !decimal(value, UINT32_MAX, &req.cseq)) return false;
            cseq = true;
        } else if (ascii_equal(line, "content-length", name_n)) {
            uint32_t n = 0;
            if (length || !decimal(value, C703_RTSP_BODY, &n) || n > s->capacity) return false;
            req.length = n;
            length = true;
        }
    }
    /* The iPhone's event-channel HID acknowledgements omit CSeq.
     * Requests still need it so their replies can echo the sequence. */
    if (req.rtsp && !req.response && !cseq) return false;
    s->request = req;
    return true;
}

int c703_rtsp_init(struct c703_rtsp_parser *s, uint8_t *body, size_t cap) {
    if (!s || !body || !cap || cap > C703_RTSP_BODY) return C703_AP_INVALID;
    *s = (struct c703_rtsp_parser){.body = body, .capacity = cap};
    return 0;
}

int c703_rtsp_feed(struct c703_rtsp_parser *s, const uint8_t *p, size_t n,
                    c703_rtsp_request_fn handle, void *context) {
    if (!s || s->failed || !s->body || (!p && n) || !handle) return C703_AP_INVALID;
    while (n) {
        if (!s->ready) {
            s->header[s->h_used++] = *p++;
            --n;
            if (s->h_used >= 4 && !memcmp(s->header + s->h_used - 4, "\r\n\r\n", 4)) {
                if (!split_header(s)) goto invalid;
                s->ready = true;
            } else {
                if (s->h_used == sizeof(s->header)) goto invalid;
                continue;
            }
        }
        size_t take = s->request.length - s->b_used;
        if (take > n) take = n;
        if (take) memcpy(s->body + s->b_used, p, take);
        p += take; n -= take; s->b_used += take;
        if (s->b_used != s->request.length) continue;
        int rc = handle(context, &s->request);
        sodium_memzero(s->body, s->b_used);
        s->b_used = s->h_used = 0;
        s->ready = false;
        if (rc) { s->failed = true; return C703_AP_SINK; }
    }
    return 0;
invalid:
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

static bool used_data_id(const struct c703_rtsp_session *s, uint64_t id) {
    if ((s->screen && s->screen_id == id) || (s->tunnel && s->tunnel_seed == id)) return true;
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

static unsigned setup(struct c703_rtsp_session *s, const struct c703_rtsp_request *req,
                      plist_t response) {
    plist_t root = NULL;
    if (!bplist_header_ok(req->body, req->length) ||
        plist_from_bin((const char *)req->body, (uint32_t)req->length, &root) ||
        plist_get_node_type(root) != PLIST_DICT) {
        plist_free(root);
        return 400;
    }
    unsigned status = 400;
    plist_t streams = plist_dict_get_item(root, "streams");
    if (!streams) {
        if (s->base) { status = 455; goto done; }
        plist_t timing = plist_dict_get_item(root, "timingPort");
        uint64_t timing_port = 0, flag = 0;
        uint8_t flag_bool = 0;
        if (timing && (!number(timing, &timing_port) || timing_port > UINT16_MAX)) goto done;
        plist_t keep = plist_dict_get_item(root, "keepAliveLowPower");
        if (plist_get_node_type(keep) == PLIST_BOOLEAN) plist_get_bool_val(keep, &flag_bool);
        else if (keep && (!number(keep, &flag) || flag > 1)) goto done;
        const bool keepalive = flag_bool || flag;
        struct c703_rtsp_ports ports = {0};
        if (s->ops->open_base(s->context, (uint16_t)timing_port, keepalive, &ports) ||
            (timing_port && !ports.timing) || !ports.event || (keepalive && !ports.keepalive)) {
            status = 503;
            c703_rtsp_close(s);
            goto done;
        }
        s->base = true;
        plist_dict_set_item(response, "timingPort", plist_new_uint(ports.timing));
        plist_dict_set_item(response, "eventPort", plist_new_uint(ports.event));
        if (keepalive) plist_dict_set_item(response, "keepAlivePort", plist_new_uint(ports.keepalive));
        plist_dict_set_item(response, "enabledFeatures", plist_new_array());
        status = 200;
    } else {
        if (!s->base) { status = 455; goto done; }
        if (plist_get_node_type(streams) != PLIST_ARRAY || plist_array_get_size(streams) > 16u)
            goto done;
        bool screen = false, tunnel = false, tunnel_has_connection = false;
        uint64_t stream_id = 0, tunnel_seed = 0, tunnel_connection = 0, audio_id = 0;
        unsigned audio_rate = 0;
        for (uint32_t i = 0; i < plist_array_get_size(streams); ++i) {
            plist_t entry = plist_array_get_item(streams, i);
            uint64_t type = 0;
            if (plist_get_node_type(entry) != PLIST_DICT ||
                !number(plist_dict_get_item(entry, "type"), &type)) goto done;
            if (type == C703_RTSP_MAIN_SCREEN) {
                if (screen || !number(plist_dict_get_item(entry, "streamConnectionID"), &stream_id))
                    goto done;
                screen = true;
            } else if (type == C703_AUDIO_MAIN) {
                const unsigned rate = audio_sample_rate(s, entry);
                if (!rate) continue;
                if (audio_rate || !number(plist_dict_get_item(entry, "streamConnectionID"), &audio_id))
                    goto done;
                audio_rate = rate;
            } else if (type == C703_RTSP_DATA_STREAM && s->tunnel_enabled && s->ops->open_tunnel) {
                uint64_t uuid_size = 0;
                const char *uuid = plist_get_string_ptr(plist_dict_get_item(entry, "clientTypeUUID"),
                                                        &uuid_size);
                static const char iap_uuid[] = "e9459fd0-bcad-4c45-820f-1e72447ef2f2";
                if (!uuid || uuid_size != sizeof(iap_uuid) - 1 || !ascii_equal(uuid, iap_uuid, (size_t)uuid_size))
                    continue;
                if (tunnel || !number(plist_dict_get_item(entry, "seed"), &tunnel_seed)) goto done;
                plist_t connection = plist_dict_get_item(entry, "streamConnectionID");
                if (connection && !number(connection, &tunnel_connection)) goto done;
                tunnel_has_connection = connection != NULL;
                tunnel = true;
            }
        }
        if ((screen && s->screen) || (tunnel && s->tunnel) || (audio_rate && s->audio)) {
            status = 455;
            goto done;
        }
        /* All data streams use the same HKDF labels with different IDs and
         * independent nonce state. Keep retired audio IDs for this session. */
        if ((screen && used_data_id(s, stream_id)) || (tunnel && used_data_id(s, tunnel_seed)) ||
            (audio_rate && used_data_id(s, audio_id)) ||
            (screen && tunnel && stream_id == tunnel_seed) ||
            (audio_rate && ((screen && audio_id == stream_id) || (tunnel && audio_id == tunnel_seed))))
            goto done;
        plist_t reply = plist_new_array();
        plist_dict_set_item(response, "streams", reply);
        if (screen) {
            uint8_t key[C703_AP_KEY];
            uint16_t port = 0;
            int rc = c703_pv_screen_key(s->pair, stream_id, key);
            if (!rc) rc = s->ops->open_screen(s->context, key, &port);
            sodium_memzero(key, sizeof(key));
            if (rc || !port) {
                status = 503;
                c703_rtsp_close(s);
                goto done;
            }
            s->screen = true;
            s->screen_id = stream_id;
            plist_t accepted = plist_new_dict();
            plist_dict_set_item(accepted, "type", plist_new_uint(C703_RTSP_MAIN_SCREEN));
            plist_dict_set_item(accepted, "dataPort", plist_new_uint(port));
            plist_array_append_item(reply, accepted);
        }
        if (tunnel) {
            uint16_t port = 0;
            if (s->ops->open_tunnel(s->context, &port) || !port) {
                status = 503;
                c703_rtsp_close(s);
                goto done;
            }
            s->tunnel = true;
            s->tunnel_seed = tunnel_seed;
            plist_t accepted = plist_new_dict();
            plist_dict_set_item(accepted, "type", plist_new_uint(C703_RTSP_DATA_STREAM));
            plist_dict_set_item(accepted, "streamID", plist_new_uint(1));
            plist_dict_set_item(accepted, "dataPort", plist_new_uint(port));
            if (tunnel_has_connection)
                plist_dict_set_item(accepted, "streamConnectionID", plist_new_uint(tunnel_connection));
            plist_array_append_item(reply, accepted);
        }
        if (audio_rate && s->audio_count < sizeof(s->audio_ids) / sizeof(*s->audio_ids)) {
            uint8_t key[C703_AP_KEY];
            uint16_t data = 0, control = 0;
            int rc = c703_pv_screen_key(s->pair, audio_id, key);
            if (!rc) rc = s->audio_ops->open(s->audio_context, key, audio_rate, &data, &control);
            sodium_memzero(key, sizeof(key));
            if (!rc && data && control) {
                s->audio = true;
                s->audio_ids[s->audio_count++] = audio_id;
                plist_t accepted = plist_new_dict();
                plist_dict_set_item(accepted, "type", plist_new_uint(C703_AUDIO_MAIN));
                plist_dict_set_item(accepted, "dataPort", plist_new_uint(data));
                plist_dict_set_item(accepted, "controlPort", plist_new_uint(control));
                plist_dict_set_item(accepted, "streamConnectionID", plist_new_uint(audio_id));
                plist_array_append_item(reply, accepted);
            } else if (!rc) {
                s->audio_ops->close(s->audio_context);
            }
        }
        status = 200;
    }
done:
    plist_free(root);
    return status;
}

static bool auxiliary_teardown(const struct c703_rtsp_request *request, bool *main_audio) {
    *main_audio = false;
    if (!bplist_header_ok(request->body, request->length)) return false;
    plist_t root = NULL;
    if (plist_from_bin((const char *)request->body, (uint32_t)request->length, &root)) return false;
    plist_t streams = plist_dict_get_item(root, "streams");
    const uint32_t count = plist_get_node_type(streams) == PLIST_ARRAY ? plist_array_get_size(streams) : 0;
    /* Alternate audio and type-130 streams other than iAP2 streamID 1
     * can be removed without ending the primary projection session. */
    bool auxiliary_only = count > 0;
    for (uint32_t i = 0; i < count; ++i) {
        uint64_t type = 0;
        plist_t entry = plist_array_get_item(streams, i);
        if (!number(plist_dict_get_item(entry, "type"), &type)) auxiliary_only = false;
        else if (type == C703_RTSP_DATA_STREAM) {
            uint64_t id;
            if (!number(plist_dict_get_item(entry, "streamID"), &id) || id == 1u)
                auxiliary_only = false;
        } else if (type != C703_AUDIO_MAIN && type != 101u) auxiliary_only = false;
        if (type == C703_AUDIO_MAIN) *main_audio = true;
    }
    plist_free(root);
    return auxiliary_only;
}

int c703_rtsp_respond(struct c703_rtsp_session *s, const struct c703_rtsp_request *r,
                       uint8_t *out, size_t cap, size_t *written) {
    if (written) *written = 0;
    if (!s || s->closed || !c703_pv_control_ready(s->pair) || !r || !out || !written)
        return C703_AP_DENIED;
    unsigned status = 404;
    char *body = NULL;
    uint32_t n = 0;
    const char *path_suffix = strrchr(r->target, '/');
    if (r->rtsp && !strcmp(r->method, "SETUP")) {
        plist_t response = plist_new_dict();
        status = setup(s, r, response);
        if (status == 200 && plist_to_bin(response, &body, &n)) status = 503;
        plist_free(response);
    } else if (r->rtsp && !strcmp(r->method, "RECORD")) {
        status = s->base ? 200u : 455u;
        if (status == 200) s->recording = true;
    } else if (r->rtsp && !strcmp(r->method, "TEARDOWN")) {
        bool main_audio;
        if (auxiliary_teardown(r, &main_audio)) {
            if (main_audio) c703_rtsp_stop_audio(s);
        } else {
            s->teardown = true;
            c703_rtsp_close(s);
        }
        status = 200;
    } else if (s->base && s->tunnel_enabled && !strcmp(r->method, "POST") &&
               path_suffix && ascii_equal(path_suffix, "/command", strlen(path_suffix))) {
        plist_t command = NULL;
        status = 400;
        if (bplist_header_ok(r->body, r->length) &&
            !plist_from_bin((const char *)r->body, (uint32_t)r->length, &command) &&
            plist_get_node_type(command) == PLIST_DICT) {
            uint64_t type_size = 0;
            const char *type = plist_get_string_ptr(plist_dict_get_item(command, "type"), &type_size);
            if (type && type_size <= 17 &&
                (ascii_equal(type, "disablebluetooth", (size_t)type_size) ||
                 ascii_equal(type, "disable-bluetooth", (size_t)type_size)))
                s->handoff_requested = true;
            status = 200;
        }
        plist_free(command);
    } else if (!strcmp(r->method, "OPTIONS") ||
               (!strcmp(r->method, "POST") && !strcmp(r->target, "/feedback"))) {
        status = 200;
    }
    bool success_plist = status == 200 && body;
    if (!success_plist) n = 0;
    char sequence[32] = {0};
    if (r->rtsp) (void)snprintf(sequence, sizeof(sequence), "CSeq: %u\r\n", r->cseq);
    const char *phrase = status == 200 ? "OK" : status == 400 ? "Bad Request" :
                         status == 455 ? "Method Not Valid in This State" :
                         status == 503 ? "Service Unavailable" : "Not Found";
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
