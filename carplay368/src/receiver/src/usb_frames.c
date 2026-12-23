/* SPDX-License-Identifier: GPL-3.0-only */
#include "c703_usb_frames.h"
#include <string.h>

enum { DEVICE = 1, CONFIGURATION = 2, INTERFACE = 4, ENDPOINT = 5, LEGACY_ENDPOINTS = 3 };

static uint16_t le16(const uint8_t *p) {
    return (uint16_t)(p[0] | ((unsigned)p[1] << 8));
}

static bool bluetooth(const uint8_t *tuple) {
    return tuple[0] == 0xe0 && tuple[1] == 1 && tuple[2] == 1;
}

static int save_interface(c703_usb_endpoints *result, c703_usb_endpoints *candidate) {
    if (!candidate->event_in || !candidate->acl_in || !candidate->acl_out) return 0;
    if (result->event_in || candidate->event_in == candidate->acl_in) return C703_USB_UNSUPPORTED;
    *result = *candidate;
    return 0;
}

static int active_endpoints(c703_usb_endpoints *result, const uint8_t *p, size_t n) {
    c703_usb_endpoints candidate = {0};
    bool active = false, composite = false;
    while (n) {
        if (n < 2 || p[0] < 2 || p[0] > n) return C703_INVALID;
        size_t step = p[0];
        if (p[1] == INTERFACE) {
            if (p[0] < 9) return C703_INVALID;
            int rc = save_interface(result, &candidate);
            if (rc) return rc;
            candidate = (c703_usb_endpoints){.interface = p[2]};
            bool legacy = p[3] == 0;
            bool compatible = bluetooth(p + 5);
            composite |= legacy && !compatible;
            active = legacy && compatible && p[4] == LEGACY_ENDPOINTS;
        } else if (p[1] == ENDPOINT && active) {
            if (p[0] < 7 || !(p[2] & 0x0fu) || (p[2] & 0x70u)) return C703_INVALID;
            uint16_t packet_size = le16(p + 4) & 0x7ffu;
            if (!packet_size || packet_size > 1024) return C703_INVALID;
            unsigned transfer = p[3] & 3u;
            bool input = (p[2] & 0x80u) != 0;
            uint8_t *ep = NULL;
            if (transfer == 3 && input) ep = &candidate.event_in;
            else if (transfer == 2) ep = input ? &candidate.acl_in : &candidate.acl_out;
            if (!ep || *ep) return C703_USB_UNSUPPORTED;
            *ep = p[2];
            if (transfer == 3) candidate.event_packet = packet_size;
            else if (input) candidate.acl_packet = packet_size;
        }
        p += step;
        n -= step;
    }
    int rc = save_interface(result, &candidate);
    if (rc) return rc;
    if (!result->event_in) return C703_USB_UNSUPPORTED;
    result->command_request_type = (uint8_t)((composite || result->interface) ? 0x21 : 0x20);
    return 0;
}

int c703_usb_endpoints_parse(c703_usb_endpoints *ep, const uint8_t *bytes, size_t n,
                            uint16_t vendor, uint16_t product, uint8_t configuration) {
    if (!ep || !bytes || !vendor || !product || !configuration || n < 18 ||
        bytes[0] != 18 || bytes[1] != DEVICE) return C703_INVALID;
    *ep = (c703_usb_endpoints){0};
    if (le16(bytes + 8) != vendor || le16(bytes + 10) != product)
        return C703_USB_UNSUPPORTED;
    const uint8_t *p = bytes + 18;
    n -= 18;
    c703_usb_endpoints parsed = {0};
    while (n) {
        if (n < 9 || p[0] < 9 || p[1] != CONFIGURATION) return C703_INVALID;
        size_t total = le16(p + 2);
        if (total < p[0] || total > n) return C703_INVALID;
        if (p[5] == configuration) {
            if (parsed.event_in) return C703_INVALID;
            int rc = active_endpoints(&parsed, p + p[0], total - p[0]);
            if (rc) return rc;
        }
        p += total;
        n -= total;
    }
    if (!parsed.event_in) return C703_USB_UNSUPPORTED;
    *ep = parsed;
    return 0;
}

int c703_usb_frames_feed(c703_usb_frames *s, uint8_t kind, const uint8_t *p, size_t n,
                        c703_hci_write_fn receive, void *context) {
    if (!s || !p || !receive || (kind != C703_HCI_EVENT && kind != C703_HCI_ACL))
        return C703_INVALID;
    const size_t header = kind == C703_HCI_EVENT ? 2u : 4u;
    while (n) {
        size_t target = s->total ? s->total : header;
        size_t count = target - s->used;
        if (count > n) count = n;
        memcpy(s->bytes + s->used, p, count);
        s->used += count;
        p += count;
        n -= count;
        if (!s->total && s->used == header) {
            size_t payload = kind == C703_HCI_EVENT ? s->bytes[1] : le16(s->bytes + 2);
            if (payload > sizeof(s->bytes) - header) {
                s->used = 0;
                return C703_INVALID;
            }
            s->total = header + payload;
        }
        if (s->total && s->total == s->used) {
            size_t size = s->total;
            s->total = s->used = 0;
            int rc = receive(context, kind, s->bytes, size);
            if (rc) return rc;
        }
    }
    return 0;
}
