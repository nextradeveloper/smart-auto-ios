#ifndef SMARTAUTO_EASYCONN_H
#define SMARTAUTO_EASYCONN_H

#include "smartauto_buttons.h"

#ifdef __cplusplus
extern "C" {
#endif

/* For the display's projection application. The SDK owns the active PXC
 * connection, framing and acknowledgements. The callback must copy the JSON
 * before returning and return 1 only on acceptance. Serialize on the UI queue. */
typedef int (*sa_ec_send)(void *host, uint32_t command, const char *json, size_t length);

typedef struct {
    sa_ec_send send;
    void *host;
    sa_model model;
    uint32_t last_id;
    int has_id;
    int active;
} sa_ec_navigation;

/* Start one instance per projection session. Starts unfocused. Do not also
 * forward the same physical switches via the separate TCP transport. */
int sa_ec_open(sa_ec_navigation *session, sa_model model, sa_ec_send send, void *host);
void sa_ec_focus(sa_ec_navigation *session, int projection_owns_navigation);
/* The host supplies completed SHORT navigation clicks from its own controls,
 * with increasing event IDs (wrap permitted). No keyboard or device access. */
int sa_ec_click(sa_ec_navigation *session, sa_key key, sa_press press, uint32_t event_id);
void sa_ec_close(sa_ec_navigation *session);

#ifdef __cplusplus
}
#endif
#endif
