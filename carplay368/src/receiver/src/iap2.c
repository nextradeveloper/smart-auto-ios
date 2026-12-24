/* SPDX-License-Identifier: GPL-3.0-only
 * Adapted from DiPlay at 615b32ce0b40cd0b99ce94ba23a512001553684f.
 * This implements CSM framing, not the iAP2 link layer or a CarPlay receiver.
 */
#include "c703_iap2.h"
#include "c703_trace.h"
#include <string.h>

static uint16_t read16(const uint8_t *p) {
    return (uint16_t)((uint16_t)p[0] << 8 | p[1]);
}

static void write16(uint8_t *p, size_t n) {
    p[0] = (uint8_t)(n >> 8);
    p[1] = (uint8_t)n;
}

void c703_csm_reset(c703_csm_parser *p) {
    if (p) memset(p, 0, sizeof(*p));
}

int c703_csm_feed(c703_csm_parser *p, const uint8_t *data, size_t size,
                  c703_frame_fn on_frame, void *context) {
    if (!p || (!data && size) || !on_frame || p->used > C703_CSM_MAX)
        return C703_INVALID;
    while (size) {
        if (p->used < C703_CSM_HEADER) {
            p->bytes[p->used++] = *data++;
            --size;
            /* Resynchronization only shifts the at-most-six-byte header.
             * Body bytes are copied in chunks, never moved on each input byte.
             */
            for (;;) {
                if (p->used < 2) break;
                int marker = p->bytes[0] == 0x40 && p->bytes[1] == 0x40;
                int bad_size = p->used >= C703_CSM_HEADER &&
                               read16(p->bytes + 2) < C703_CSM_HEADER;
                if (marker && !bad_size) break;
                --p->used;
                memmove(p->bytes, p->bytes + 1, p->used);
            }
            if (p->used < C703_CSM_HEADER) continue;
        }
        size_t total = read16(p->bytes + 2);
        if (total < p->used) return C703_INVALID;
        size_t count = total - p->used;
        if (count > size) count = size;
        if (count) memcpy(p->bytes + p->used, data, count);
        p->used += count;
        data += count;
        size -= count;
        if (p->used == total) {
            on_frame(context, read16(p->bytes + 4), p->bytes + C703_CSM_HEADER,
                     total - C703_CSM_HEADER);
            p->used = 0;
        }
    }
    return C703_OK;
}

int c703_csm_encode(uint16_t id, const uint8_t *body, size_t size,
                    uint8_t *out, size_t capacity, size_t *written) {
    if (!written) return C703_INVALID;
    *written = 0;
    if (!out || (!body && size) || size > C703_CSM_MAX - C703_CSM_HEADER)
        return C703_INVALID;
    if (capacity < C703_CSM_HEADER + size) return C703_NO_SPACE;
    write16(out, 0x4040);
    write16(out + 2, C703_CSM_HEADER + size);
    write16(out + 4, id);
    if (size) memcpy(out + C703_CSM_HEADER, body, size);
    *written = C703_CSM_HEADER + size;
    return C703_OK;
}

int c703_tlv_next(c703_tlv_cursor *c, c703_tlv *v) {
    if (!c || !v || (!c->data && c->size) || c->offset > c->size)
        return C703_INVALID;
    size_t left = c->size - c->offset;
    if (!left) return 0;
    if (left < 4) return C703_INVALID;
    const uint8_t *p = c->data + c->offset;
    size_t total = read16(p);
    if (total < 4 || total > left) return C703_INVALID;
    v->id = read16(p + 2);
    v->data = p + 4;
    v->size = total - 4;
    c->offset += total;
    return 1;
}

int c703_tlv_validate(const uint8_t *data, size_t size) {
    c703_tlv_cursor c = {data, size, 0};
    c703_tlv v;
    int result;
    do { result = c703_tlv_next(&c, &v); } while (result == 1);
    return result;
}

typedef struct {
    uint8_t *out;
    size_t cap;
    size_t used;
    int error;
} writer;

static int begin(writer *w, uint16_t id, uint8_t *out, size_t cap, size_t *written) {
    if (!written) return C703_INVALID;
    *written = 0;
    if (!out) return C703_INVALID;
    if (cap < C703_CSM_HEADER) return C703_NO_SPACE;
    *w = (writer){out, cap < C703_CSM_MAX ? cap : C703_CSM_MAX,
                  C703_CSM_HEADER, C703_OK};
    write16(out, 0x4040);
    write16(out + 2, 0);
    write16(out + 4, id);
    return C703_OK;
}

static int finish(writer *w, size_t *written) {
    if (w->error) return w->error;
    write16(w->out + 2, w->used);
    *written = w->used;
    return C703_OK;
}

static void param(writer *w, uint16_t id, const void *data, size_t size) {
    if (w->error) return;
    if ((!data && size) || size > C703_CSM_MAX - 4) {
        w->error = C703_INVALID;
        return;
    }
    if (size + 4 > w->cap - w->used) {
        w->error = C703_NO_SPACE;
        return;
    }
    write16(w->out + w->used, size + 4);
    write16(w->out + w->used + 2, id);
    if (size) memcpy(w->out + w->used + 4, data, size);
    w->used += size + 4;
}

static void string_param(writer *w, uint16_t id, const char *s) {
    if (w->error) return;
    if (!s) { w->error = C703_INVALID; return; }
    size_t n = 0;
    /* Includes the terminating NUL, as required by DiPlay's wire codec. */
    while (n < C703_CSM_MAX - 4 && s[n]) ++n;
    if (n == C703_CSM_MAX - 4) { w->error = C703_INVALID; return; }
    param(w, id, s, n + 1);
}

static void byte_param(writer *w, uint16_t id, uint8_t value) {
    param(w, id, &value, 1);
}

static void u16_param(writer *w, uint16_t id, uint16_t value) {
    uint8_t bytes[2];
    write16(bytes, value);
    param(w, id, bytes, sizeof(bytes));
}

static size_t group_begin(writer *w, uint16_t id) {
    size_t begin_at = w->used;
    param(w, id, NULL, 0);
    return begin_at;
}

static void group_end(writer *w, size_t begin_at) {
    if (!w->error) write16(w->out + begin_at, w->used - begin_at);
}

int c703_mfi_init(c703_mfi_session *s, const uint8_t *certificate, size_t size,
                  c703_mfi_sign_fn sign, void *context) {
    if (!s) return C703_INVALID;
    *s = (c703_mfi_session){0};
    if (!certificate || !size || size > C703_CSM_MAX - C703_CSM_HEADER - 4 || !sign)
        return C703_INVALID;
    *s = (c703_mfi_session){C703_MFI_PENDING, certificate, size, sign, context};
    return C703_OK;
}

static int deny(c703_mfi_session *s) {
    s->state = C703_MFI_FAILED;
    return C703_MFI_DENIED;
}

static int sign_reply(c703_mfi_session *s, const uint8_t *body, size_t size,
                      uint8_t *out, size_t capacity, size_t *written) {
    c703_tlv_cursor cursor = {body, size, 0};
    c703_tlv tlv;
    const uint8_t *challenge = NULL;
    size_t challenge_size = 0;
    while (c703_tlv_next(&cursor, &tlv) == 1) {
        if (tlv.id != 0) continue;
        if (challenge || !tlv.size || tlv.size > 128) return deny(s);
        challenge = tlv.data;
        challenge_size = tlv.size;
    }
    if (!challenge) return deny(s);

    writer w;
    int result = begin(&w, 0xaa03, out, capacity, written);
    if (result != C703_OK) return result;
    if (w.cap <= w.used + 4) return C703_NO_SPACE;
    size_t signature_size = 0;
    size_t available = w.cap - w.used - 4;
    result = s->sign(s->context, challenge, challenge_size,
                    w.out + w.used + 4, available, &signature_size);
    if (result == C703_NO_SPACE) return result;
    if (result != C703_OK || !signature_size || signature_size > available) return deny(s);
    write16(w.out + w.used, signature_size + 4);
    write16(w.out + w.used + 2, 0);
    w.used += signature_size + 4;
    s->state = C703_MFI_RESPONDED;
    return finish(&w, written);
}

int c703_mfi_handle(c703_mfi_session *s, uint16_t id, const uint8_t *body, size_t size,
                    uint8_t *out, size_t capacity, size_t *written) {
    if (!written) return C703_INVALID;
    *written = 0;
    if (!s || (s->state != C703_MFI_PENDING && s->state != C703_MFI_RESPONDED))
        return C703_INVALID;
    if (size > C703_CSM_MAX - C703_CSM_HEADER || c703_tlv_validate(body, size) != C703_OK)
        return deny(s);

    switch (id) {
        case 0xaa00: {
            writer w;
            int result = begin(&w, 0xaa01, out, capacity, written);
            if (result != C703_OK) return result;
            param(&w, 0, s->certificate, s->certificate_size);
            return finish(&w, written);
        }
        case 0xaa02:
            if (s->state == C703_MFI_RESPONDED) s->state = C703_MFI_PENDING;
            return sign_reply(s, body, size, out, capacity, written);
        case 0xaa04:
            return deny(s);
        case 0xaa05:
            if (s->state != C703_MFI_RESPONDED) return deny(s);
            s->state = C703_MFI_ACCEPTED;
            return C703_OK;
        default:
            return C703_INVALID;
    }
}

static int nonblank(const char *s) {
    if (!s) return 0;
    while (*s) {
        if (*s != ' ' && *s != '\t' && *s != '\r' && *s != '\n') return 1;
        ++s;
    }
    return 0;
}

static int valid_wifi(const c703_wifi *wifi) {
    return wifi && nonblank(wifi->ssid) && wifi->passphrase && wifi->security <= 4 &&
           (wifi->security == 0 || wifi->passphrase[0]);
}

int c703_wifi_message(const c703_wifi *wifi, uint8_t *out,
                      size_t capacity, size_t *written) {
    if (written) *written = 0;
    if (!valid_wifi(wifi)) return C703_INVALID;
    writer w;
    int result = begin(&w, 0x5703, out, capacity, written);
    if (result) return result;
    if (wifi->bssid) param(&w, 0, wifi->bssid, 6);
    string_param(&w, 1, wifi->ssid);
    string_param(&w, 2, wifi->passphrase);
    byte_param(&w, 3, wifi->security);
    byte_param(&w, 4, wifi->channel);
    return finish(&w, written);
}

int c703_start_message(const c703_endpoint *e, uint8_t *out,
                       size_t capacity, size_t *written) {
    if (written) *written = 0;
    if (!e || !valid_wifi(&e->wifi) || !e->addresses || !e->address_count ||
        !e->airplay_port || !nonblank(e->device_identifier) ||
        !e->public_key || !e->public_key[0] ||
        !e->source_version || !e->source_version[0]) return C703_INVALID;
    writer w;
    int result = begin(&w, 0x4301, out, capacity, written);
    if (result) return result;
    size_t group = group_begin(&w, 1);
    string_param(&w, 0, e->wifi.ssid);
    string_param(&w, 1, e->wifi.passphrase);
    byte_param(&w, 2, e->wifi.channel);
    for (size_t i = 0; i < e->address_count && !w.error; ++i) {
        if (!nonblank(e->addresses[i])) { w.error = C703_INVALID; break; }
        string_param(&w, 3, e->addresses[i]);
    }
    byte_param(&w, 4, e->wifi.security);
    group_end(&w, group);
    /* Port is encoded as a u32 parameter, despite being limited to 1..65535. */
    uint8_t port[] = {0, 0, (uint8_t)(e->airplay_port >> 8), (uint8_t)e->airplay_port};
    param(&w, 2, port, sizeof(port));
    string_param(&w, 3, e->device_identifier);
    string_param(&w, 4, e->public_key);
    string_param(&w, 5, e->source_version);
    return finish(&w, written);
}

static bool bounded_string(const char *s, size_t max) {
    if (!s) return false;
    size_t i = 0;
    bool content = false;
    for (; i <= max && s[i]; ++i)
        content |= s[i] != ' ' && s[i] != '\t' && s[i] != '\r' && s[i] != '\n';
    return i <= max && content;
}

/* Bluetooth bootstrap only. No USB, location, metadata, EV or EA claims. */
static int identification_info(const c703_bootstrap *b, uint8_t *out,
                               size_t cap, size_t *written) {
    writer w;
    int rc = begin(&w, 0x1d01, out, cap, written);
    if (rc) return rc;
    const c703_accessory *a = b->accessory;
    const uint8_t sent[] = {0xaa, 1, 0xaa, 3, 0x43, 1, 0x57, 3};
    const uint8_t received[] = {0xaa, 0, 0xaa, 2, 0xaa, 4, 0xaa, 5, 0x43, 0,
                                0x4e, 0x0d, 0x4e, 0x0e, 0x57, 2};
    string_param(&w, 0, a->name);
    string_param(&w, 1, a->model);
    string_param(&w, 2, a->manufacturer);
    string_param(&w, 3, a->serial);
    string_param(&w, 4, a->firmware);
    string_param(&w, 5, a->hardware);
    param(&w, 6, sent, sizeof(sent));
    param(&w, 7, received, sizeof(received));
    byte_param(&w, 8, 0);
    u16_param(&w, 9, 20);
    string_param(&w, 12, a->language);
    string_param(&w, 13, a->language);
    size_t group = group_begin(&w, 17);
    u16_param(&w, 0, 0);
    string_param(&w, 1, "blue");
    param(&w, 2, NULL, 0);
    param(&w, 3, a->bluetooth_address, sizeof(a->bluetooth_address));
    string_param(&w, 4, "blue");
    param(&w, 5, NULL, 0);
    group_end(&w, group);
    group = group_begin(&w, 24);
    u16_param(&w, 0, 1);
    string_param(&w, 1, b->endpoint->wifi.ssid);
    param(&w, 2, NULL, 0);
    u16_param(&w, 3, 1);
    param(&w, 4, NULL, 0);
    param(&w, 5, NULL, 0);
    group_end(&w, group);
    return finish(&w, written);
}

void c703_bootstrap_close(c703_bootstrap *b) {
    if (b) *b = (c703_bootstrap){0};
}

int c703_bootstrap_init(c703_bootstrap *b, const c703_accessory *a, const c703_endpoint *e,
                        const uint8_t *certificate, size_t certificate_size, c703_mfi_sign_fn sign,
                        void *sign_context, c703_endpoint_ready_fn ready, void *ready_context,
                        uint64_t deadline_ms) {
    if (!b) return C703_INVALID;
    c703_bootstrap_close(b);
    if (!a || !e || !ready || !deadline_ms || !bounded_string(a->name, 128) ||
        !bounded_string(a->model, 128) || !bounded_string(a->manufacturer, 128) ||
        !bounded_string(a->serial, 128) || !bounded_string(a->firmware, 128) ||
        !bounded_string(a->hardware, 128) || !bounded_string(a->language, 32) ||
        !bounded_string(e->wifi.ssid, 32) || !e->wifi.channel || !valid_wifi(&e->wifi) ||
        !e->airplay_port || !e->addresses || !e->address_count ||
        !nonblank(e->device_identifier) || !nonblank(e->public_key) ||
        !nonblank(e->source_version)) return C703_INVALID;
    unsigned any = 0;
    for (size_t i = 0; i < sizeof(a->bluetooth_address); ++i) any |= a->bluetooth_address[i];
    if (!any || (a->bluetooth_address[0] & 1u)) return C703_INVALID;
    int rc = c703_mfi_init(&b->auth, certificate, certificate_size, sign, sign_context);
    if (rc) return rc;
    b->accessory = a;
    b->endpoint = e;
    b->endpoint_ready = ready;
    b->context = ready_context;
    b->deadline_ms = deadline_ms;
    b->stage = C703_BOOT_WAIT_IDENTIFICATION;
    return C703_OK;
}

/* Read a single optional TLV, rejecting duplicates and malformed tails. */
static int unique_tlv(const uint8_t *data, size_t size, uint16_t id, c703_tlv *value) {
    c703_tlv_cursor cursor = {data, size, 0};
    c703_tlv tlv;
    int rc, found = 0;
    while ((rc = c703_tlv_next(&cursor, &tlv)) == 1) {
        if (tlv.id != id) continue;
        if (found) return C703_INVALID;
        *value = tlv;
        found = 1;
    }
    return rc < 0 ? rc : found;
}

/* Once the start was sent, the listener is closed as soon as this phone has come: what it still asks
 * over Bluetooth then needs no answer, and is no reason to end its session. */
static int endpoint_lost(const c703_bootstrap *b) {
    return b->start_count ? C703_OK : C703_BOOT_ENDPOINT_LOST;
}

static int bootstrap_wifi(c703_bootstrap *b, uint8_t *out, size_t cap, size_t *written) {
    uint8_t *count = b->transport_seen ? &b->wifi_after : &b->wifi_before;
    if (*count >= (b->transport_seen ? 2 : 5)) return C703_OK;
    if (!b->endpoint_ready(b->context, b->endpoint)) return endpoint_lost(b);
    int rc = c703_wifi_message(&b->endpoint->wifi, out, cap, written);
    if (!rc) ++*count;
    return rc;
}

/* The phone's word for one way to CarPlay in 0x4300: 0 no, 1 yes, 255 it does not say. For the log. */
static unsigned offered(const uint8_t *body, size_t size, uint16_t way) {
    c703_tlv group, flag;
    return unique_tlv(body, size, way, &group) == 1 && unique_tlv(group.data, group.size, 0, &flag) == 1 &&
           flag.size == 1 ? flag.data[0] : 255u;
}

static int bootstrap_start(c703_bootstrap *b, const uint8_t *body, size_t size,
                           uint8_t *out, size_t cap, size_t *written) {
    trace("PHONE offers CarPlay wired %u wireless %u", offered(body, size, 0), offered(body, size, 1));
    c703_tlv wireless, flag;
    int present = unique_tlv(body, size, 1, &wireless);
    if (present < 0) return present;
    if (present) {
        present = unique_tlv(wireless.data, wireless.size, 0, &flag);
        if (present < 0 || (present && (flag.size != 1 || flag.data[0] > 1)))
            return C703_INVALID;
        if (present && !flag.data[0]) return C703_OK;
    }
    /* As in DiPlay, a 0x4300 without an explicit availability flag can
     * trigger startup. Do not start when the phone explicitly says no. */
    if (b->start_count >= 8) return C703_OK;
    if (!b->endpoint_ready(b->context, b->endpoint)) return endpoint_lost(b);
    int rc = c703_start_message(b->endpoint, out, cap, written);
    if (!rc) {
        ++b->start_count;
        b->stage = C703_BOOT_START_SENT;
    }
    return rc;
}

static int bootstrap_handle(c703_bootstrap *b, uint16_t id, const uint8_t *body,
                            size_t size, uint8_t *out, size_t cap, size_t *written) {
    switch (b->stage) {
        case C703_BOOT_WAIT_IDENTIFICATION:
        case C703_BOOT_IDENTIFICATION_SENT:
            if (id == 0x1d03) return C703_BOOT_REJECTED;
            if (id == 0x1d00) {
                int rc = identification_info(b, out, cap, written);
                if (!rc) b->stage = C703_BOOT_IDENTIFICATION_SENT;
                return rc;
            }
            if (id == 0x1d02 && b->stage == C703_BOOT_IDENTIFICATION_SENT) {
                b->stage = C703_BOOT_AUTHENTICATING;
                return C703_OK;
            }
            return C703_BOOT_REJECTED;
        case C703_BOOT_AUTHENTICATING: {
            int rc = c703_mfi_handle(&b->auth, id, body, size, out, cap, written);
            if (!rc && b->auth.state == C703_MFI_ACCEPTED)
                b->stage = C703_BOOT_AUTHENTICATED;
            return rc;
        }
        case C703_BOOT_AUTHENTICATED:
        case C703_BOOT_START_SENT:
            switch (id) {
                case 0x4e0e:
                    b->transport_seen = true;
                    /* fall through */
                case 0x5702:
                    return bootstrap_wifi(b, out, cap, written);
                case 0x4300:
                    return bootstrap_start(b, body, size, out, cap, written);
                case 0x4e0d: {
                    c703_tlv flag;
                    int rc = unique_tlv(body, size, 0, &flag);
                    if (rc == 1 && flag.size == 1) trace("PHONE wireless CarPlay %u", flag.data[0]);
                    return rc == 1 && flag.size == 1 && flag.data[0] <= 1
                               ? C703_OK : C703_INVALID;
                }
                default:
                    // Never honor an authentication failure as a normal event.
                    if (id >= 0xaa00 && id <= 0xaa05) return C703_MFI_DENIED;
                    if (id >= 0x1d00 && id <= 0x1d03) return C703_BOOT_REJECTED;
                    return C703_OK;
            }
        default:
            return C703_INVALID;
    }
}

int c703_bootstrap_start_again(c703_bootstrap *b, uint64_t now_ms, uint8_t *out,
                               size_t cap, size_t *written) {
    if (written) *written = 0;
    if (!b || !written || b->stage != C703_BOOT_START_SENT) return C703_INVALID;
    if (now_ms >= b->deadline_ms) return C703_BOOT_EXPIRED;
    if (!b->endpoint_ready(b->context, b->endpoint)) return C703_BOOT_ENDPOINT_LOST;
    return c703_start_message(b->endpoint, out, cap, written);
}

int c703_bootstrap_handle(c703_bootstrap *b, uint16_t id, const uint8_t *body,
                          size_t size, uint64_t now_ms, uint8_t *out, size_t cap,
                          size_t *written) {
    if (written) *written = 0;
    trace("IAP2 %04x size %u", (unsigned)id, (unsigned)size);
    if (!b || b->stage == C703_BOOT_FAILED) return C703_INVALID;
    int rc = C703_INVALID;
    if (!b->accessory || !b->endpoint || !b->auth.sign || !b->auth.certificate) {
        rc = C703_BOOT_REJECTED;
    } else if (now_ms >= b->deadline_ms) {
        rc = C703_BOOT_EXPIRED;
    } else if (written && size <= C703_CSM_MAX - C703_CSM_HEADER &&
               c703_tlv_validate(body, size) == C703_OK) {
        rc = bootstrap_handle(b, id, body, size, out, cap, written);
    }
    if (rc) c703_bootstrap_close(b);
    return rc;
}
