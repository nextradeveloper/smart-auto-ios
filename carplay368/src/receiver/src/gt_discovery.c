/* SPDX-License-Identifier: GPL-3.0-only */
#define _POSIX_C_SOURCE 200809L
#include "c703_gt_discovery.h"
#include "c703_h4.h"

#include <errno.h>
#include <string.h>
#include <time.h>

enum {
    READ_ADDRESS = 0x1009, INQUIRY_MODE = 0x0c45, INQUIRY = 0x0401, INQUIRY_CANCEL = 0x0402,
    INQUIRY_COMPLETE = 0x01, INQUIRY_RESULT = 0x02,
    COMMAND_COMPLETE = 0x0e, COMMAND_STATUS = 0x0f, HARDWARE_ERROR = 0x10,
    INQUIRY_RSSI = 0x22, INQUIRY_EXTENDED = 0x2f,
    COMMAND_MS = 1000, INQUIRY_MS = 6500, DBM_MAX = 20,
};

struct scan {
    c703_h4 transport;
    struct c703_gt_discovery result;
    uint16_t command;
    int stop_fd;
    bool done;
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
    /* Standard result has two reserved bytes, RSSI/extended have one, and the
     * strength where the standard one has the end of the clock offset. */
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
        int8_t dbm = event == INQUIRY_RESULT ? C703_GT_DBM_UNKNOWN : (int8_t)response[13];
        if (dbm > DBM_MAX) dbm = C703_GT_DBM_UNKNOWN;
        struct c703_gt_phone *phone = scan->result.phones, *const end = phone + scan->result.count;
        while (phone < end && memcmp(phone->address, address, sizeof(address))) ++phone;
        if (phone == end) {
            if (scan->result.count == C703_GT_PHONE_MAX) continue;
            memcpy(phone->address, address, sizeof(address));
            phone->dbm = C703_GT_DBM_UNKNOWN;
            ++scan->result.count;
        }
        if (dbm > phone->dbm) phone->dbm = dbm;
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
    } else if (scan->command == INQUIRY_MODE || scan->command == INQUIRY_CANCEL) {
        if (size != 4) return C703_INVALID; /* A chip without the mode says no strengths. */
    } else {
        return C703_INVALID;
    }
    scan->done = true;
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
        return scan->command == INQUIRY_MODE ? 0 : C703_HCI_FAILED;
    case INQUIRY_RESULT:
    case INQUIRY_RSSI:
    case INQUIRY_EXTENDED:
        return scan->command == INQUIRY ? result_event(scan, event, p, size) : 0;
    case INQUIRY_COMPLETE:
        if (scan->command != INQUIRY) return 0;
        if (size != 1) return C703_INVALID;
        scan->done = true;
        return p[0] ? C703_HCI_FAILED : 0;
    default:
        return 0;
    }
}

static int query(struct scan *scan, uint16_t opcode, const uint8_t *parameters, size_t count, int limit_ms) {
    uint8_t command[8] = {(uint8_t)opcode, (uint8_t)(opcode >> 8), (uint8_t)count};
    if (count) memcpy(command + 3, parameters, count);
    const int64_t begin = time_ms();
    if (begin < 0) return C703_H4_IO;
    scan->command = opcode;
    scan->done = false;
    int rc = c703_h4_write(&scan->transport, C703_HCI_COMMAND, command, count + 3u);
    while (!rc && !scan->done) {
        const int64_t now = time_ms();
        if (now < 0) return C703_H4_IO;
        if (now >= begin + limit_ms) return C703_HCI_TIMEOUT;
        /* What stops a search does not stop the request that ends it. */
        struct pollfd fds[] = {c703_h4_poll(&scan->transport),
                               {opcode == INQUIRY_CANCEL ? -1 : scan->stop_fd, POLLIN, 0}};
        const int ready = poll(fds, 2, (int)(begin + limit_ms - now));
        if (ready < 0) return errno == EINTR ? C703_LINK_STOPPED : C703_H4_IO;
        if (!ready) return C703_HCI_TIMEOUT;
        if (fds[1].revents) return C703_LINK_STOPPED;
        rc = c703_h4_dispatch(&scan->transport, fds[0].revents, receive, scan);
    }
    return rc;
}

static int discover(struct scan *scan) {
    static const uint8_t with_dbm = 1;
    static const uint8_t inquiry[] = {0x33, 0x8b, 0x9e, 4, 0}; /* GIAC, 5.12 s. */
    int rc = query(scan, READ_ADDRESS, NULL, 0, COMMAND_MS);
    if (!rc) rc = query(scan, INQUIRY_MODE, &with_dbm, 1, COMMAND_MS);
    if (rc) return rc;
    rc = query(scan, INQUIRY, inquiry, sizeof(inquiry), INQUIRY_MS);
    if (rc && !scan->done) {
        if (scan->transport.queued && !scan->transport.written) scan->transport.queued = 0; /* Never sent. */
        else (void)query(scan, INQUIRY_CANCEL, NULL, 0, COMMAND_MS);
    }
    return rc;
}

int c703_gt_discover(int fd, int stop_fd, struct c703_gt_discovery *out) {
    if (!out) return C703_INVALID;
    *out = (struct c703_gt_discovery){0};
    struct scan scan = {.stop_fd = stop_fd};
    int rc = c703_h4_init(&scan.transport, fd);
    if (rc) return rc;
    rc = discover(&scan);
    c703_h4_close(&scan.transport);
    if (!rc) *out = scan.result;
    return rc;
}
