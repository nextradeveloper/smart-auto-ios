/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_GT_PAIR_H
#define C703_GT_PAIR_H

#include "c703_airplay.h"
#include "c703_hci.h"

/* Serialized as bytes so the protected record is independent of alignment. */
struct c703_gt_pair_record {
    uint8_t version[8], binding[32], receiver_id[16], seed[32];
    uint8_t airplay_size, airplay_id[C703_AP_ID_MAX], airplay_key[C703_AP_KEY];
    uint8_t have_bond, bond[C703_BT_LINK_KEY_SIZE], digest[32];
};

struct c703_gt_pair {
    int dir, lock;
    uint8_t peer[6];
    char receiver_id[33];
    uint8_t signing_key[C703_AP_SIGN_SECRET];
    struct c703_gt_pair_record record;
};

/* An omitted directory keeps the identity in memory for this process only.
 * A persistent directory must be owned by the caller and private. A different
 * accessory/peer identity requires explicit removal or a different directory. */
bool c703_gt_pair_open(struct c703_gt_pair *, const char *directory, const uint8_t peer[6],
                      const uint8_t local_bt[6], const uint8_t *certificate, size_t certificate_size);
void c703_gt_pair_close(struct c703_gt_pair *);
bool c703_gt_air_lookup(void *, const uint8_t *, size_t, uint8_t key[C703_AP_KEY]);
bool c703_gt_air_save(void *, const uint8_t *, size_t, const uint8_t key[C703_AP_KEY]);
bool c703_gt_bt_lookup(void *, const uint8_t peer[6], uint8_t key[C703_BT_LINK_KEY_SIZE]);
bool c703_gt_bt_save(void *, const uint8_t peer[6], const uint8_t key[C703_BT_LINK_KEY_SIZE]);
void c703_gt_bt_forget(void *, const uint8_t peer[6]);

#endif
