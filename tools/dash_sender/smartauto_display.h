#ifndef SMARTAUTO_DISPLAY_H
#define SMARTAUTO_DISPLAY_H

#include "smartauto_buttons.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Host-owned, non-blocking transport for the approved dashboard Wi-Fi interface.
 * Call poll at least every 100 ms, serially with the SDK callbacks.
 * No background threads. On Windows the host initializes Winsock 2.2. */
typedef struct sa_display sa_display;
sa_display *sa_display_create(sa_model model, const char *local_ipv4, const char *phone_ipv4, uint16_t port);
/* For hosts that expose logical navigation IDs but no button names.
 * Increment layout when the SDK changes IDs or their physical meaning. */
sa_display *sa_display_create_controls(sa_model model, const char *local_ipv4, const char *phone_ipv4,
                                       uint16_t port, uint16_t layout, const uint16_t *codes, size_t count);
uint16_t sa_display_port(const sa_display *display);
int sa_display_poll(sa_display *display, uint32_t now_ms);
void sa_display_source(sa_display *display, sa_source_state state, uint32_t now_ms);
/* Use one input method per source. Number events across reconnects and focus changes.
 * For unclassified logical keys, send both edges with distinct increasing IDs.
 * Repeats and chords do not generate additional presses. Returns the delivery count. */
typedef enum { SA_RELEASED, SA_PRESSED } sa_edge;
int sa_display_edge(sa_display *display, sa_key key, sa_edge edge, uint32_t event_id, uint32_t now_ms);
int sa_display_press(sa_display *display, sa_key key, sa_press press, uint32_t event_id, uint32_t now_ms);
int sa_display_control_edge(sa_display *display, uint16_t code, sa_edge edge, uint32_t event_id, uint32_t now_ms);
int sa_display_control_press(sa_display *display, uint16_t code, sa_press press, uint32_t event_id, uint32_t now_ms);
void sa_display_destroy(sa_display *display);

#ifdef __cplusplus
}
#endif

#endif
