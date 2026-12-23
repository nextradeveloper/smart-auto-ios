/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_DECODE_H
#define C703_DECODE_H

#include "c703_screen.h"
#include "c703_view.h"

struct c703_decoder;

/* Software H.264, one owner thread, at most 1280x720. View storage belongs to
 * the host and must outlive the decoder. Do not call from the paint thread.
 * Constructing a new decoder supersedes an older generation of this view. */
struct c703_decoder *c703_decoder_new(struct c703_view *);
/* A sink may share the decoded frame with another process. Bytes are
 * borrowed. clear invalidates previously emitted frames (e.g. on a
 * configuration change or session close). All callbacks are serialized. */
typedef int (*c703_rgb32_sink)(void *, uint64_t now_ms, const void *, size_t,
                               int width, int height, int stride);
struct c703_decoder *c703_decoder_new_sink(c703_rgb32_sink, void (*clear)(void *), void *);
void c703_decoder_free(struct c703_decoder *);
/* Match c703_session_config.on_screen. Input is authenticated Annex B from
 * c703_screen except the configuration record, which is bounded separately.
 * On any terminal error, invalidate the view immediately. Reset on new config. */
int c703_decoder_input(void *, c703_screen_kind, bool idr, uint64_t sender_ns,
                        const uint8_t *, size_t);
uint64_t c703_decoder_frames(const struct c703_decoder *);

#endif
