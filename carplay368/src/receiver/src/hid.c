/* SPDX-License-Identifier: GPL-3.0-only */
#include "c703_hid.h"
#include "c703_iap2.h"

#include <plist/plist.h>
#include <string.h>

const uint8_t *c703_hid_knob_descriptor(size_t *size) {
    /* DiPlay AirPlayHid.knobDescriptor: signed absolute X/Y for directions,
     * relative wheel for PREVIOUS/NEXT; each input report is four bytes. */
    static const uint8_t descriptor[] = {
        0x05, 0x01, 0x09, 0x08, 0xa1, 0x01,
        0x05, 0x09, 0x09, 0x01, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x01, 0x81, 0x02,
        0x05, 0x0c, 0x0a, 0x23, 0x02, 0x0a, 0x24, 0x02, 0x95, 0x02, 0x81, 0x02,
        0x95, 0x05, 0x81, 0x01,
        0x05, 0x01, 0x09, 0x01, 0xa1, 0x00,
        0x09, 0x30, 0x09, 0x31, 0x15, 0x81, 0x25, 0x7f, 0x75, 0x08, 0x95, 0x02, 0x81, 0x02, 0xc0,
        0x09, 0x38, 0x15, 0x81, 0x25, 0x7f, 0x75, 0x08, 0x95, 0x01, 0x81, 0x06, 0xc0,
    };
    if (size) *size = sizeof(descriptor);
    return descriptor;
}

bool c703_hid_report(enum c703_hid_action action, uint8_t report[C703_HID_REPORT_SIZE]) {
    /* Siri uses requestSiri on the authenticated event channel. */
    if (!report || (unsigned)action >= C703_HID_SIRI) return false;
    static const uint8_t reports[][C703_HID_REPORT_SIZE] = {
        [C703_HID_NONE] = {0, 0, 0, 0},
        [C703_HID_SELECT] = {1, 0, 0, 0},
        [C703_HID_PREVIOUS] = {0, 0, 0, 0xff},
        [C703_HID_NEXT] = {0, 0, 0, 1},
        [C703_HID_BACK] = {4, 0, 0, 0},
        [C703_HID_HOME] = {2, 0, 0, 0},
        [C703_HID_UP] = {0, 0, 0x81, 0},
        [C703_HID_DOWN] = {0, 0, 0x7f, 0},
        [C703_HID_LEFT] = {0, 0x81, 0, 0},
        [C703_HID_RIGHT] = {0, 0x7f, 0, 0},
    };
    memcpy(report, reports[action], C703_HID_REPORT_SIZE);
    return true;
}

int c703_hid_build_command(const uint8_t report[C703_HID_REPORT_SIZE], uint8_t **out, size_t *size) {
    if (!out || !size) return C703_INVALID;
    *out = NULL;
    *size = 0;
    if (!report) return C703_INVALID;
    plist_t root = plist_new_dict();
    plist_dict_set_item(root, "type", plist_new_string("hidSendReport"));
    plist_dict_set_item(root, "uuid", plist_new_string(C703_HID_KNOB_UID));
    plist_dict_set_item(root, "hidReport", plist_new_data((const char *)report, C703_HID_REPORT_SIZE));
    char *bytes = NULL;
    uint32_t length = 0;
    int result = plist_to_bin(root, &bytes, &length);
    plist_free(root);
    if (result || !bytes || !length) {
        plist_mem_free(bytes);
        return C703_NO_SPACE;
    }
    *out = (uint8_t *)bytes;
    *size = length;
    return C703_OK;
}

void c703_hid_free_command(uint8_t *bytes) { plist_mem_free(bytes); }
