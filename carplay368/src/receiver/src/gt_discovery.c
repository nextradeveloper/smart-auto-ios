/* SPDX-License-Identifier: GPL-3.0-only */
#define _POSIX_C_SOURCE 200809L
#include "c703_gt_discovery.h"
#include "c703_h4.h"

#include "c703_services.h"
#include "c703_trace.h"

#include <errno.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

enum {
    LOCAL_NAME = 0x0c13, SCAN_ENABLE = 0x0c1a, ACCEPT_TIMEOUT = 0x0c16, CLASS = 0x0c24, EXTENDED = 0x0c52, SSP = 0x0c56,
    SECURE_CONNECTIONS = 0x0c7a,
    PAGE_SCAN = 0x0c1c, INQUIRY_SCAN = 0x0c1e, INQUIRY_SCAN_TYPE = 0x0c43, PAGE_SCAN_TYPE = 0x0c47,
    CONNECTION_REQUEST = 0x04, LISTEN = 0,
    /* A call lasts some 5 s: longer than a search, so it always meets a chip that listens. */
    LISTEN_MS = 6000, FOUND_MS = 3000, LISTEN_LONG_MS = 16000, LONG_AFTER = 18, WANTED_MS = 500,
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
    const struct c703_gt_search *search;
    bool done, visible;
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

/* What makes the dash visible. A chip that knows one of them not still searches. */
static bool may_fail(uint16_t command) {
    return command == LOCAL_NAME || command == SCAN_ENABLE || command == ACCEPT_TIMEOUT || command == CLASS ||
           command == EXTENDED || command == SSP || command == PAGE_SCAN || command == INQUIRY_SCAN ||
           command == INQUIRY_SCAN_TYPE || command == PAGE_SCAN_TYPE || command == SECURE_CONNECTIONS;
}

/* A phone calls. Another device gets no answer and gives up. */
static int request_event(struct scan *scan, const uint8_t *p, size_t size) {
    if (size != 10) return C703_INVALID;
    if (p[9] != 1 || (p[7] & 0x1fu) != 2 || !scan->visible) {
        trace("CALL of kind %u class %u, not a phone", (unsigned)p[9], (unsigned)(p[7] & 0x1fu));
        return 0;
    }
    uint8_t address[6];
    reverse_address(address, p);
    if (!address_ok(address)) return C703_INVALID;
    if (scan->search->from && memcmp(address, scan->search->from, sizeof(address))) {
        trace("CALL of another phone");
        return 0;
    }
    struct c703_gt_phone *phone = scan->result.phones;
    memcpy(phone->address, address, sizeof(address));
    phone->dbm = C703_GT_DBM_UNKNOWN;
    scan->result.count = 1;
    scan->result.called = scan->done = true;
    return 0;
}

static int complete_event(struct scan *scan, const uint8_t *p, size_t size) {
    if (size < 3) return C703_INVALID;
    if (scan->command == LISTEN || le16(p + 1) != scan->command) return 0;   /* 0: a chip only says that it takes commands */
    if (scan->command == READ_ADDRESS) {
        if (size != 10) return C703_INVALID;
        if (p[3]) return C703_HCI_FAILED;
        reverse_address(scan->result.local, p + 4);
        if (!address_ok(scan->result.local)) return C703_INVALID;
    } else if (scan->command == INQUIRY_MODE || scan->command == INQUIRY_CANCEL) {
        if (size != 4) return C703_INVALID; /* A chip without the mode says no strengths. */
    } else if (!may_fail(scan->command)) {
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
        if (!p[0] || scan->command == LISTEN || le16(p + 2) != scan->command) return 0;
        scan->done = true;
        return scan->command == INQUIRY_MODE || may_fail(scan->command) ? 0 : C703_HCI_FAILED;
    case INQUIRY_RESULT:
    case INQUIRY_RSSI:
    case INQUIRY_EXTENDED:
        return scan->command == INQUIRY && !scan->result.called ? result_event(scan, event, p, size) : 0;
    case CONNECTION_REQUEST:
        return request_event(scan, p, size);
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
    uint8_t command[3 + 248] = {(uint8_t)opcode, (uint8_t)(opcode >> 8), (uint8_t)count};
    if (count) memcpy(command + 3, parameters, count);
    const int64_t begin = time_ms();
    if (begin < 0) return C703_H4_IO;
    scan->command = opcode;
    scan->done = false;
    const bool ask = scan->search->wanted && (opcode == LISTEN || opcode == INQUIRY);
    int rc = opcode == LISTEN ? 0 : c703_h4_write(&scan->transport, C703_HCI_COMMAND, command, count + 3u);
    while (!rc && !scan->done) {
        const int64_t now = time_ms();
        if (now < 0) return C703_H4_IO;
        if (now >= begin + limit_ms) return opcode == LISTEN ? 0 : C703_HCI_TIMEOUT;
        if (ask && !scan->search->wanted(scan->search->context)) return C703_LINK_STOPPED;
        int left = (int)(begin + limit_ms - now);
        if (ask && left > WANTED_MS) left = WANTED_MS;
        /* What stops a search does not stop the request that ends it. */
        struct pollfd fds[] = {c703_h4_poll(&scan->transport),
                               {opcode == INQUIRY_CANCEL ? -1 : scan->stop_fd, POLLIN, 0}};
        const int ready = poll(fds, 2, left);
        if (ready < 0) return errno == EINTR ? C703_LINK_STOPPED : C703_H4_IO;
        if (!ready) continue;
        if (fds[1].revents) return C703_LINK_STOPPED;
        rc = c703_h4_dispatch(&scan->transport, fds[0].revents, receive, scan);
    }
    return rc;
}

static int visible(struct scan *scan) {
    uint8_t text[248] = {0}, extended[241] = {0};
    /* Audio and rendering; a car's audio. For 20 s a call may wait. */
    static const uint8_t car[] = {0x20, 0x04, 0x24}, wait[] = {0x00, 0x7d}, on = 1;
    /* 11 ms in every 160 for a call, in every 320 for a search, each on two channels. A chip left alone
     * listens every 1.28 and 2.56 s: too seldom for a dash with a weak antenna. */
    static const uint8_t page[] = {0x00, 0x01, 0x12, 0x00}, inquiry[] = {0x00, 0x02, 0x12, 0x00};
    const int n = snprintf((char *)text, 32, "%s %02X%02X", scan->search->name, scan->result.local[4], scan->result.local[5]);
    if (n < 1 || n > 31) return C703_INVALID;
    uint8_t *p = extended + 1;          /* 0: without error correction */
    *p++ = (uint8_t)(n + 1);
    *p++ = 0x09;                        /* the whole name */
    memcpy(p, text, (size_t)n);
    p += n;
    *p++ = 33;
    *p++ = 0x07;                        /* all 16-byte services */
    for (size_t i = 0; i < 16; ++i) p[i] = c703_uuid_iap2[15 - i], p[16 + i] = c703_uuid_carplay[15 - i];
    int rc = query(scan, SSP, &on, 1, COMMAND_MS);
    /* Now or never: a chip that listens for calls, or has one, says no to it (0x0c). */
    if (!rc) rc = query(scan, SECURE_CONNECTIONS, &on, 1, COMMAND_MS);
    if (!rc) rc = query(scan, LOCAL_NAME, text, sizeof(text), COMMAND_MS);
    if (!rc) rc = query(scan, CLASS, car, sizeof(car), COMMAND_MS);
    if (!rc) rc = query(scan, EXTENDED, extended, sizeof(extended), COMMAND_MS);
    if (!rc) rc = query(scan, ACCEPT_TIMEOUT, wait, sizeof(wait), COMMAND_MS);
    if (!rc) rc = query(scan, PAGE_SCAN, page, sizeof(page), COMMAND_MS);
    if (!rc) rc = query(scan, INQUIRY_SCAN, inquiry, sizeof(inquiry), COMMAND_MS);
    if (!rc) rc = query(scan, PAGE_SCAN_TYPE, &on, 1, COMMAND_MS);
    if (!rc) rc = query(scan, INQUIRY_SCAN_TYPE, &on, 1, COMMAND_MS);
    scan->visible = !rc;
    return rc;
}

/* Said again after each search: a chip may have dropped it. */
static int listen_for(struct scan *scan, int ms) {
    static const uint8_t both = 3;
    int rc = query(scan, SCAN_ENABLE, &both, 1, COMMAND_MS);
    if (!rc && !scan->result.called) rc = query(scan, LISTEN, NULL, 0, ms);
    return rc;
}

static int search_once(struct scan *scan) {
    static const uint8_t inquiry[] = {0x33, 0x8b, 0x9e, 3, 0}; /* GIAC, 3.84 s. */
    ++scan->result.searches;
    int rc = query(scan, INQUIRY, inquiry, sizeof(inquiry), INQUIRY_MS);
    if (!rc && scan->result.called) (void)query(scan, INQUIRY_CANCEL, NULL, 0, COMMAND_MS);
    else if (rc && !scan->done) {
        if (scan->transport.queued && !scan->transport.written) scan->transport.queued = 0; /* Never sent. */
        else (void)query(scan, INQUIRY_CANCEL, NULL, 0, COMMAND_MS);
    }
    return rc;
}

static int discover(struct scan *scan) {
    static const uint8_t with_dbm = 1;
    const struct c703_gt_search *search = scan->search;
    int rc = query(scan, READ_ADDRESS, NULL, 0, COMMAND_MS);
    if (!rc) rc = query(scan, INQUIRY_MODE, &with_dbm, 1, COMMAND_MS);
    if (!rc) rc = visible(scan);
    if (!rc) rc = listen_for(scan, search->listen_first || search->listen_only ? LISTEN_MS : 0);
    while (!rc && !scan->result.called && !scan->result.count) {
        if (!search->listen_only) rc = search_once(scan);
        if (rc || scan->result.called) break;
        /* The owner of one that was found may have chosen the dash just now: then the phone calls first. The
         * chip is the hotspot's too, so after some minutes it searches less. */
        rc = listen_for(scan, scan->result.count ? FOUND_MS : scan->result.searches < LONG_AFTER ? LISTEN_MS : LISTEN_LONG_MS);
    }
    return rc;
}

int c703_gt_discover(int fd, int stop_fd, const struct c703_gt_search *search, struct c703_gt_discovery *out) {
    if (!out || !search || !search->name) return C703_INVALID;
    *out = (struct c703_gt_discovery){0};
    struct scan scan = {.stop_fd = stop_fd, .search = search};
    int rc = c703_h4_init(&scan.transport, fd);
    if (rc) return rc;
    rc = discover(&scan);
    c703_h4_close(&scan.transport);
    if (!rc) *out = scan.result;
    else out->searches = scan.result.searches;
    return rc;
}
