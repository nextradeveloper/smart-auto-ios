#ifndef SMARTAUTO_BUTTONS_H
#define SMARTAUTO_BUTTONS_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* A host creates a session for each approved display-to-phone stream. Call on one queue.
 * The host supplies semantic button events and the stream. No hardware access is needed here. */
typedef enum {
    SA_368G, SA_368G_ETC_2026, SA_368D, SA_368K, SA_368E_ETC, SA_703F,
    SA_350D, SA_350E, SA_150X, SA_MODEL_COUNT
} sa_model;

typedef enum { SA_MOD, SA_SET, SA_OK, SA_UP, SA_DOWN, SA_LEFT, SA_RIGHT, SA_KEY_COUNT } sa_key;
typedef enum { SA_SHORT, SA_LONG } sa_press;
typedef enum { SA_WAITING, SA_READY, SA_UNSUPPORTED } sa_source_state;

int sa_buttons_accepts_key(sa_model model, sa_key key);

/* Return 1 only after accepting the complete record. Copy the bytes before returning. */
typedef int (*sa_write_record)(void *context, const char *bytes, size_t count);

typedef struct {
    sa_write_record write;
    void *context;
    sa_model model;
    sa_source_state state;
    uint32_t last_record_ms;
    uint32_t last_id;
    int has_id;
    uint16_t controls[SA_KEY_COUNT]; /* zero for the named-key protocol */
} sa_buttons;

int sa_buttons_open(sa_buttons *s, sa_model model, sa_write_record write, void *context, uint32_t now_ms);
/* Only the phone assigns actions. Supply a nonzero revision and distinct, stable,
 * non-personal navigation IDs. D/K require two, the ETC joystick requires five. */
int sa_buttons_valid_controls(sa_model model, uint16_t layout, const uint16_t *codes, size_t count);
int sa_buttons_open_controls(sa_buttons *s, sa_model model, sa_write_record write, void *context,
                             uint32_t now_ms, uint16_t layout, const uint16_t *codes, size_t count);
/* Report READY only after the host has attached its button callback and CarPlay owns input.
 * Report WAITING when the vehicle menu takes focus or the source disconnects. */
int sa_buttons_state(sa_buttons *s, sa_source_state state, uint32_t now_ms);
/* One classified event for each completed gesture. The host numbers them in increasing order. */
int sa_buttons_press(sa_buttons *s, sa_key key, sa_press press, uint32_t event_id, uint32_t now_ms);
int sa_buttons_tick(sa_buttons *s, uint32_t now_ms);
void sa_buttons_close(sa_buttons *s);

#ifdef __cplusplus
}
#endif

#endif
