/* SPDX-License-Identifier: GPL-3.0-only */
#include "c703_hci.h"
#include "c703_trace.h"
#include <string.h>

enum {
    RESET = 0x0c03, EVENT_MASK = 0x0c01, READ_BUFFER = 0x1005, SSP_MODE = 0x0c56,
    ACCEPT = 0x0409, IO_RESPONSE = 0x32, NUDGE_MS = 3000, ENCRYPT_MS = 700,
    SECURE_CONNECTIONS = 0x0c7a, LOCAL_NAME = 0x0c13, CREATE = 0x0405, DISCONNECT = 0x0406,
    AUTHENTICATE = 0x0411, ENCRYPT = 0x0413, KEY_SIZE = 0x1408,
    REPLY_LINK_KEY = 0x040b, NO_LINK_KEY = 0x040c, IO_REPLY = 0x042b, CONFIRM = 0x042c, DENY = 0x042d,
    CONNECTED = 0x03, DISCONNECTED = 0x05, AUTHENTICATED = 0x06, ENCRYPTION = 0x08,
    COMPLETE = 0x0e, STATUS = 0x0f, HARDWARE_ERROR = 0x10, COMPLETED_PACKETS = 0x13,
    PIN_REQUEST = 0x16, LINK_KEY_REQUEST = 0x17, LINK_KEY = 0x18, KEY_REFRESH = 0x30,
    IO_REQUEST = 0x31, USER_CONFIRMATION = 0x33, PASSKEY_REQUEST = 0x34,
    OOB_REQUEST = 0x35, SSP_RESULT = 0x36,
    CONTROL_MS = 5000, PAGE_MS = 12000, PAIR_MS = 30000, FRAGMENT_MS = 2000,
    NAME_SIZE = 248,
};

static uint16_t le(const uint8_t *b) {
    return (uint16_t)(b[0] | ((unsigned)b[1] << 8));
}

static void put(uint8_t *b, size_t n) {
    b[0] = (uint8_t)n;
    b[1] = (uint8_t)(n >> 8);
}

static void erase(void *bytes, size_t n) {
    volatile uint8_t *p = bytes;
    while (n--) *p++ = 0;
}

void c703_hci_reset(c703_hci *h) {
    if (!h) return;
    c703_classic_reset(&h->classic);
    erase(h, sizeof(*h));
}

static int finish(c703_hci *h, int rc) {
    if (!rc) return 0;
    const bool connected = h->connected;
    const uint16_t handle = h->handle;
    c703_hci_reset(h);
    h->connected = connected;
    h->handle = handle;
    return rc;
}

static void wait_for(c703_hci *h, c703_hci_state state, uint64_t interval) {
    h->state = state;
    h->state_deadline = h->now + interval;
}

static int command(c703_hci *h, uint16_t opcode, const uint8_t *p, size_t n) {
    uint8_t wire[3 + NAME_SIZE];
    if (!h->command_credit || h->command || n > sizeof(wire) - 3u) return C703_HCI_FAILED;
    put(wire, opcode);
    wire[2] = (uint8_t)n;
    if (n) memcpy(wire + 3, p, n);
    h->command = opcode;
    h->command_credit = false;
    const int rc = h->write(h->context, C703_HCI_COMMAND, wire, n + 3u);
    if (opcode == REPLY_LINK_KEY) erase(wire, sizeof(wire));
    return rc;
}

static int handle_command(c703_hci *h, uint16_t opcode, int value) {
    uint8_t p[3];
    put(p, h->handle);
    p[2] = (uint8_t)value;
    return command(h, opcode, p, value < 0 ? 2u : 3u);
}

static int clock_at(c703_hci *h, uint64_t now) {
    if (!h || h->state == C703_HCI_CLOSED) return C703_LINK_STOPPED;
    if (now < h->now || now > UINT64_MAX - PAIR_MS) return finish(h, C703_INVALID);
    if ((h->state_deadline && now >= h->state_deadline) ||
        (h->rx_deadline && now >= h->rx_deadline) ||
        (h->tx_deadline && now >= h->tx_deadline)) {
        trace("HCI no answer in state %u to %04x", (unsigned)h->state, (unsigned)h->command);
        return finish(h, C703_HCI_TIMEOUT);
    }
    if (h->state < C703_HCI_SECURE && now >= h->config->deadline_ms)
        return finish(h, C703_BOOT_EXPIRED);
    h->now = now;
    return 0;
}

int c703_hci_start(c703_hci *h, const uint8_t peer[6], const c703_bootstrap *config,
                   uint16_t transaction, c703_hci_write_fn write, void *ctx, uint64_t now) {
    return c703_hci_start_bonded(h, peer, config, transaction, write, ctx, now, NULL);
}

static const uint8_t *event_mask(void) {
    static const uint8_t keep[] = {
        CONNECTED, DISCONNECTED, AUTHENTICATED, ENCRYPTION, HARDWARE_ERROR,
        PIN_REQUEST, LINK_KEY_REQUEST, LINK_KEY, KEY_REFRESH, IO_REQUEST,
        USER_CONFIRMATION, PASSKEY_REQUEST, OOB_REQUEST, SSP_RESULT,
    };
    static uint8_t mask[8];
    for (size_t i = 0; i < sizeof(keep); ++i) {
        unsigned bit = keep[i] - 1u;
        mask[bit / 8u] |= (uint8_t)(1u << (bit % 8u));
    }
    return mask;
}

static int queue_pdu(void *ctx, const uint8_t *p, size_t n);

static int begin(c703_hci *h, const uint8_t peer[6], const c703_bootstrap *config,
                 uint16_t transaction, c703_hci_write_fn write, void *ctx, uint64_t now,
                 const struct c703_hci_bond *bond, bool called) {
    static const uint8_t zero[6], broadcast[] = {255,255,255,255,255,255};
    if (!h || !peer || !memcmp(peer, zero, 6) || !memcmp(peer, broadcast, 6) ||
        !config || config == &h->classic.stream.radio.boot || !write ||
        config->stage != C703_BOOT_WAIT_IDENTIFICATION || now >= config->deadline_ms ||
        now > UINT64_MAX - PAIR_MS || (bond && (!bond->lookup || !bond->save))) return C703_INVALID;
    uint8_t selected[6];
    memcpy(selected, peer, sizeof(selected));
    c703_hci_reset(h);
    memcpy(h->peer, selected, sizeof(h->peer));
    h->config = config;
    h->bond = bond;
    h->transaction = transaction;
    h->write = write;
    h->context = ctx;
    h->now = now;
    h->command_credit = true;
    wait_for(h, C703_HCI_INITIALIZING, CONTROL_MS);
    h->called = called;
    if (!called) return finish(h, command(h, RESET, NULL, 0));
    c703_services_init(&h->services, queue_pdu, h);
    return finish(h, command(h, EVENT_MASK, event_mask(), 8));
}

int c703_hci_start_bonded(c703_hci *h, const uint8_t peer[6], const c703_bootstrap *config,
                          uint16_t transaction, c703_hci_write_fn write, void *ctx, uint64_t now,
                          const struct c703_hci_bond *bond) {
    return begin(h, peer, config, transaction, write, ctx, now, bond, false);
}

int c703_hci_answer(c703_hci *h, const uint8_t peer[6], const c703_bootstrap *config,
                    uint16_t transaction, c703_hci_write_fn write, void *ctx, uint64_t now,
                    const struct c703_hci_bond *bond) {
    return begin(h, peer, config, transaction, write, ctx, now, bond, true);
}

/* The link is up, and PDUs may pass: a phone that called asks before it is paired. */
static bool talking(const c703_hci *h) {
    return h->state == C703_HCI_SECURE ||
           (h->called && h->state >= C703_HCI_PAIRING && h->state <= C703_HCI_VERIFYING);
}

static int queue_pdu(void *ctx, const uint8_t *p, size_t n) {
    c703_hci *h = ctx;
    if (!talking(h) || n < 4 || n > C703_HCI_PDU_MAX) return C703_INVALID;
    if (h->tx_count == C703_HCI_QUEUE) return C703_NO_SPACE;
    unsigned slot = (h->tx_head + (unsigned)h->tx_count) % C703_HCI_QUEUE;
    memcpy(h->tx[slot].bytes, p, n);
    h->tx[slot].size = (uint16_t)n;
    ++h->tx_count;
    return 0;
}

static int pump(c703_hci *h) {
    if (!talking(h)) return 0;
    unsigned limit = 16;
    while (h->tx_count && h->outstanding < h->acl_capacity && limit--) {
        uint8_t wire[C703_HCI_PDU_MAX + 4u];
        size_t n = (size_t)h->tx[h->tx_head].size - h->tx_offset;
        if (n > h->acl_mtu) n = h->acl_mtu;
        put(wire, h->handle | (h->tx_offset ? 0x1000u : 0u));
        put(wire + 2, n);
        memcpy(wire + 4, h->tx[h->tx_head].bytes + h->tx_offset, n);
        int rc = h->write(h->context, C703_HCI_ACL, wire, n + 4u);
        if (rc) return rc;
        ++h->outstanding;
        h->tx_offset = (uint16_t)(h->tx_offset + n);
        if (h->tx_offset == h->tx[h->tx_head].size) {
            h->tx_offset = 0;
            h->tx_head = (uint8_t)((h->tx_head + 1u) % C703_HCI_QUEUE);
            --h->tx_count;
        }
    }
    if (!h->tx_count || h->outstanding < h->acl_capacity) h->tx_deadline = 0;
    else if (!h->tx_deadline) h->tx_deadline = h->now + CONTROL_MS;
    return 0;
}

static int disconnect_controller(c703_hci *h) {
    wait_for(h, C703_HCI_DISCONNECTING, CONTROL_MS);
    h->rx_deadline = h->tx_deadline = 0;
    return handle_command(h, DISCONNECT, 0x13);
}

/* The phone that called waits. How it may pair, and the dash's name, were set before the chip listened. */
static int answer(c703_hci *h) {
    uint8_t accept[7];
    memcpy(accept, h->peer, 6);
    accept[6] = 1;              /* the phone stays the one that leads */
    wait_for(h, C703_HCI_CONNECTING, PAGE_MS);
    return command(h, ACCEPT, accept, sizeof(accept));
}

static int completed(c703_hci *h, const uint8_t *p, size_t n) {
    if (n < 3) return C703_INVALID;
    uint16_t opcode = le(p + 1);
    h->command_credit = p[0] > 0;
    if (!opcode || opcode != h->command) return 0;
    if (n < 4) return C703_INVALID;
    h->command = 0;
    const uint8_t enable = 1;
    uint8_t status = p[3];
    if (status) trace("HCI %04x status %02x", (unsigned)opcode, (unsigned)status);
    if (status && opcode != LOCAL_NAME && (opcode != SECURE_CONNECTIONS ||
        (status != 0x01 && status != 0x11))) return C703_HCI_FAILED;
    switch (opcode) {
    case RESET:
        return command(h, EVENT_MASK, event_mask(), 8);
    case EVENT_MASK:
        return command(h, READ_BUFFER, NULL, 0);
    case READ_BUFFER:
        if (n != 11 || le(p + 4) < 4 || !le(p + 7)) return C703_HCI_FAILED;
        h->acl_mtu = le(p + 4);
        if (h->acl_mtu > C703_HCI_PDU_MAX) h->acl_mtu = C703_HCI_PDU_MAX;
        h->acl_capacity = le(p + 7);
        return h->called ? answer(h) : command(h, SSP_MODE, &enable, 1);
    case SSP_MODE:
        return command(h, SECURE_CONNECTIONS, &enable, 1);
    case SECURE_CONNECTIONS: {
        /* So that the phone asks its owner about this name, not about the chip's own. */
        uint8_t name[NAME_SIZE] = {0};
        const char *text = h->config->accessory->name;
        for (size_t i = 0; i < sizeof(name) - 1u && text[i]; ++i) name[i] = (uint8_t)text[i];
        return command(h, LOCAL_NAME, name, sizeof(name));
    }
    case LOCAL_NAME: {
        uint8_t connect[13] = {0};
        memcpy(connect, h->peer, sizeof(h->peer));
        put(connect + 6, 0xcc18);
        connect[8] = 1;
        connect[12] = 1;
        wait_for(h, C703_HCI_CONNECTING, PAGE_MS);
        return command(h, CREATE, connect, sizeof(connect));
    }
    case KEY_SIZE:
        if (n != 7 || le(p + 4) != h->handle || p[6] != 16) return C703_HCI_DENIED;
        if (h->bond && !h->resumed_bond && !h->bond->save(h->bond->context, h->peer, h->pending_key))
            return C703_HCI_FAILED;
        erase(h->pending_key, sizeof(h->pending_key));
        h->state = C703_HCI_SECURE;
        h->state_deadline = 0;
        return c703_classic_start(&h->classic, h->config, h->transaction,
                                   queue_pdu, h, h->now);
    default:
        return 0;
    }
}

static int pair_event(c703_hci *h, uint8_t event, const uint8_t *p, size_t n) {
    if (h->state != C703_HCI_PAIRING) return 0;
    h->nudge = 0;               /* the phone does it */
    if (event == SSP_RESULT) {
        if (n != 7) return C703_INVALID;
        if (memcmp(p + 1, h->peer, 6)) return 0;
        if (p[0]) trace("HCI pairing status %02x", (unsigned)p[0]);
        if (p[0] || !h->confirmed) return C703_HCI_DENIED;
        h->ssp_complete = true;
        if (h->called && h->authenticated_key) h->nudge = h->now + ENCRYPT_MS;
        return 0;
    }
    if (n < 6) return C703_INVALID;
    if (memcmp(p, h->peer, 6)) return 0;
    switch (event) {
    case LINK_KEY_REQUEST: {
        if (n != 6 || h->confirmed || h->confirm_pending || h->resumed_bond) return C703_HCI_DENIED;
        uint8_t reply[6 + C703_BT_LINK_KEY_SIZE] = {0};
        bool found = h->bond && h->bond->lookup(h->bond->context, p, reply + 6);
        if (found) memcpy(reply, p, 6);
        int rc = found ? command(h, REPLY_LINK_KEY, reply, sizeof(reply)) : command(h, NO_LINK_KEY, p, 6);
        erase(reply, sizeof(reply));
        if (!rc) h->resumed_bond = found;
        return rc;
    }
    case IO_REQUEST: {
        if (n != 6) return C703_INVALID;
        uint8_t reply[9];
        memcpy(reply, p, 6);
        reply[6] = 1; /* DisplayYesNo. */
        reply[7] = 0; /* No OOB data. */
        reply[8] = 5; /* General bonding, MITM protection required. */
        return command(h, IO_REPLY, reply, sizeof(reply));
    }
    case USER_CONFIRMATION:
        if (n != 10 || h->confirm_pending || h->confirmed || h->resumed_bond) return C703_HCI_DENIED;
        h->number = (uint32_t)le(p + 6) | ((uint32_t)le(p + 8) << 16);
        if (h->number > 999999u) return C703_INVALID;
        h->confirm_pending = true;
        return 0;
    case LINK_KEY:
        if (n != 23 || h->resumed_bond || (p[22] != 0x05 && p[22] != 0x08)) return C703_HCI_DENIED;
        h->authenticated_key = true;
        if (h->called) h->nudge = h->now + ENCRYPT_MS;
        if (h->bond) memcpy(h->pending_key, p + 6, sizeof(h->pending_key));
        return 0;
    default:
        return C703_HCI_DENIED;
    }
}

static int packet_credits(c703_hci *h, const uint8_t *p, size_t n) {
    if (!n || n != 1u + 4u * p[0]) return C703_INVALID;
    if (!talking(h)) return 0;
    unsigned count = p[0];
    for (unsigned i = 0; i < count; ++i) {
        if (le(p + 1u + 4u * i) != h->handle) continue;
        uint16_t number = le(p + 3u + 4u * i);
        if (number > h->outstanding) return C703_HCI_FAILED;
        h->outstanding = (uint16_t)(h->outstanding - number);
        if (number) h->tx_deadline = 0;
    }
    return 0;
}

static int controller_event(c703_hci *h, const uint8_t *p, size_t n) {
    if (n < 2 || p[1] != n - 2u) return C703_INVALID;
    uint8_t event = p[0];
    p += 2;
    n -= 2;
    switch (event) {
    case COMPLETE: return completed(h, p, n);
    case COMPLETED_PACKETS: return packet_credits(h, p, n);
    case STATUS: {
        if (n != 4) return C703_INVALID;
        h->command_credit = p[1] > 0;
        if (le(p + 2) != h->command) return 0;
        if (p[0]) trace("HCI %04x status %02x", (unsigned)h->command, (unsigned)p[0]);
        /* The phone that called was first: it does what was asked for. */
        const bool first = h->called && (h->command == ENCRYPT || h->command == AUTHENTICATE);
        h->command = 0;
        return p[0] && !first ? C703_HCI_FAILED : 0;
    }
    case CONNECTED:
        if (n != 11) return C703_INVALID;
        if (h->state != C703_HCI_CONNECTING || memcmp(p + 3, h->peer, 6)) return 0;
        if (p[0]) trace("HCI connection status %02x", (unsigned)p[0]);
        if (p[0] || p[9] != 1 || le(p + 1) > 0x0eff) return C703_HCI_FAILED;
        h->handle = le(p + 1);
        h->connected = true;
        wait_for(h, C703_HCI_PAIRING, PAIR_MS);
        if (h->called) {
            h->nudge = h->now + NUDGE_MS;
            return 0;
        }
        return handle_command(h, AUTHENTICATE, -1);
    case PIN_REQUEST: case LINK_KEY_REQUEST: case IO_REQUEST: case USER_CONFIRMATION:
    case PASSKEY_REQUEST: case OOB_REQUEST: case LINK_KEY: case SSP_RESULT:
        return pair_event(h, event, p, n);
    case AUTHENTICATED:
        if (n != 3) return C703_INVALID;
        if (h->state != C703_HCI_PAIRING || le(p + 1) != h->handle) return 0;
        if (p[0]) trace("HCI authentication status %02x, key %u", (unsigned)p[0], h->resumed_bond);
        if ((p[0] == 0x05 || p[0] == 0x06) && h->resumed_bond && h->bond->forget) /* another key, or none */
            h->bond->forget(h->bond->context, h->peer);
        if (p[0] || (!h->resumed_bond && (!h->confirmed || !h->ssp_complete || !h->authenticated_key)))
            return C703_HCI_DENIED;
        h->nudge = 0;
        wait_for(h, C703_HCI_ENCRYPTING, CONTROL_MS);
        return handle_command(h, ENCRYPT, 1);
    case ENCRYPTION:
        if (n != 4) return C703_INVALID;
        if (le(p + 1) != h->handle) return 0;
        /* A phone that called encrypts by itself; only with the key it has just agreed on. */
        if (h->called && h->state == C703_HCI_PAIRING) {
            if (!h->resumed_bond && (!h->confirmed || !h->ssp_complete || !h->authenticated_key)) return C703_HCI_DENIED;
            h->state = C703_HCI_ENCRYPTING;
        }
        if (h->state < C703_HCI_ENCRYPTING) return 0;
        if (p[0] || !p[3] || p[3] > 2) return C703_HCI_DENIED;
        h->nudge = 0;
        if (h->state != C703_HCI_ENCRYPTING) return 0;
        wait_for(h, C703_HCI_VERIFYING, CONTROL_MS);
        return handle_command(h, KEY_SIZE, -1);
    case KEY_REFRESH:
        if (n != 3) return C703_INVALID;
        return h->state == C703_HCI_SECURE && le(p + 1) == h->handle && p[0] ? C703_HCI_DENIED : 0;
    case DISCONNECTED:
        if (n != 4) return C703_INVALID;
        if (h->state < C703_HCI_PAIRING || le(p + 1) != h->handle) return 0;
        trace("HCI disconnected, status %02x reason %02x", (unsigned)p[0], (unsigned)p[3]);
        if (p[0]) return C703_HCI_FAILED;
        h->connected = false;
        if (h->state != C703_HCI_DISCONNECTING) return C703_LINK_STOPPED;
        c703_hci_reset(h);
        return 0;
    case HARDWARE_ERROR:
        return C703_HCI_FAILED;
    default:
        return 0;
    }
}

static int acl(c703_hci *h, const uint8_t *p, size_t n) {
    if (n < 4 || le(p + 2) != n - 4u) return C703_INVALID;
    uint16_t flags = le(p);
    if (!talking(h) || (flags & 0x0fffu) != h->handle || flags >> 14)
        return 0;
    unsigned boundary = (flags >> 12) & 3u;
    p += 4;
    n -= 4;
    if (boundary == 2) {
        if (n < 4 || (unsigned)le(p) + 4u > sizeof(h->rx)) return C703_INVALID;
        h->rx_total = (uint16_t)(le(p) + 4u);
        h->rx_used = 0;
        h->rx_deadline = h->now + FRAGMENT_MS;
    } else if (boundary != 1 || !h->rx_total || !n) {
        return C703_INVALID;
    }
    if (n > (size_t)(h->rx_total - h->rx_used)) return C703_INVALID;
    memcpy(h->rx + h->rx_used, p, n);
    h->rx_used = (uint16_t)(h->rx_used + n);
    if (h->rx_used != h->rx_total) return 0;
    h->rx_total = 0;
    h->rx_deadline = 0;
    int rc;
    if (h->called) {
        rc = c703_services_feed(&h->services, h->rx, h->rx_used, h->state != C703_HCI_SECURE);
        if (rc) return rc < 0 ? rc : 0;
    }
    if (h->state != C703_HCI_SECURE) return 0;
    rc = c703_classic_feed(&h->classic, h->rx, h->rx_used, h->now);
    if (!rc && h->classic.state == C703_CLASSIC_CLOSED) rc = disconnect_controller(h);
    return rc;
}

int c703_hci_feed(c703_hci *h, uint8_t kind, const uint8_t *p, size_t n, uint64_t now) {
    int rc = clock_at(h, now);
    if (rc) return rc;
    if (!p) return finish(h, C703_INVALID);
    if (kind == C703_HCI_EVENT) rc = controller_event(h, p, n);
    else if (kind == C703_HCI_ACL) rc = acl(h, p, n);
    else rc = C703_INVALID;
    if (!rc) rc = pump(h);
    return finish(h, rc);
}

int c703_hci_tick(c703_hci *h, uint64_t now) {
    int rc = clock_at(h, now);
    if (rc) return rc;
    if (h->nudge && now >= h->nudge && h->state == C703_HCI_PAIRING && h->command_credit && !h->command) {
        h->nudge = 0;
        if (!h->authenticated_key) return finish(h, handle_command(h, AUTHENTICATE, -1));
        if (h->confirmed && h->ssp_complete) {
            wait_for(h, C703_HCI_ENCRYPTING, CONTROL_MS);
            return finish(h, handle_command(h, ENCRYPT, 1));
        }
    }
    if (h->state == C703_HCI_SECURE) rc = c703_classic_tick(&h->classic, now);
    if (!rc) rc = pump(h);
    return finish(h, rc);
}

bool c703_hci_confirmation(const c703_hci *h, uint32_t *number) {
    if (!h || !number || !h->confirm_pending || h->state != C703_HCI_PAIRING) return false;
    *number = h->number;
    return true;
}

int c703_hci_confirm(c703_hci *h, uint32_t displayed, bool accept, uint64_t now) {
    int rc = clock_at(h, now);
    if (rc) return rc;
    uint32_t number;
    if (!c703_hci_confirmation(h, &number) || displayed != number) return C703_INVALID;
    if (!h->command_credit || h->command) return C703_NO_SPACE;
    h->confirmed = accept;
    h->confirm_pending = false;
    return finish(h, command(h, accept ? CONFIRM : DENY, h->peer, 6));
}

int c703_hci_disconnect(c703_hci *h, uint64_t now) {
    int rc = clock_at(h, now);
    if (rc) return rc;
    if (h->state == C703_HCI_DISCONNECTING) return 0;
    if (h->state == C703_HCI_SECURE && h->classic.acl.peer_cid) {
        rc = c703_classic_disconnect(&h->classic, now);
        if (!rc) rc = pump(h);
    } else if (h->state >= C703_HCI_PAIRING) {
        c703_classic_reset(&h->classic);
        rc = disconnect_controller(h);
    } else rc = C703_LINK_STOPPED;
    return finish(h, rc);
}

uint64_t c703_hci_deadline(const c703_hci *h) {
    if (!h || h->state == C703_HCI_CLOSED) return UINT64_MAX;
    uint64_t end = h->state < C703_HCI_SECURE ? h->config->deadline_ms : UINT64_MAX;
    const uint64_t all[] = {h->state_deadline, h->rx_deadline, h->tx_deadline,
                            h->state == C703_HCI_PAIRING && !h->command ? h->nudge : 0};
    for (size_t i = 0; i < sizeof(all) / sizeof(*all); ++i)
        if (all[i] && all[i] < end) end = all[i];
    if (h->state == C703_HCI_SECURE) {
        uint64_t next = c703_classic_deadline(&h->classic);
        if (next < end) end = next;
        if (h->tx_count && h->outstanding < h->acl_capacity) return h->now;
    }
    return end;
}
