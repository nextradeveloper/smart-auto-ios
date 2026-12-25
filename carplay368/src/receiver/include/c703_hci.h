/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_HCI_H
#define C703_HCI_H

#include "c703_classic.h"
#include "c703_services.h"

#define C703_HCI_PDU_MAX (C703_L2CAP_MTU_MAX + 4u)
#define C703_HCI_QUEUE 20u

enum { C703_HCI_COMMAND = 1, C703_HCI_ACL = 2, C703_HCI_EVENT = 4 };
enum { C703_HCI_FAILED = -17, C703_HCI_TIMEOUT = -18, C703_HCI_DENIED = -19 };

typedef enum {
    C703_HCI_CLOSED, C703_HCI_INITIALIZING, C703_HCI_CONNECTING, C703_HCI_PAIRING,
    C703_HCI_ENCRYPTING, C703_HCI_VERIFYING, C703_HCI_SECURE, C703_HCI_DISCONNECTING
} c703_hci_state;

typedef int (*c703_hci_write_fn)(void *, uint8_t kind, const uint8_t *, size_t);

enum { C703_BT_LINK_KEY_SIZE = 16 };
struct c703_hci_bond {
    void *context;
    bool (*lookup)(void *, const uint8_t peer[6], uint8_t key[C703_BT_LINK_KEY_SIZE]);
    bool (*save)(void *, const uint8_t peer[6], const uint8_t key[C703_BT_LINK_KEY_SIZE]);
    /* The peer no longer has the stored key: its owner removed this device there. */
    void (*forget)(void *, const uint8_t peer[6]);
};

/* Exclusive controller, one user-selected BR/EDR peer. peer is in HCI byte
 * order. Frames use separate transport tags, no in-band H4 prefix. Transport
 * grants this object exclusive ownership from before Reset; inputs contain
 * complete HCI packets. The UI must display the Numeric Comparison value and
 * accept an actual user decision before calling confirm for new bonds.
 * Only an authenticated stored key for the selected peer can resume a bond.
 * A terminal failure requires the caller to close/reset the controller. If
 * connected is still set then, the phone was not told: hang up on handle first. */
typedef struct {
    c703_hci_state state;
    c703_hci_write_fn write;
    void *context;
    const c703_bootstrap *config;
    const struct c703_hci_bond *bond;
    c703_classic classic;
    uint64_t now, state_deadline, tx_deadline, rx_deadline;
    uint16_t command, handle, acl_mtu, acl_capacity, outstanding, transaction;
    uint32_t number;
    uint8_t peer[6], tx_head, tx_count;
    bool command_credit, confirm_pending, confirmed, ssp_complete, authenticated_key;
    bool resumed_bond, connected;
    bool called;                /* the phone calls the dash, see c703_hci_answer */
    uint64_t nudge;             /* when to do what the phone has not done by itself, 0: nothing */
    c703_services services;
    uint8_t pending_key[C703_BT_LINK_KEY_SIZE];
    uint16_t rx_used, rx_total, tx_offset;
    uint8_t rx[C703_HCI_PDU_MAX];
    struct {
        uint16_t size;
        uint8_t bytes[C703_HCI_PDU_MAX];
    } tx[C703_HCI_QUEUE];
} c703_hci;

int c703_hci_start(c703_hci *, const uint8_t peer[6], const c703_bootstrap *,
                   uint16_t transaction, c703_hci_write_fn write, void *, uint64_t now);
int c703_hci_start_bonded(c703_hci *, const uint8_t peer[6], const c703_bootstrap *,
                          uint16_t transaction, c703_hci_write_fn write, void *, uint64_t now,
                          const struct c703_hci_bond *);
/* The same for a phone that is calling: its connection request (event 0x04) has come and nothing was
 * answered yet. The controller keeps its state, so it is not reset here. The phone pairs, and may
 * ask first what the dash is. */
int c703_hci_answer(c703_hci *, const uint8_t peer[6], const c703_bootstrap *,
                    uint16_t transaction, c703_hci_write_fn write, void *, uint64_t now,
                    const struct c703_hci_bond *);
int c703_hci_feed(c703_hci *, uint8_t kind, const uint8_t *, size_t, uint64_t now);
int c703_hci_tick(c703_hci *, uint64_t now);
bool c703_hci_confirmation(const c703_hci *, uint32_t *number);
int c703_hci_confirm(c703_hci *, uint32_t displayed, bool accept, uint64_t now);
int c703_hci_disconnect(c703_hci *, uint64_t now);
uint64_t c703_hci_deadline(const c703_hci *);
void c703_hci_reset(c703_hci *);

#endif
