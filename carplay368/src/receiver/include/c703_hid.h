/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_HID_H
#define C703_HID_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define C703_HID_KNOB_UID "2a2a2a2b"
#define C703_HID_REPORT_SIZE 4u

enum c703_hid_action {
    C703_HID_NONE, C703_HID_SELECT, C703_HID_PREVIOUS, C703_HID_NEXT,
    C703_HID_BACK, C703_HID_HOME,
    C703_HID_UP, C703_HID_DOWN, C703_HID_LEFT, C703_HID_RIGHT,
    C703_HID_SIRI, /* Authenticated requestSiri command, not a knob report. */
    C703_HID_ACTION_COUNT
};

struct c703_hid_keys { uint8_t codes[C703_HID_ACTION_COUNT]; };

/* Legacy single-source profile validation retains its original 0x20 policy.
 * This is not the GT physical keymap: source and gesture matter. Real GT
 * long OK is MPF23 0x08; legacy 0x20 is long left (lab/gt_keymap.json). */
static inline bool c703_hid_keys_valid(const struct c703_hid_keys *keys) {
    if (!keys || keys->codes[C703_HID_NONE]) return false;
    bool mapped = false;
    for (size_t i = C703_HID_SELECT; i < C703_HID_ACTION_COUNT; ++i) {
        uint8_t code = keys->codes[i];
        if (!code) continue;
        if (code & 0x20u) return false;
        for (size_t j = C703_HID_SELECT; j < i; ++j)
            if (keys->codes[j] == code) return false;
        mapped = true;
    }
    return mapped;
}

const uint8_t *c703_hid_knob_descriptor(size_t *size);
bool c703_hid_report(enum c703_hid_action, uint8_t report[C703_HID_REPORT_SIZE]);
int c703_hid_build_command(const uint8_t report[C703_HID_REPORT_SIZE], uint8_t **out, size_t *size);
void c703_hid_free_command(uint8_t *);

#endif
