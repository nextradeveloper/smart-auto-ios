/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef HOTSPOT368_H
#define HOTSPOT368_H
#include <stdbool.h>
#include <stdint.h>

#define DASH_WIFI "wlan0"
#define DASH_IP "192.168.3.1"

struct hotspot {
    char ssid[33], passphrase[64];
    uint8_t bssid[6];
    unsigned channel;
};

/* The dash's own hotspot as it runs now. NULL, or what is missing. */
const char *hotspot_read(struct hotspot *);
/* For the log: devices on the hotspot, and those of them the dash has spoken to. */
void hotspot_devices(unsigned *joined, unsigned *reached);
bool mac_parse(const char *text, uint8_t address[6]);
void mac_format(char text[18], const uint8_t address[6]);

#endif
