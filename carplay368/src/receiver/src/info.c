/* SPDX-License-Identifier: GPL-3.0-only */
#include "c703_info.h"
#include "c703_audio.h"
#include "c703_dashboard.h"
#include "c703_hid.h"
#include "c703_rtsp.h"

#include <plist/plist.h>
#include <stdio.h>
#include <string.h>

static bool text(const char *s, size_t max) {
    if (!s || !*s) return false;
    for (size_t i = 0; i <= max; ++i) {
        if (!s[i]) return true;
        if ((unsigned char)s[i] < 32 || s[i] == 127) return false;
    }
    return false;
}

static bool uuid(const char *s) {
    if (!text(s, 36) || strlen(s) != 36) return false;
    for (size_t i = 0; i < 36; ++i) {
        if (i == 8 || i == 13 || i == 18 || i == 23) {
            if (s[i] != '-') return false;
        } else if (!strchr("0123456789abcdefABCDEF", s[i])) return false;
    }
    return true;
}

static bool valid_display(const c703_display *d) {
    struct c703_rect r = d->content;
    return c703_dashboard_content_fits(r) && !(r.w & 1) && !(r.h & 1) &&
           d->width_mm && d->height_mm && d->width_mm <= 1000 && d->height_mm <= 1000 &&
           d->fps && d->fps <= 60 && uuid(d->uuid);
}

static plist_t screen_area(const c703_display *display) {
    plist_t area = plist_new_dict();
    plist_dict_set_item(area, "widthPixels", plist_new_uint((unsigned)display->content.w));
    plist_dict_set_item(area, "heightPixels", plist_new_uint((unsigned)display->content.h));
    plist_dict_set_item(area, "originXPixels", plist_new_uint(0));
    plist_dict_set_item(area, "originYPixels", plist_new_uint(0));
    return area;
}

static plist_t display_info(const c703_display *display, bool knob) {
    plist_t safe = screen_area(display), area = screen_area(display);
    plist_dict_set_item(safe, "drawUIOutsideSafeArea", plist_new_bool(0));
    plist_dict_set_item(area, "safeArea", safe);
    plist_t areas = plist_new_array();
    plist_array_append_item(areas, area);

    plist_t screen = plist_new_dict();
    plist_dict_set_item(screen, "uuid", plist_new_string(display->uuid));
    plist_dict_set_item(screen, "type", plist_new_uint(C703_RTSP_MAIN_SCREEN));
    plist_dict_set_item(screen, "widthPixels", plist_new_uint((unsigned)display->content.w));
    plist_dict_set_item(screen, "heightPixels", plist_new_uint((unsigned)display->content.h));
    plist_dict_set_item(screen, "widthPhysical", plist_new_uint(display->width_mm));
    plist_dict_set_item(screen, "heightPhysical", plist_new_uint(display->height_mm));
    plist_dict_set_item(screen, "maxFPS", plist_new_uint(display->fps));
    /* Match DiPlay's non-touch host declaration: knob feature and knob-primary
     * input are needed for the phone's focus UI, as well as the HID device. */
    plist_dict_set_item(screen, "features", plist_new_uint(knob ? 0x02u : 0u));
    if (knob) plist_dict_set_item(screen, "primaryInputDevice", plist_new_uint(3));
    plist_dict_set_item(screen, "viewAreas", areas);
    plist_dict_set_item(screen, "initialViewArea", plist_new_uint(0));
    plist_t displays = plist_new_array();
    plist_array_append_item(displays, screen);
    return displays;
}

static plist_t hid_devices(const c703_info *info) {
    plist_t devices = plist_new_array();
    if (!info->hid_knob) return devices;
    plist_t knob = plist_new_dict();
    size_t size;
    const uint8_t *descriptor = c703_hid_knob_descriptor(&size);
    plist_dict_set_item(knob, "hidProductID", plist_new_uint(1));
    plist_dict_set_item(knob, "hidVendorID", plist_new_uint(2));
    plist_dict_set_item(knob, "hidCountryCode", plist_new_uint(0));
    plist_dict_set_item(knob, "uuid", plist_new_string(C703_HID_KNOB_UID));
    plist_dict_set_item(knob, "name", plist_new_string("ZONTES dash keys"));
    plist_dict_set_item(knob, "displayUUID", plist_new_string(info->display.uuid));
    plist_dict_set_item(knob, "hidDescriptor", plist_new_data((const char *)descriptor, size));
    plist_array_append_item(devices, knob);
    return devices;
}

static plist_t mode_resource(unsigned id) {
    plist_t screen = plist_new_dict();
    plist_dict_set_item(screen, "resourceID", plist_new_uint(id));
    plist_dict_set_item(screen, "transferType", plist_new_uint(1));
    plist_dict_set_item(screen, "transferPriority", plist_new_uint(100));
    plist_dict_set_item(screen, "takeConstraint", plist_new_uint(100));
    plist_dict_set_item(screen, "borrowConstraint", plist_new_uint(100));
    plist_dict_set_item(screen, "unborrowConstraint", plist_new_uint(100));
    return screen;
}

static plist_t display_modes(bool audio) {
    plist_t resources = plist_new_array();
    plist_array_append_item(resources, mode_resource(1));
    if (audio) plist_array_append_item(resources, mode_resource(2));
    plist_t modes = plist_new_dict();
    plist_dict_set_item(modes, "resources", resources);
    plist_dict_set_item(modes, "appStates", plist_new_array());
    return modes;
}

static void add_audio(plist_t info, uint32_t format_mask) {
    plist_t formats = plist_new_array(), latencies = plist_new_array();
    plist_t format = plist_new_dict(), latency = plist_new_dict();
    plist_dict_set_item(format, "type", plist_new_uint(C703_AUDIO_MAIN));
    plist_dict_set_item(format, "audioType", plist_new_string("media"));
    plist_dict_set_item(format, "audioOutputFormats", plist_new_uint(format_mask));
    plist_dict_set_item(latency, "type", plist_new_uint(C703_AUDIO_MAIN));
    plist_dict_set_item(latency, "audioType", plist_new_string("media"));
    plist_dict_set_item(latency, "outputLatencyMicros", plist_new_uint(0));
    plist_array_append_item(formats, format);
    plist_array_append_item(latencies, latency);
    plist_dict_set_item(info, "audioFormats", formats);
    plist_dict_set_item(info, "audioLatencies", latencies);
}

int c703_info_build(const c703_info *info, const c703_accessory *accessory, uint8_t **out, size_t *size) {
    if (!out || !size) return C703_INVALID;
    *out = NULL;
    *size = 0;
    if (!info || !accessory || !text(info->device_id, 31) || !text(info->source_version, 31) ||
        !text(accessory->name, 63) || !text(accessory->model, 63) || !text(accessory->manufacturer, 63) ||
        !valid_display(&info->display) || (info->audio_formats & ~(uint32_t)C703_AUDIO_LPCM_FORMATS))
        return C703_INVALID;

    const uint8_t *bt = accessory->bluetooth_address;
    if ((bt[0] & 1u) || !(bt[0] | bt[1] | bt[2] | bt[3] | bt[4] | bt[5])) return C703_INVALID;
    char address[18];
    int n = snprintf(address, sizeof(address), "%02X:%02X:%02X:%02X:%02X:%02X",
                     (unsigned)bt[0], (unsigned)bt[1], (unsigned)bt[2],
                     (unsigned)bt[3], (unsigned)bt[4], (unsigned)bt[5]);
    if (n != 17) return C703_INVALID;
    plist_t bluetooth = plist_new_array();
    plist_array_append_item(bluetooth, plist_new_string(address));

    plist_t root = plist_new_dict();
    plist_dict_set_item(root, "deviceID", plist_new_string(info->device_id));
    plist_dict_set_item(root, "sourceVersion", plist_new_string(info->source_version));
    plist_dict_set_item(root, "name", plist_new_string(accessory->name));
    plist_dict_set_item(root, "model", plist_new_string(accessory->model));
    plist_dict_set_item(root, "manufacturer", plist_new_string(accessory->manufacturer));
    plist_dict_set_item(root, "bluetoothIDs", bluetooth);
    plist_dict_set_item(root, "features", plist_new_uint(info->features));
    plist_dict_set_item(root, "statusFlags", plist_new_uint(4));
    plist_dict_set_item(root, "rightHandDrive", plist_new_bool(info->right_hand_drive));
    plist_dict_set_item(root, "keepAliveLowPower", plist_new_bool(0));
    plist_dict_set_item(root, "keepAliveSendStatsAsBody", plist_new_bool(0));
    plist_dict_set_item(root, "modes", display_modes(info->audio_formats != 0));
    plist_dict_set_item(root, "displays", display_info(&info->display, info->hid_knob));
    plist_dict_set_item(root, "hidDevices", hid_devices(info));
    if (info->audio_formats) add_audio(root, info->audio_formats);

    char *bytes = NULL;
    uint32_t length = 0;
    int rc = plist_to_bin(root, &bytes, &length);
    plist_free(root);
    if (rc || !bytes || !length) {
        plist_mem_free(bytes);
        return C703_NO_SPACE;
    }
    *out = (uint8_t *)bytes;
    *size = length;
    return C703_OK;
}

void c703_info_free(uint8_t *bytes) {
    plist_mem_free(bytes);
}
