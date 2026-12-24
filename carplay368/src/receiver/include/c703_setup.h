/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_SETUP_H
#define C703_SETUP_H
#include "c703_airplay.h"

enum { C703_SETUP_MAX = 512, C703_SETUP_REQUEST_MAX = 4096 };  /* our answers; the phone's requests */
struct c703_setup;

/* Only create an enrollment during user-approved pairing, for the same
 * authorized peer as the current iAP2 bootstrap. The owner imposes a short
 * deadline/rate limit. The PIN is supplied by that authorized flow; this
 * module has no default. On failure destroy and re-authorize a fresh attempt.
 * One owner, no reentry, non-overlapping in/out buffers. */
struct c703_setup *c703_setup_new(const char *pin);
int c703_setup_step(struct c703_setup *, const uint8_t *, size_t,
                     const uint8_t *receiver_id, size_t id_length,
                     const uint8_t signing_key[C703_AP_SIGN_SECRET],
                     uint8_t *reply, size_t capacity, size_t *written);

/* Call after the step that answered M5, before the answer is sent: a phone
 * that has it takes the two for paired. No network/file writes in this module.
 * The callback is borrowed and the enrollment is consumed once. */
typedef bool (*c703_setup_commit_fn)(void *, const uint8_t *, size_t, const uint8_t[32]);
int c703_setup_commit(struct c703_setup *, c703_setup_commit_fn, void *);
void c703_setup_free(struct c703_setup *);

#endif
