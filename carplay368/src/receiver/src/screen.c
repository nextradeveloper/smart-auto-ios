/* SPDX-License-Identifier: GPL-3.0-only
 * Wire format adapted from DiPlay ScreenStream.kt and MediaCodecSupport.kt.
 */
#include "c703_screen.h"
#include <sodium.h>
#include <string.h>

static const uint8_t start_code[4] = {0, 0, 0, 1};

static uint32_t le32(const uint8_t *p) {
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 |
           (uint32_t)p[3] << 24;
}

static uint32_t be(const uint8_t *p, unsigned length) {
    uint32_t value = 0;
    for (unsigned i = 0; i < length; ++i) value = (value << 8) | p[i];
    return value;
}

static uint64_t sender_ns(const uint8_t *p) {
    return (uint64_t)le32(p + 12) * 1000000000u +
           ((uint64_t)le32(p + 8) * 1000000000u >> 32);
}

static bool valid_nal(uint8_t h, unsigned type) {
    return !(h & 0x80u) && (h & 31u) == type;
}

static bool copy_sets(const uint8_t *src, size_t size, size_t *pos, unsigned count,
                      unsigned type, uint8_t *out, size_t cap, size_t *used) {
    for (unsigned i = 0; i < count; ++i) {
        if (size - *pos < 2) return false;
        size_t n = be(src + *pos, 2);
        *pos += 2;
        if (!n || n > size - *pos || !valid_nal(src[*pos], type) ||
            cap - *used < 4 || n > cap - *used - 4) return false;
        memcpy(out + *used, start_code, sizeof(start_code));
        memcpy(out + *used + 4, src + *pos, n);
        *used += 4 + n;
        *pos += n;
    }
    return true;
}

static int config(c703_screen *s) {
    uint8_t annex[8192];
    const uint8_t *data = s->body;
    size_t size = s->body_size;
    if (size >= 8 && !memcmp(data + 4, "avcC", 4)) {
        if (be(data, 4) != size) return C703_SCREEN_INVALID;
        size -= 8;
        data += 8;
    }
    if (size < 7 || data[0] != 1 || (data[4] & 0xfcu) != 0xfcu ||
        (data[5] & 0xe0u) != 0xe0u) return C703_SCREEN_INVALID;
    unsigned length_size = (data[4] & 3u) + 1;
    unsigned sps = data[5] & 31u;
    size_t pos = 6, used = 0;
    if (length_size == 3 || !sps ||
        !copy_sets(data, size, &pos, sps, 7, annex, sizeof(annex), &used) ||
        pos == size) return C703_SCREEN_INVALID;
    unsigned pps = data[pos++];
    if (!pps || !copy_sets(data, size, &pos, pps, 8, annex, sizeof(annex), &used))
        return C703_SCREEN_INVALID;
    if (pos < size) {
        switch (data[1]) {
            case 100: case 110: case 122: case 144:
                break;
            default:
                return C703_SCREEN_INVALID;
        }
        if (size - pos < 4) return C703_SCREEN_INVALID;
        unsigned ext = data[pos + 3];
        pos += 4;
        if (!copy_sets(data, size, &pos, ext, 13, annex, sizeof(annex), &used) ||
            pos != size) return C703_SCREEN_INVALID;
    }
    s->length_size = length_size;
    s->await_idr = true;
    return s->output(s->context, C703_SCREEN_CONFIG, false, 0, annex, used)
               ? C703_SCREEN_SINK : 0;
}

/* 4-byte lengths become start codes in place. 1- or 2-byte lengths use the
 * same buffer: stage the original at the end of the expanded region, then
 * compact forward. Validate the whole access unit before touching it. */
static int frame(c703_screen *s) {
    if (!s->length_size || s->body_size <= C703_SCREEN_TAG || s->counter == UINT64_MAX)
        return C703_SCREEN_INVALID;
    uint8_t nonce[12] = {0};
    for (unsigned i = 0; i < 8; ++i)
        nonce[i + 4] = (uint8_t)(s->counter >> (8u * i));
    unsigned long long plain_size = 0;
    if (crypto_aead_chacha20poly1305_ietf_decrypt(s->body, &plain_size, NULL, s->body,
            s->body_size, s->header, sizeof(s->header), nonce, s->key) ||
        plain_size != s->body_size - C703_SCREEN_TAG) return C703_SCREEN_AUTH;
    ++s->counter;
    const size_t size = (size_t)plain_size;
    const unsigned ls = s->length_size;
    size_t pos = 0, expanded = size;
    bool idr = false;
    while (pos < size) {
        if (size - pos < ls) return C703_SCREEN_INVALID;
        size_t n = be(s->body + pos, ls);
        pos += ls;
        if (!n || n > size - pos || (s->body[pos] & 0x80u) ||
            !(s->body[pos] & 31u) || s->capacity - expanded < 4u - ls)
            return C703_SCREEN_INVALID;
        idr |= valid_nal(s->body[pos], 5);
        expanded += 4u - ls;
        pos += n;
    }
    if (s->await_idr && !idr) return 0;
    s->await_idr = false;
    uint8_t *src = s->body + (expanded - size);
    if (src != s->body) memmove(src, s->body, size);
    size_t dst = 0;
    for (pos = 0; pos < size;) {
        size_t n = be(src + pos, ls);
        pos += ls;
        memcpy(s->body + dst, start_code, sizeof(start_code));
        memmove(s->body + dst + 4, src + pos, n);
        dst += 4 + n;
        pos += n;
    }
    return s->output(s->context, C703_SCREEN_FRAME, idr, sender_ns(s->header),
                      s->body, expanded) ? C703_SCREEN_SINK : 0;
}

int c703_screen_init(c703_screen *s, const uint8_t key[C703_SCREEN_KEY], uint8_t *storage,
                      size_t capacity, c703_screen_output output, void *context) {
    if (!s || !key || !storage || !output || capacity < C703_SCREEN_TAG + 5u ||
        capacity > C703_SCREEN_MAX_BODY || sodium_init() < 0)
        return C703_SCREEN_INVALID;
    *s = (c703_screen){.body = storage, .capacity = capacity, .output = output,
                       .context = context, .live = true, .await_idr = true};
    memcpy(s->key, key, sizeof(s->key));
    return 0;
}

void c703_screen_close(c703_screen *s) {
    if (!s || !s->live) return;
    sodium_memzero(s->body, s->capacity);
    sodium_memzero(s, sizeof(*s));
}

int c703_screen_end(c703_screen *s) {
    if (!s || !s->live) return C703_SCREEN_INVALID;
    int rc = s->header_used ? C703_SCREEN_INVALID : 0;
    c703_screen_close(s);
    return rc;
}

int c703_screen_feed(c703_screen *s, const uint8_t *p, size_t n) {
    if (!s || !s->live || (!p && n)) return C703_SCREEN_INVALID;
    while (n) {
        if (s->header_used < C703_SCREEN_HEADER) {
            size_t take = C703_SCREEN_HEADER - s->header_used;
            if (take > n) take = n;
            memcpy(s->header + s->header_used, p, take);
            s->header_used += take;
            n -= take;
            p += take;
            if (s->header_used != C703_SCREEN_HEADER) continue;
            s->body_size = le32(s->header);
            if (s->body_size > s->capacity || (s->header[4] == 1 && s->body_size > 8192)) {
                c703_screen_close(s);
                return C703_SCREEN_INVALID;
            }
        }
        size_t take = s->body_size - s->body_used;
        if (take > n) take = n;
        if (take) memcpy(s->body + s->body_used, p, take);
        s->body_used += take;
        n -= take;
        p += take;
        if (s->body_used != s->body_size) continue;
        int rc = 0;
        if (s->header[4] == 0) rc = frame(s);
        else if (s->header[4] == 1) rc = config(s);
        if (rc) {
            c703_screen_close(s);
            return rc;
        }
        s->header_used = 0;
        s->body_used = 0;
    }
    return 0;
}
