/* SPDX-License-Identifier: GPL-3.0-only */
#define _POSIX_C_SOURCE 200809L
#include "c703_usb_hci.h"
#include <errno.h>
#include <fcntl.h>
#include <linux/usbdevice_fs.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <unistd.h>

enum { USB_MAJOR = 189, IO_MS = 150, DESCRIPTOR_MAX = 8192, DRAIN_LIMIT = 16 };

struct input {
    c703_usb_frames frames;
    struct usbdevfs_urb *urb;
    uint8_t data[1024];
};

struct c703_usb_hci {
    int fd;
    c703_usb_endpoints endpoints;
    struct input event, acl;
    bool used;
};

static bool usb_path(const char *path) {
    static const char base[] = "/dev/bus/usb/";
    if (!path || strncmp(path, base, sizeof(base) - 1u)) return false;
    const char *p = path + sizeof(base) - 1u;
    for (unsigned at = 0; at < 7; ++at) {
        if (at == 3) {
            if (p[at] != '/') return false;
        } else if (p[at] < '0' || p[at] > '9') return false;
    }
    return p[7] == 0;
}

static int error_code(void) {
    if (errno == ENOENT || errno == ENODEV || errno == ESHUTDOWN) return C703_USB_GONE;
    if (errno == EBUSY) return C703_USB_BUSY;
    return C703_USB_IO;
}

static int usb_ioctl(int fd, unsigned long request, void *data) {
#if defined(__GLIBC__)
    return ioctl(fd, request, data);
#else
    return ioctl(fd, (int)request, data);
#endif
}

static int control(int fd, uint8_t type, uint8_t request, uint16_t index, const void *p, uint16_t n) {
    struct usbdevfs_ctrltransfer request_data = {
        .bRequestType = type, .bRequest = request, .wIndex = index,
        .wLength = n, .timeout = IO_MS, .data = (void *)p,
    };
    int rc = usb_ioctl(fd, USBDEVFS_CONTROL, &request_data);
    if (rc < 0) return error_code();
    return rc == n ? 0 : C703_USB_IO;
}

static int own_interface(c703_usb_hci *usb) {
    unsigned index = usb->endpoints.interface;
    struct usbdevfs_getdriver probe = {.interface = index};
    if (usb_ioctl(usb->fd, USBDEVFS_GETDRIVER, &probe) == 0) return C703_USB_BUSY;
    if (errno != ENODATA) return error_code();
    if (usb_ioctl(usb->fd, USBDEVFS_CLAIMINTERFACE, &index) < 0) return error_code();
    struct usbdevfs_setinterface alt = {.interface = index, .altsetting = 0};
    return usb_ioctl(usb->fd, USBDEVFS_SETINTERFACE, &alt) < 0 ? error_code() : 0;
}

static int submit(c703_usb_hci *usb, struct input *in, uint8_t type, uint8_t endpoint, uint16_t packet_size) {
    in->urb = calloc(1, sizeof(*in->urb));
    if (!in->urb) return C703_NO_SPACE;
    in->urb->type = type;
    in->urb->endpoint = endpoint;
    in->urb->buffer = in->data;
    /* One packet per read so a full endpoint packet need not wait for a ZLP. */
    in->urb->buffer_length = packet_size;
    return usb_ioctl(usb->fd, USBDEVFS_SUBMITURB, in->urb) < 0 ? error_code() : 0;
}

int c703_usb_hci_open(c703_usb_hci **out, const char *path, uint16_t vendor, uint16_t product) {
    if (!out || !usb_path(path) || !vendor || !product) return C703_INVALID;
    *out = NULL;
    int fd = open(path, O_RDWR | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) return error_code();
    struct stat statbuf;
    if (fstat(fd, &statbuf) || !S_ISCHR(statbuf.st_mode) || major(statbuf.st_rdev) != USB_MAJOR) {
        close(fd);
        return C703_USB_UNSUPPORTED;
    }

    c703_usb_hci *usb = calloc(1, sizeof(*usb));
    if (!usb) { close(fd); return C703_NO_SPACE; }
    usb->fd = fd;
    uint8_t descriptors[DESCRIPTOR_MAX + 1u], active = 0;
    ssize_t n = read(fd, descriptors, sizeof(descriptors));
    int rc = n < 0 ? error_code() : 0;
    if (!rc && (n < 18 || n > DESCRIPTOR_MAX)) rc = C703_USB_UNSUPPORTED;
    if (!rc) rc = control(fd, 0x80, 8, 0, &active, 1); /* GET_CONFIGURATION */
    if (!rc && !active) rc = C703_USB_UNSUPPORTED;
    if (!rc) rc = c703_usb_endpoints_parse(&usb->endpoints, descriptors, (size_t)n,
                                           vendor, product, active);
    if (!rc) rc = own_interface(usb);
    if (!rc) rc = submit(usb, &usb->event, USBDEVFS_URB_TYPE_INTERRUPT, usb->endpoints.event_in,
                         usb->endpoints.event_packet);
    if (!rc) rc = submit(usb, &usb->acl, USBDEVFS_URB_TYPE_BULK, usb->endpoints.acl_in,
                         usb->endpoints.acl_packet);
    if (rc) {
        c703_usb_hci_close(usb);
        return rc;
    }
    *out = usb;
    return 0;
}

int c703_usb_hci_fd(const c703_usb_hci *usb) {
    return usb ? usb->fd : -1;
}

static int command(c703_usb_hci *usb, const uint8_t *p, uint16_t n) {
    uint16_t index = usb->endpoints.command_request_type == 0x21 ? usb->endpoints.interface : 0;
    return control(usb->fd, usb->endpoints.command_request_type, 0, index, p, n);
}

int c703_usb_hci_write(void *context, uint8_t kind, const uint8_t *p, size_t n) {
    c703_usb_hci *usb = context;
    if (!usb || !p) return C703_INVALID;
    if (kind == C703_HCI_COMMAND) {
        if (n < 3 || p[2] != n - 3u) return C703_INVALID;
        usb->used = true;
        return command(usb, p, (uint16_t)n);
    }
    if (kind != C703_HCI_ACL || !usb->used || n < 4 || n > C703_HCI_PDU_MAX + 4u ||
        (size_t)(p[2] | ((unsigned)p[3] << 8)) != n - 4u) return C703_INVALID;
    struct usbdevfs_bulktransfer bulk = {
        .ep = usb->endpoints.acl_out, .len = (unsigned)n, .timeout = IO_MS, .data = (void *)p,
    };
    int rc = usb_ioctl(usb->fd, USBDEVFS_BULK, &bulk);
    if (rc < 0) return error_code();
    return (size_t)rc == n ? 0 : C703_USB_IO;
}

struct delivery {
    c703_hci *hci;
    uint64_t now;
};

static int deliver(void *context, uint8_t kind, const uint8_t *p, size_t n) {
    const struct delivery *d = context;
    if (d->hci->state == C703_HCI_CLOSED) return 0;
    return c703_hci_feed(d->hci, kind, p, n, d->now);
}

static int drain(c703_usb_hci *usb, c703_hci *hci, uint64_t now) {
    struct delivery ready = {hci, now};
    for (unsigned i = 0; i < DRAIN_LIMIT && hci->state != C703_HCI_CLOSED; ++i) {
        struct usbdevfs_urb *urb = NULL;
        if (usb_ioctl(usb->fd, USBDEVFS_REAPURBNDELAY, &urb) < 0) {
            if (errno == EAGAIN || errno == EINTR) return 0;
            return error_code();
        }
        struct input *in = NULL;
        uint8_t kind;
        if (urb == usb->event.urb) {
            in = &usb->event;
            kind = C703_HCI_EVENT;
        } else if (urb == usb->acl.urb) {
            in = &usb->acl;
            kind = C703_HCI_ACL;
        } else return C703_USB_IO;
        if (urb->status)
            return urb->status == -ENODEV || urb->status == -ESHUTDOWN ? C703_USB_GONE : C703_USB_IO;
        if (urb->actual_length < 0 || (size_t)urb->actual_length > sizeof(in->data)) return C703_USB_IO;
        int rc = c703_usb_frames_feed(&in->frames, kind, in->data, (size_t)urb->actual_length,
                                      deliver, &ready);
        if (rc) return rc;
        if (hci->state == C703_HCI_CLOSED) return 0;
        if (usb_ioctl(usb->fd, USBDEVFS_SUBMITURB, urb) < 0) return error_code();
    }
    return 0;
}

int c703_usb_hci_dispatch(c703_usb_hci *usb, c703_hci *hci, uint64_t now) {
    if (!usb || !hci) return C703_INVALID;
    int rc = drain(usb, hci, now);
    if (rc) c703_hci_reset(hci);
    return rc;
}

void c703_usb_hci_close(c703_usb_hci *usb) {
    if (!usb) return;
    if (usb->used) {
        static const uint8_t reset[] = {3, 0x0c, 0};
        (void)command(usb, reset, sizeof(reset));
    }
    /* Closing usbfs synchronously kills pending URBs and releases the claim. */
    close(usb->fd);
    free(usb->acl.urb);
    free(usb->event.urb);
    free(usb);
}
