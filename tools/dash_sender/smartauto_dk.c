#include "smartauto_dk.h"

void sa_dk_close(sa_dk *s) {
    if (s) *s = (sa_dk){0};
}

int sa_dk_open(sa_dk *s, sa_model model, uint32_t mode_id, uint32_t set_id,
               uint32_t hold_ms, sa_ec_send send, void *host) {
    sa_dk_close(s);
    if (!s || (model != SA_368G && model != SA_368D && model != SA_368K) ||
        !mode_id || !set_id || mode_id == set_id || !hold_ms || hold_ms > 10000 ||
        !sa_ec_open(&s->projection, model, send, host)) return 0;
    s->mode_id = mode_id;
    s->set_id = set_id;
    s->hold_ms = hold_ms;
    return 1;
}

void sa_dk_focus(sa_dk *s, int owns_navigation) {
    if (!s) return;
    sa_ec_focus(&s->projection, owns_navigation);
    if (!s->projection.active) {
        s->held = 0;
        s->armed = 0;
    }
}

int sa_dk_event(sa_dk *s, uint32_t navigation_id, sa_dk_edge edge,
                uint32_t seq, uint32_t now_ms) {
    if (!s || !s->projection.send) return -1;
    unsigned bit = navigation_id == s->mode_id ? 1u : navigation_id == s->set_id ? 2u : 0u;
    if (!bit) return 0;
    if (s->seen && (seq == s->last_seq || seq - s->last_seq >= 0x80000000u)) return 0;
    s->last_seq = seq;
    s->seen = 1;
    if (!s->projection.active) return 0;
    if (edge == SA_DK_DOWN) {
        if (s->held & bit) return 0; /* auto-repeat must not reset the hold timer */
        s->armed = !s->held; /* a chord cancels both buttons */
        s->held |= bit;
        s->down_ms = now_ms;
        return 0;
    }
    if (!(s->held & bit)) return 0;
    int click = s->armed && edge == SA_DK_UP && s->held == bit;
    s->armed = 0;
    s->held &= ~bit;
    uint32_t duration = now_ms - s->down_ms;
    if (!click || !duration || duration >= s->hold_ms) return 0;
    if (sa_ec_click(&s->projection, bit == 1u ? SA_MOD : SA_SET, SA_SHORT, seq)) return 1;
    if (s->projection.send) return 0;
    sa_dk_close(s);
    return -1;
}
