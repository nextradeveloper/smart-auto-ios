/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_USB_FRAMES_H
#define C703_USB_FRAMES_H

#include "c703_hci.h"

enum {
    C703_USB_IO = -20, C703_USB_UNSUPPORTED = -21, C703_USB_BUSY = -22,
    C703_USB_GONE = -23
};

typedef struct {
    uint8_t interface, command_request_type, event_in, acl_in, acl_out;
    uint16_t event_packet, acl_packet;
} c703_usb_endpoints;

/* Select one Bluetooth HCI Legacy Mode interface in the active configuration.
 * Descriptors contain the device descriptor and all USB configurations. */
int c703_usb_endpoints_parse(c703_usb_endpoints *, const uint8_t *, size_t,
                            uint16_t vendor, uint16_t product, uint8_t active_config);

typedef struct {
    size_t used, total;
    uint8_t bytes[C703_HCI_PDU_MAX + 4u];
} c703_usb_frames;

/* One zero-initialized accumulator for each IN endpoint. The callback
 * borrows packet storage and must not reenter the accumulator. */
int c703_usb_frames_feed(c703_usb_frames *, uint8_t kind, const uint8_t *, size_t,
                        c703_hci_write_fn receive, void *context);

#endif
