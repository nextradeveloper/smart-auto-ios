/* SPDX-License-Identifier: GPL-3.0-only
 * Wireless link state machine adapted from DiPlay's Iap2LinkEngine.kt.
 * The transport and accessory authentication live above/below this module.
 */
#include "c703_link.h"
#include <string.h>

enum {
    HEADER = 9, CHECKSUM = 1, SYNC_FIXED = 10, DESCRIPTOR = 3,
    SYN = 0x80, ACK = 0x40, EAK = 0x20, RST = 0x10,
    INITIAL_SEQUENCE = 99, MARKER_RETRY_MS = 1000, SYN_RETRY_MS = 500,
    HANDSHAKE_MS = 10000, ACK_MS = 500, RETRY_MS = 4000, FRAME_TIMEOUT_MS = 5000,
    MAX_RETRIES = 4, ACK_INTERVAL = 3, FIRST_SESSION = 10,
};
static const uint8_t marker[] = {0xff, 0x55, 0x02, 0x00, 0xee, 0x10};
static const uint8_t descriptors[] = {10, 0, 2, 11, 2, 1, 12, 1, 2};

static uint16_t get16(const uint8_t *p) {
    return (uint16_t)((uint16_t)p[0] << 8 | p[1]);
}

static uint8_t checksum(const uint8_t *bytes, size_t size) {
    unsigned sum = 0;
    for (size_t i = 0; i < size; ++i) sum += bytes[i];
    return (uint8_t)(0u - sum);
}

static uint8_t distance(uint8_t sequence, uint8_t base) {
    return (uint8_t)(sequence - base);
}

static uint64_t arm(uint64_t now, unsigned delay) {
    return now < UINT64_MAX - delay ? now + delay : UINT64_MAX - 1;
}

static int due(uint64_t deadline, uint64_t now) {
    return deadline != C703_LINK_NO_DEADLINE && deadline <= now;
}

static unsigned session_bit(uint8_t session) {
    return session >= FIRST_SESSION && session < FIRST_SESSION + sizeof(descriptors) / DESCRIPTOR
           ? 1u << (session - FIRST_SESSION) : 0;
}

static c703_link_packet *pending(c703_link *p, unsigned offset) {
    return &p->tx[(p->tx_head + offset) % C703_LINK_WINDOW];
}

void c703_link_close(c703_link *p) {
    if (!p) return;
    memset(p, 0, sizeof(*p));
    p->state = C703_LINK_CLOSED;
}

static int stop(c703_link *p) {
    c703_link_close(p);
    return C703_LINK_STOPPED;
}

static int emit(c703_link *p, const uint8_t *bytes, size_t size) {
    return p->write(p->context, bytes, size) == 0 ? C703_OK : stop(p);
}

static int write_frame(c703_link *p, uint8_t flags, uint8_t sequence, uint8_t session,
                       const uint8_t *bytes, size_t size) {
    size_t total = HEADER + (size ? size + CHECKSUM : 0);
    uint8_t *out = p->output;
    out[0] = 0xff;
    out[1] = 0x5a;
    out[2] = (uint8_t)(total >> 8);
    out[3] = (uint8_t)total;
    out[4] = flags;
    out[5] = sequence;
    out[6] = p->rx_sequence;
    out[7] = session;
    out[8] = checksum(out, HEADER - CHECKSUM);
    if (size) {
        memcpy(out + HEADER, bytes, size);
        out[HEADER + size] = checksum(bytes, size);
    }
    if (flags & ACK) {
        p->received_since_ack = 0;
        p->ack_deadline = C703_LINK_NO_DEADLINE;
    }
    return emit(p, out, total);
}

static int send_ack(c703_link *p) {
    return write_frame(p, ACK, p->tx_sequence, 0, NULL, 0);
}

static int send_sync(c703_link *p) {
    uint8_t sync[SYNC_FIXED + sizeof(descriptors)] = {
        1, C703_LINK_WINDOW, C703_LINK_FRAME_MAX >> 8, C703_LINK_FRAME_MAX & 255,
        RETRY_MS >> 8, RETRY_MS & 255, ACK_MS >> 8, ACK_MS & 255,
        MAX_RETRIES, ACK_INTERVAL,
    };
    if (p->tunnel) memset(sync + 4, 0, 6);
    memcpy(sync + SYNC_FIXED, descriptors, sizeof(descriptors));
    return write_frame(p, SYN, p->tx_sequence, 0, sync, sizeof(sync));
}

int c703_link_init(c703_link *p, c703_link_write_fn write,
                   c703_link_data_fn data, void *context) {
    if (!p || !write || !data) return C703_INVALID;
    memset(p, 0, sizeof(*p));
    p->state = C703_LINK_IDLE;
    p->write = write;
    p->data = data;
    p->context = context;
    p->handshake_deadline = p->retry_deadline = p->ack_deadline = C703_LINK_NO_DEADLINE;
    p->frame_deadline = C703_LINK_NO_DEADLINE;
    p->tx_sequence = INITIAL_SEQUENCE;
    return C703_OK;
}

int c703_link_start(c703_link *p, uint64_t now) {
    if (!p || p->state != C703_LINK_IDLE || !p->write) return C703_INVALID;
    p->state = C703_LINK_DETECTING;
    p->handshake_deadline = arm(now, HANDSHAKE_MS);
    p->retry_deadline = arm(now, MARKER_RETRY_MS);
    return emit(p, marker, sizeof(marker));
}

int c703_link_start_tunnel(c703_link *p, uint64_t now) {
    int rc = c703_link_start(p, now);
    if (rc) return rc;
    p->tunnel = true;
    p->state = C703_LINK_NEGOTIATING;
    p->retry_deadline = arm(now, SYN_RETRY_MS);
    return send_sync(p);
}

static int handle_sync(c703_link *p, const uint8_t *bytes, size_t size, uint8_t sequence) {
    if (size < SYNC_FIXED || (size - SYNC_FIXED) % DESCRIPTOR || bytes[0] != 1 ||
        bytes[1] == 0 || get16(bytes + 2) <= HEADER + CHECKSUM) return C703_OK;
    if (p->peer_sync)
        return sequence == p->peer_sync_sequence ? send_ack(p) : C703_OK;

    unsigned sessions = 0;
    for (size_t i = SYNC_FIXED; i < size; i += DESCRIPTOR) {
        unsigned bit = session_bit(bytes[i]);
        if (!bit) continue;
        size_t row = (size_t)(bytes[i] - FIRST_SESSION) * DESCRIPTOR;
        if (bytes[i + 1] == descriptors[row + 1] && bytes[i + 2] > 0 && !(sessions & bit))
            sessions |= bit;
    }
    if (!(sessions & session_bit(C703_LINK_CONTROL_SESSION))) return stop(p);
    unsigned max_payload = (unsigned)get16(bytes + 2) - HEADER - CHECKSUM;
    p->peer_payload = (uint16_t)(max_payload < C703_LINK_PAYLOAD_MAX ? max_payload : C703_LINK_PAYLOAD_MAX);
    p->tx_window = (uint8_t)(bytes[1] < C703_LINK_WINDOW ? bytes[1] : C703_LINK_WINDOW);
    p->retry_ms = get16(bytes + 4);
    if (!p->retry_ms) p->retry_ms = RETRY_MS;
    p->retry_limit = bytes[8] < MAX_RETRIES ? bytes[8] : MAX_RETRIES;
    p->tx_reliable = !p->tunnel || bytes[8] != 0;
    p->rx_reliable = !p->tunnel || bytes[9] != 0;
    p->peer_sessions = (uint8_t)sessions;
    p->peer_sync = true;
    p->peer_sync_sequence = p->rx_sequence = sequence;
    return send_ack(p);
}

static void acknowledge(c703_link *p, uint8_t sequence) {
    if (!p->tx_count) return;
    uint8_t count = distance(sequence, (uint8_t)(pending(p, 0)->sequence - 1u));
    if (count > p->tx_count) return;
    while (count--) {
        memset(pending(p, 0), 0, sizeof(p->tx[0]));
        p->tx_head = (uint8_t)((p->tx_head + 1u) % C703_LINK_WINDOW);
        --p->tx_count;
    }
}

static int retransmit(c703_link *p, c703_link_packet *packet, uint64_t now) {
    if (packet->retries >= p->retry_limit) return stop(p);
    ++packet->retries;
    packet->deadline = arm(now, p->retry_ms);
    return write_frame(p, ACK, packet->sequence, packet->session, packet->bytes, packet->size);
}

static int handle_eak(c703_link *p, const uint8_t *bytes, size_t size, uint64_t now) {
    for (unsigned i = 0; i < p->tx_count; ++i) {
        c703_link_packet *packet = pending(p, i);
        if (memchr(bytes, packet->sequence, size) && retransmit(p, packet, now) != C703_OK)
            return C703_LINK_STOPPED;
    }
    return C703_OK;
}

static void deliver(c703_link *p, uint8_t sequence, uint8_t session,
                    const uint8_t *bytes, size_t size) {
    p->rx_sequence = sequence;
    if (p->peer_sessions & session_bit(session)) p->data(p->context, session, bytes, size);
    ++p->received_since_ack;
}

static int handle_data(c703_link *p, const uint8_t *bytes, size_t size,
                       uint8_t sequence, uint8_t session, uint64_t now) {
    uint8_t offset = distance(sequence, p->rx_sequence);
    if (!offset || offset > C703_LINK_WINDOW) return send_ack(p);
    if (offset > 1) {
        c703_link_packet *slot = &p->rx[sequence % C703_LINK_WINDOW];
        if (slot->size) return C703_OK;
        slot->size = (uint16_t)size;
        slot->sequence = sequence;
        slot->session = session;
        memcpy(slot->bytes, bytes, size);
        if (offset < C703_LINK_WINDOW) return C703_OK;
        uint8_t missing[C703_LINK_WINDOW - 1];
        size_t count = 0;
        for (unsigned i = 1; i < offset; ++i) {
            uint8_t expected = (uint8_t)(p->rx_sequence + i);
            if (!p->rx[expected % C703_LINK_WINDOW].size) missing[count++] = expected;
        }
        return write_frame(p, EAK, p->tx_sequence, 0, missing, count);
    }

    deliver(p, sequence, session, bytes, size);
    for (;;) {
        uint8_t expected = (uint8_t)(p->rx_sequence + 1u);
        c703_link_packet *slot = &p->rx[expected % C703_LINK_WINDOW];
        if (!slot->size || slot->sequence != expected) break;
        deliver(p, expected, slot->session, slot->bytes, slot->size);
        memset(slot, 0, sizeof(*slot));
    }
    if (!p->rx_reliable) return C703_OK;
    if (p->received_since_ack >= ACK_INTERVAL) return send_ack(p);
    if (p->ack_deadline == C703_LINK_NO_DEADLINE) p->ack_deadline = arm(now, ACK_MS);
    return C703_OK;
}

static int handle_frame(c703_link *p, size_t total, uint64_t now) {
    const uint8_t *frame = p->frame, *bytes = frame + HEADER;
    size_t size = total == HEADER ? 0 : total - HEADER - CHECKSUM;
    uint8_t flags = frame[4], sequence = frame[5], ack = frame[6], session = frame[7];
    if (total > HEADER && checksum(bytes, size + CHECKSUM)) return C703_OK;
    if (flags & RST) return stop(p);
    if (flags & SYN) {
        if (session != 0) return C703_OK;
        int status = handle_sync(p, bytes, size, sequence);
        if (status != C703_OK) return status;
    }
    if (flags & ACK) {
        if (p->state == C703_LINK_NEGOTIATING && p->peer_sync && ack == p->tx_sequence) {
            p->state = C703_LINK_READY;
            p->handshake_deadline = p->retry_deadline = C703_LINK_NO_DEADLINE;
        }
        if (p->state == C703_LINK_READY) acknowledge(p, ack);
    }
    if (p->state != C703_LINK_READY || !size) return C703_OK;
    if ((flags & EAK) && session == 0) return handle_eak(p, bytes, size, now);
    if (flags == ACK && session) return handle_data(p, bytes, size, sequence, session, now);
    return C703_OK;
}

int c703_link_feed(c703_link *p, const uint8_t *bytes, size_t size, uint64_t now) {
    if (!p || (!bytes && size) || p->state == C703_LINK_IDLE) return C703_INVALID;
    if (p->state == C703_LINK_CLOSED) return C703_LINK_STOPPED;
    if (due(p->handshake_deadline, now) || due(p->frame_deadline, now)) return stop(p);
    while (size) {
        if (p->state == C703_LINK_DETECTING) {
            uint8_t byte = *bytes++;
            --size;
            if (byte == marker[p->marker_used]) ++p->marker_used;
            else p->marker_used = byte == marker[0];
            if (p->marker_used == sizeof(marker)) {
                p->state = C703_LINK_NEGOTIATING;
                p->retry_deadline = arm(now, SYN_RETRY_MS);
                if (send_sync(p) != C703_OK) return C703_LINK_STOPPED;
            }
            continue;
        }

        if (p->frame_used < HEADER) {
            p->frame[p->frame_used++] = *bytes++;
            --size;
            while (p->frame_used && (p->frame[0] != 0xff ||
                   (p->frame_used >= 2 && p->frame[1] != 0x5a) ||
                   (p->frame_used == HEADER && (checksum(p->frame, HEADER) ||
                    get16(p->frame + 2) < HEADER || get16(p->frame + 2) > C703_LINK_FRAME_MAX)))) {
                --p->frame_used;
                memmove(p->frame, p->frame + 1, p->frame_used);
            }
            if (p->frame_used < HEADER) continue;
            p->frame_deadline = arm(now, FRAME_TIMEOUT_MS);
        }
        size_t total = get16(p->frame + 2);
        size_t count = total - p->frame_used;
        if (count > size) count = size;
        if (count) memcpy(p->frame + p->frame_used, bytes, count);
        p->frame_used += count;
        bytes += count;
        size -= count;
        if (p->frame_used == total) {
            p->frame_used = 0;
            p->frame_deadline = C703_LINK_NO_DEADLINE;
            int status = handle_frame(p, total, now);
            if (status != C703_OK) return status;
        }
    }
    return C703_OK;
}

uint64_t c703_link_deadline(const c703_link *p) {
    if (!p || p->state == C703_LINK_IDLE || p->state == C703_LINK_CLOSED)
        return C703_LINK_NO_DEADLINE;
    uint64_t next = p->handshake_deadline;
    if (p->retry_deadline < next) next = p->retry_deadline;
    if (p->ack_deadline < next) next = p->ack_deadline;
    if (p->frame_deadline < next) next = p->frame_deadline;
    for (unsigned i = 0; i < p->tx_count; ++i) {
        uint64_t deadline = p->tx[(p->tx_head + i) % C703_LINK_WINDOW].deadline;
        if (deadline < next) next = deadline;
    }
    return next;
}

int c703_link_tick(c703_link *p, uint64_t now) {
    if (!p || p->state == C703_LINK_IDLE) return C703_INVALID;
    if (p->state == C703_LINK_CLOSED) return C703_LINK_STOPPED;
    if (due(p->handshake_deadline, now) || due(p->frame_deadline, now)) return stop(p);
    if (due(p->retry_deadline, now)) {
        if (p->state == C703_LINK_DETECTING) {
            p->retry_deadline = arm(now, MARKER_RETRY_MS);
            return emit(p, marker, sizeof(marker));
        }
        p->retry_deadline = arm(now, SYN_RETRY_MS);
        return send_sync(p);
    }
    for (unsigned i = 0; i < p->tx_count; ++i) {
        c703_link_packet *packet = pending(p, i);
        if (due(packet->deadline, now) && retransmit(p, packet, now) != C703_OK)
            return C703_LINK_STOPPED;
    }
    return due(p->ack_deadline, now) ? send_ack(p) : C703_OK;
}

size_t c703_link_max_payload(const c703_link *p) {
    return p && p->state == C703_LINK_READY ? p->peer_payload : 0;
}

int c703_link_send(c703_link *p, uint8_t session, const uint8_t *bytes, size_t size, uint64_t now) {
    if (!p || !bytes || !size) return C703_INVALID;
    if (p->state == C703_LINK_CLOSED) return C703_LINK_STOPPED;
    if (p->state != C703_LINK_READY) return C703_LINK_NOT_READY;
    if (!(p->peer_sessions & session_bit(session)) || size > p->peer_payload) return C703_INVALID;
    if (p->tx_count >= p->tx_window) return C703_NO_SPACE;
    ++p->tx_sequence;
    if (!p->tx_reliable) return write_frame(p, ACK, p->tx_sequence, session, bytes, size);
    /* Even if a peer negotiates zero retransmissions it must still ACK
     * packets. Zero means a missed deadline closes instead of repeating. */
    c703_link_packet *packet = pending(p, p->tx_count++);
    packet->size = (uint16_t)size;
    packet->session = session;
    packet->sequence = p->tx_sequence;
    packet->deadline = arm(now, p->retry_ms);
    memcpy(packet->bytes, bytes, size);
    return write_frame(p, ACK, p->tx_sequence, session, bytes, size);
}
