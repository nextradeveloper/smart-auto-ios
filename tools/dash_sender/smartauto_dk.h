#ifndef SMARTAUTO_DK_H
#define SMARTAUTO_DK_H

#include "smartauto_easyconn.h"

#ifdef __cplusplus
extern "C" {
#endif

/* MOD(E)/SET adapter for SA_368G (V1 only), SA_368D and SA_368K.
 * For an authorized projection host that supplies navigation down/up events.
 * One instance per projection session, serialized on the host's event queue.
 * The model, both logical button IDs and hold threshold come from the host.
 * This adapter never opens a device, modifies the display or consumes an input. */
typedef struct {
    sa_ec_navigation projection;
    uint32_t mode_id, set_id, hold_ms;
    uint32_t last_seq, down_ms;
    unsigned held;
    int seen, armed;
} sa_dk;

typedef enum { SA_DK_DOWN, SA_DK_UP, SA_DK_CANCEL } sa_dk_edge;

int sa_dk_open(sa_dk *s, sa_model model, uint32_t mode_id, uint32_t set_id,
               uint32_t hold_ms, sa_ec_send send, void *host);
/* Start unfocused. On menu entry, projection pause or loss of input, call with 0.
 * On return pass 1 only when the host has navigation focus and keys are released. */
void sa_dk_focus(sa_dk *s, int owns_navigation);
/* Increasing sequence per event (redelivery keeps the same ID), monotonic ms.
 * Returns 1 for a delivered short click, 0 if ignored, -1 if the session is closed.
 * Unregister the host callbacks before closing or replacing this session. */
int sa_dk_event(sa_dk *s, uint32_t navigation_id, sa_dk_edge edge,
                uint32_t seq, uint32_t now_ms);
void sa_dk_close(sa_dk *s);

#ifdef __cplusplus
}
#endif
#endif
