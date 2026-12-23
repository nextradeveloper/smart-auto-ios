/* SPDX-License-Identifier: GPL-3.0-only */
#define _POSIX_C_SOURCE 200809L
#include "c703_gt_discovery.h"
#include "c703_h4.h"

#include <errno.h>
#include <string.h>
#include <time.h>

enum {
    READ_ADDRESS = 0x1009, INQUIRY = 0x0401, INQUIRY_CANCEL = 0x0402,
    REMOTE_NAME = 0x0419, REMOTE_NAME_CANCEL = 0x041a,
    INQUIRY_COMPLETE = 0x01, INQUIRY_RESULT = 0x02, NAME_COMPLETE = 0x07,
    COMMAND_COMPLETE = 0x0e, COMMAND_STATUS = 0x0f, HARDWARE_ERROR = 0x10,
    INQUIRY_RSSI = 0x22, INQUIRY_EXTENDED = 0x2f,
    COMMAND_MS = 1000, INQUIRY_MS = 6500, NAME_MS = 1000, ALL_NAMES_MS = 5000,
};

struct scan {
    c703_h4 transport;
    struct c703_gt_discovery result;
    uint8_t repetition[C703_GT_PHONE_MAX];
    uint16_t command;
    size_t phone;
    bool done, cancel_ack, name_done;
};

static int64_t time_ms(void) {
    struct timespec now;
    if (clock_gettime(CLOCK_MONOTONIC, &now)) return -1;
    return (int64_t)now.tv_sec * 1000 + now.tv_nsec / 1000000;
}

static uint16_t le16(const uint8_t p[2]) {
    return (uint16_t)(p[0] | ((unsigned)p[1] << 8));
}

static void reverse_address(uint8_t out[6], const uint8_t in[6]) {
    for (size_t i = 0; i < 6; ++i) out[i] = in[5 - i];
}

static bool address_ok(const uint8_t address[6]) {
    static const uint8_t zero[6];
    return !(address[0] & 1u) && memcmp(address, zero, sizeof(zero));
}

static int result_event(struct scan *scan, uint8_t event, const uint8_t *p, size_t size) {
    /* Standard result has two reserved bytes, RSSI/extended have one. */
    const size_t stride = event == INQUIRY_EXTENDED ? 254u : 14u;
    const size_t class_offset = event == INQUIRY_RESULT ? 9u : 8u;
    if (!size || !p[0] || size != 1u + stride * p[0] ||
        (event == INQUIRY_EXTENDED && p[0] != 1)) return C703_INVALID;

    for (size_t i = 0; i < p[0]; ++i) {
        const uint8_t *response = p + 1u + i * stride;
        if ((response[class_offset + 1] & 0x1fu) != 2) continue; /* Phone. */
        uint8_t address[6];
        reverse_address(address, response);
        if (!address_ok(address) || response[6] > 2) return C703_INVALID;
        if (!memcmp(address, scan->result.local, sizeof(address))) continue;
        size_t phone = 0;
        while (phone < scan->result.count &&
               memcmp(scan->result.phones[phone].address, address, sizeof(address))) ++phone;
        if (phone == scan->result.count && phone < C703_GT_PHONE_MAX) {
            memcpy(scan->result.phones[phone].address, address, sizeof(address));
            scan->repetition[phone] = response[6];
            ++scan->result.count;
        }
    }
    return 0;
}

static int complete_event(struct scan *scan, const uint8_t *p, size_t size) {
    if (size < 3) return C703_INVALID;
    if (le16(p + 1) != scan->command) return 0;
    if (scan->command == READ_ADDRESS) {
        if (size != 10) return C703_INVALID;
        if (p[3]) return C703_HCI_FAILED;
        reverse_address(scan->result.local, p + 4);
        if (!address_ok(scan->result.local)) return C703_INVALID;
    } else if (scan->command == INQUIRY_CANCEL) {
        if (size != 4) return C703_INVALID;
    } else if (scan->command == REMOTE_NAME_CANCEL) {
        if (size != 10) return C703_INVALID;
        uint8_t address[6];
        reverse_address(address, p + 4);
        if (memcmp(address, scan->result.phones[scan->phone].address, sizeof(address))) return C703_INVALID;
        /* An already-completed name request has no completion left to drain. */
        scan->cancel_ack = true;
        scan->done = p[3] || scan->name_done;
        return 0;
    } else {
        return C703_INVALID;
    }
    scan->done = true;
    return 0;
}

static int name_event(struct scan *scan, const uint8_t *p, size_t size) {
    if (size != 255) return C703_INVALID;
    struct c703_gt_phone *phone = &scan->result.phones[scan->phone];
    uint8_t address[6];
    reverse_address(address, p + 1);
    if (memcmp(address, phone->address, sizeof(address))) return 0;

    if (scan->command == REMOTE_NAME && !p[0]) {
        for (size_t i = 0; i < sizeof(phone->name) - 1u && p[7 + i]; ++i) {
            uint8_t ch = p[7 + i];
            phone->name[i] = ch < 32 || ch == 127 ? '?' : (char)ch;
        }
    }
    scan->name_done = true;
    scan->done = scan->command == REMOTE_NAME || scan->cancel_ack;
    return 0;
}

static int receive(void *context, uint8_t kind, const uint8_t *p, size_t size) {
    struct scan *scan = context;
    if (kind != C703_HCI_EVENT) return 0;
    if (size < 2 || p[1] != size - 2u) return C703_INVALID;
    const uint8_t event = *p;
    p += 2;
    size -= 2;
    switch (event) {
    case HARDWARE_ERROR:
        return C703_HCI_FAILED;
    case COMMAND_COMPLETE:
        return complete_event(scan, p, size);
    case COMMAND_STATUS:
        if (size != 4) return C703_INVALID;
        if (!p[0] || le16(p + 2) != scan->command) return 0;
        scan->done = true;
        return scan->command == REMOTE_NAME ? 0 : C703_HCI_FAILED;
    case INQUIRY_RESULT:
    case INQUIRY_RSSI:
    case INQUIRY_EXTENDED:
        return scan->command == INQUIRY ? result_event(scan, event, p, size) : 0;
    case INQUIRY_COMPLETE:
        if (scan->command != INQUIRY) return 0;
        if (size != 1) return C703_INVALID;
        scan->done = true;
        return p[0] ? C703_HCI_FAILED : 0;
    case NAME_COMPLETE:
        if (scan->command != REMOTE_NAME && scan->command != REMOTE_NAME_CANCEL) return 0;
        return name_event(scan, p, size);
    default:
        return 0;
    }
}

static int query(struct scan *scan, uint16_t opcode, const uint8_t *parameters, size_t count,
                 int64_t deadline) {
    uint8_t command[13] = {(uint8_t)opcode, (uint8_t)(opcode >> 8), (uint8_t)count};
    if (count) memcpy(command + 3, parameters, count);
    scan->command = opcode;
    scan->done = scan->cancel_ack = scan->name_done = false;
    int rc = c703_h4_write(&scan->transport, C703_HCI_COMMAND, command, count + 3u);
    while (!rc && !scan->done) {
        int64_t now = time_ms();
        if (now < 0) return C703_H4_IO;
        if (now >= deadline) return C703_HCI_TIMEOUT;
        struct pollfd poll_fd = c703_h4_poll(&scan->transport);
        int ready = poll(&poll_fd, 1, (int)(deadline - now));
        if (ready < 0) return errno == EINTR ? C703_LINK_STOPPED : C703_H4_IO;
        if (!ready) return C703_HCI_TIMEOUT;
        rc = c703_h4_dispatch(&scan->transport, poll_fd.revents, receive, scan);
    }
    return rc;
}

static void cancel(struct scan *scan, uint16_t opcode, const uint8_t *parameters, size_t count) {
    int64_t now = time_ms();
    if (!scan->done && now >= 0) {
        if (scan->transport.queued && !scan->transport.written) {
            scan->transport.queued = 0;
            return; /* Interrupted before writing the request. */
        }
        (void)query(scan, opcode, parameters, count, now + COMMAND_MS);
    }
}

static int discover(struct scan *scan) {
    int64_t now = time_ms();
    if (now < 0) return C703_H4_IO;
    int rc = query(scan, READ_ADDRESS, NULL, 0, now + COMMAND_MS);
    if (rc) return rc;

    static const uint8_t inquiry[] = {0x33, 0x8b, 0x9e, 4, 0}; /* GIAC, 5.12 s. */
    now = time_ms();
    if (now < 0) return C703_H4_IO;
    rc = query(scan, INQUIRY, inquiry, sizeof(inquiry), now + INQUIRY_MS);
    if (rc) {
        cancel(scan, INQUIRY_CANCEL, NULL, 0);
        return rc;
    }

    now = time_ms();
    if (now < 0) return C703_H4_IO;
    const int64_t end_names = now + ALL_NAMES_MS;
    for (scan->phone = 0; scan->phone < scan->result.count; ++scan->phone) {
        now = time_ms();
        if (now < 0) return C703_H4_IO;
        if (now >= end_names) break;
        uint8_t request[10] = {0};
        reverse_address(request, scan->result.phones[scan->phone].address);
        request[6] = scan->repetition[scan->phone];
        int64_t deadline = now + NAME_MS;
        if (deadline > end_names) deadline = end_names;
        rc = query(scan, REMOTE_NAME, request, sizeof(request), deadline);
        if (rc) {
            cancel(scan, REMOTE_NAME_CANCEL, request, 6);
            if (rc != C703_HCI_TIMEOUT) return rc;
        }
    }
    return 0;
}

int c703_gt_discover(int fd, struct c703_gt_discovery *out) {
    if (!out) return C703_INVALID;
    *out = (struct c703_gt_discovery){0};
    struct scan scan = {0};
    int rc = c703_h4_init(&scan.transport, fd);
    if (rc) return rc;
    rc = discover(&scan);
    c703_h4_close(&scan.transport);
    if (!rc) *out = scan.result;
    return rc;
}
