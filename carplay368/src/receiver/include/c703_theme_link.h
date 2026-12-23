/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_THEME_LINK_H
#define C703_THEME_LINK_H

#include "c703_hid.h"
#include "c703_theme.h"

/* UI owns the theme and reads frames. The peer accepts one local request
 * and owns the matching write/cancel descriptors for exactly that entry. */
struct c703_theme_link {
    struct c703_theme theme;
    struct c703_rect content;
    struct c703_hid_keys keys;
    uint32_t last_key;
    int connection;
    bool active, ready, presented, input_owned;
};

int c703_theme_link_enter(struct c703_theme_link *, const char *socket_path);
void c703_theme_link_leave(struct c703_theme_link *);
bool c703_theme_link_paint(struct c703_theme_link *, const struct c703_qt_view *, void *painter,
                         uint64_t now_ms);
/* Like paint, with a tighter OEM-approved region. A negotiated rectangle
 * outside these bounds closes the link without drawing or acknowledging it. */
bool c703_theme_link_paint_within(struct c703_theme_link *, const struct c703_qt_view *, void *painter,
                                 uint64_t now_ms, struct c703_rect allowed);
/* Consume peer state without drawing while the native UI owns the display. */
bool c703_theme_link_poll(struct c703_theme_link *, struct c703_rect allowed);
/* Track raw keys while waiting. Send new mapped presses only when a frame
 * was drawn. An unavailable/full link never blocks the UI. */
void c703_theme_link_key(struct c703_theme_link *, uint32_t key, bool frame_visible);
/* Separate input ownership from the video connection. The caller first
 * acquires the actual OEM input route before announcing take=true.
 * take=false discards pending receiver HID without closing the theme. */
int c703_theme_link_control(struct c703_theme_link *, bool take);
/* Normalized actions do not depend on the historical raw-byte mapping. */
int c703_theme_link_action(struct c703_theme_link *, enum c703_hid_action);
/* Explicitly end the CarPlay page/session. Input release uses control(false)
 * instead; long OK in the five-key controller must never call this. */
int c703_theme_link_exit(struct c703_theme_link *);

/* The caller uses a private local directory and removes its socket path
 * on exit. Each connection carries display geometry, descriptors and one
 * first-paint receipt tied to that theme entry. */
int c703_theme_listen(const char *socket_path);
int c703_theme_accept(int listener, struct c703_rect, int *frame_writer, int *stop_reader);
int c703_theme_accept_hid(int listener, struct c703_rect, const struct c703_hid_keys *,
                          int *frame_writer, int *stop_reader);
/* Nonblocking on the accepted connection. Returns 1 for a first-paint
 * receipt, 2 for a mapped key notice (action set), 3 for the local exit
 * notice, 4 for input acquired, 5 for input released, 0 if none is
 * available, or -1 for disconnect or invalid data. */
int c703_theme_receive_presented(int connection);
/* Like receive_presented, returning 2 with action set for a mapped press. */
int c703_theme_receive_notice(int connection, enum c703_hid_action *action);

#endif
