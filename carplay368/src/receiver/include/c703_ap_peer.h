/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_AP_PEER_H
#define C703_AP_PEER_H

#include <netinet/in.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

typedef struct {
    const char *interface_name;
    const char *hostapd_socket;
} c703_ap_peer;

/* Accept an associated, authorized station on the instrument interface;
 * no provisioned phone MAC or IP is required. hostapd_socket is the trusted
 * local control socket. Pair Verify still authenticates the control session. */
bool c703_ap_peer_matches(void *context, struct in_addr candidate);

bool c703_ap_arp_station(FILE *, const char *interface_name, struct in_addr candidate,
                         uint8_t station[6]);
bool c703_ap_sta_authorized(const char *reply, const uint8_t station[6]);

#endif
