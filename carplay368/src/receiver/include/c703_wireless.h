/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_WIRELESS_H
#define C703_WIRELESS_H

#include "c703_ap_peer.h"
#include "c703_discovery.h"
#include "c703_session.h"

enum { C703_WIRELESS_STOPPED = -25 };
struct c703_hci_bond;
typedef enum {
    C703_WIRELESS_BLUETOOTH, C703_WIRELESS_CONFIRM_NUMBER,
    C703_WIRELESS_WAIT_WIFI, C703_WIRELESS_CONTROL, C703_WIRELESS_WIFI_IAP2, C703_WIRELESS_ENDED,
    C703_WIRELESS_IAP2_READY, C703_WIRELESS_MFI_AUTHENTICATED
} c703_wireless_state;

typedef struct {
    const char *usb_path;
    uint16_t vendor, product;
    uint8_t bluetooth_peer[6];
    bool bluetooth_calls;       /* it is calling and waits for an answer: c703_hci_answer */
    const struct c703_hci_bond *bluetooth_bond;
    c703_ap_peer ap_peer;
    c703_accessory accessory;
    c703_wifi wifi;
    struct c703_session_config session;
    const char *dns_sd_library;
    const struct c703_discovery_client *dns_sd_client;
    uint16_t tcp_port;
    uint32_t setup_ms;          /* at most 180000 */
    /* Delivered on the session owner thread. WAIT_WIFI comes with 0, and again
     * with 1, 2, ... each time the phone is asked once more to start CarPlay.
     * confirmation returns 0 while
     * waiting for the user, a positive value to accept, and a negative value
     * to decline. It must return promptly and never auto-accept a number. */
    void (*status)(void *, c703_wireless_state, uint32_t number);
    int (*confirmation)(void *, uint32_t number);
    void *ui;
} c703_wireless_config;

/* Run one wireless attempt. The caller has already started the scoped
 * Bonjour responder, supplies authorized MFi and phone identities and owns
 * the active AP. A readable/closed stop_fd cancels the whole attempt. The
 * session and frame callbacks run on a worker, setup callbacks on the caller.
 * The caller must retain config and callback storage through return.
 * This component writes no configuration, logs or pairing data to disk. */
int c703_wireless_run(const c703_wireless_config *, int stop_fd);

/* Attach a connected Unix stream from a trusted local adapter. The adapter
 * must have established authenticated, encrypted RFCOMM to the selected
 * bluetooth_peer and may forward only that session. The caller owns the
 * descriptor; when the attempt starts, this function shuts down the stream
 * at handoff or on return. Live Wi-Fi admission and MFi checks still apply. */
int c703_wireless_run_rfcomm(const c703_wireless_config *, int stream_fd, int stop_fd);

/* Run over a verified, exclusive, raw and nonblocking H4 tty. The caller
 * supplies and owns the controller, restores its UART settings, and clears
 * controller state after return. Numeric Comparison remains user-confirmed. */
int c703_wireless_run_h4(const c703_wireless_config *, int tty_fd, int stop_fd);

#endif
