/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_USB_HCI_H
#define C703_USB_HCI_H

#include "c703_usb_frames.h"

typedef struct c703_usb_hci c703_usb_hci;

/* Linux usbfs. Open an explicitly selected character device at
 * /dev/bus/usb/BBB/DDD and verify its VID:PID and active descriptors. No
 * enumeration, kernel driver detach, USB device reset or config selection.
 * Only dedicated standard USB Bluetooth controllers may be passed here. */
int c703_usb_hci_open(c703_usb_hci **, const char *path, uint16_t vendor, uint16_t product);
/* USB completions are signaled by POLLOUT. The owner calls dispatch on a
 * completion, then ticks the HCI state on its own monotonic deadlines. */
int c703_usb_hci_fd(const c703_usb_hci *);
int c703_usb_hci_dispatch(c703_usb_hci *, c703_hci *, uint64_t now);
int c703_usb_hci_write(void *, uint8_t kind, const uint8_t *, size_t);
/* End the HCI session before close when possible. Close resets only the
 * exclusively claimed controller if this transport has sent HCI commands. */
void c703_usb_hci_close(c703_usb_hci *);

#endif
