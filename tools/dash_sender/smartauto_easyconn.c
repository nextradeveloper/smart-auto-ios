#include "smartauto_easyconn.h"
#include <stdio.h>

/* ECP_C2P_SEND_BTN_EVENT_TO_PHONE, MultifunctionKey on the phone. These are
 * logical EasyConn navigation codes, never raw vehicle or firmware values. */
static const uint16_t navigation[SA_KEY_COUNT] = {
    [SA_MOD] = 4208, [SA_SET] = 4359, [SA_OK] = 4359,
    [SA_UP] = 4357, [SA_DOWN] = 4358, [SA_LEFT] = 4355, [SA_RIGHT] = 4356
};

void sa_ec_close(sa_ec_navigation *session) {
    if (session) *session = (sa_ec_navigation){0};
}

int sa_ec_open(sa_ec_navigation *session, sa_model model, sa_ec_send send, void *host) {
    sa_ec_close(session);
    if (!session || !send || (unsigned)model >= SA_MODEL_COUNT) return 0;
    session->model = model;
    session->send = send;
    session->host = host;
    return 1;
}

void sa_ec_focus(sa_ec_navigation *session, int projection_owns_navigation) {
    if (session) session->active = session->send && projection_owns_navigation == 1;
}

int sa_ec_click(sa_ec_navigation *session, sa_key key, sa_press press, uint32_t event_id) {
    if (!session || !session->send || !sa_buttons_accepts_key(session->model, key)) return 0;
    if (session->has_id && (event_id == session->last_id ||
        event_id - session->last_id >= 0x80000000u)) return 0;
    /* Consume events even when the dashboard menu owns focus. A late repeat
     * of the key that dismissed that menu must not activate CarPlay. */
    session->last_id = event_id;
    session->has_id = 1;
    if (!session->active || press != SA_SHORT || !navigation[key]) return 0;
    char json[40];
    int n = snprintf(json, sizeof json, "{\"code\":%u,\"type\":2}", (unsigned)navigation[key]);
    if (n <= 0 || (size_t)n >= sizeof json ||
        session->send(session->host, 0x10350u, json, (size_t)n) != 1) {
        sa_ec_close(session);
        return 0;
    }
    return 1;
}
