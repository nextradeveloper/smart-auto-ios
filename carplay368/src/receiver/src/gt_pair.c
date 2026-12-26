/* SPDX-License-Identifier: GPL-3.0-only */
#define _GNU_SOURCE
#include "c703_gt_pair.h"

#include <errno.h>
#include <fcntl.h>
#include <sodium.h>
#include <stdio.h>
#include <string.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

static const uint8_t version[8] = {'7','0','3','T','P','A','I',1};
static const char state_name[] = "pair-state";
static const char temp_name[] = ".pair-state.new";

static bool correct_file(int fd, bool directory) {
    struct stat st;
    return !fstat(fd, &st) && st.st_uid == geteuid() && !(st.st_mode & 077) &&
        (directory ? S_ISDIR(st.st_mode) : S_ISREG(st.st_mode) && st.st_nlink == 1);
}

static bool transfer_all(int fd, void *bytes, size_t size, bool output) {
    uint8_t *at = bytes;
    while (size) {
        ssize_t n = output ? write(fd, at, size) : read(fd, at, size);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return false;
        at += (size_t)n;
        size -= (size_t)n;
    }
    return true;
}

static void digest(const struct c703_gt_pair_record *record, uint8_t out[32]) {
    crypto_hash_sha256(out, (const uint8_t *)record, offsetof(struct c703_gt_pair_record, digest));
}

static bool commit(struct c703_gt_pair *pair, struct c703_gt_pair_record *record) {
    digest(record, record->digest);
    if (pair->dir >= 0) {
        const int file = openat(pair->dir, temp_name, O_EXCL | O_CREAT | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0600);
        if (file < 0) return false;
        bool ok = transfer_all(file, record, sizeof(*record), true) && !fsync(file);
        if (close(file)) ok = false;
        if (ok) ok = !renameat(pair->dir, temp_name, pair->dir, state_name);
        if (!ok) {
            (void)unlinkat(pair->dir, temp_name, 0);
            return false;
        }
        pair->record = *record;
        return !fsync(pair->dir);
    }
    pair->record = *record;
    return true;
}

static bool load_record(struct c703_gt_pair *pair, const uint8_t binding[32]) {
    struct c703_gt_pair_record loaded = {0};
    const int file = pair->dir >= 0 ? openat(pair->dir, state_name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK) : -1;
    bool ok = false;
    if (file >= 0) {
        struct stat st;
        uint8_t calculated[32];
        if (correct_file(file, false) && !fstat(file, &st) && st.st_size == (off_t)sizeof(loaded) &&
            transfer_all(file, &loaded, sizeof(loaded), false)) {
            digest(&loaded, calculated);
            ok = !memcmp(loaded.version, version, sizeof(version)) && !sodium_memcmp(loaded.binding, binding, 32) &&
                 !sodium_memcmp(calculated, loaded.digest, sizeof(calculated)) &&
                 loaded.airplay_size <= C703_AP_ID_MAX && loaded.have_bond <= 1;
            if (ok) pair->record = loaded;
        }
        close(file);
    } else if (pair->dir < 0 || errno == ENOENT) {
        memcpy(loaded.version, version, sizeof(version));
        memcpy(loaded.binding, binding, 32);
        randombytes_buf(loaded.receiver_id, sizeof(loaded.receiver_id));
        randombytes_buf(loaded.seed, sizeof(loaded.seed));
        ok = commit(pair, &loaded);
    }
    sodium_memzero(&loaded, sizeof(loaded));
    return ok;
}

bool c703_gt_pair_open(struct c703_gt_pair *pair, const char *directory, const uint8_t peer[6],
                      const uint8_t local_bt[6], const uint8_t *certificate, size_t certificate_size) {
    *pair = (struct c703_gt_pair){.dir = -1, .lock = -1};
    if (directory) {
        const size_t len = strlen(directory);
        if (len < 2 || directory[0] != '/' || directory[len - 1] == '/') return false;
        pair->dir = open(directory, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
        if (pair->dir < 0 || !correct_file(pair->dir, true)) goto fail;
        pair->lock = openat(pair->dir, "pair.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0600);
        if (pair->lock < 0 || !correct_file(pair->lock, false) || flock(pair->lock, LOCK_EX | LOCK_NB)) goto fail;
        if (unlinkat(pair->dir, temp_name, 0) && errno != ENOENT) goto fail;
    }
    uint8_t binding[32], public_key[C703_AP_KEY];
    crypto_hash_sha256_state ctx;
    crypto_hash_sha256_init(&ctx);
    crypto_hash_sha256_update(&ctx, peer, 6);
    crypto_hash_sha256_update(&ctx, local_bt, 6);
    crypto_hash_sha256_update(&ctx, certificate, certificate_size);
    crypto_hash_sha256_final(&ctx, binding);
    if (!load_record(pair, binding)) goto fail;
    memcpy(pair->peer, peer, sizeof(pair->peer));
    sodium_bin2hex(pair->receiver_id, sizeof(pair->receiver_id), pair->record.receiver_id, sizeof(pair->record.receiver_id));
    crypto_sign_seed_keypair(public_key, pair->signing_key, pair->record.seed);
    return true;
fail:
    c703_gt_pair_close(pair);
    return false;
}

void c703_gt_pair_close(struct c703_gt_pair *pair) {
    if (pair->lock >= 0) close(pair->lock);
    if (pair->dir >= 0) close(pair->dir);
    sodium_memzero(pair, sizeof(*pair));
    pair->dir = pair->lock = -1;
}

bool c703_gt_air_lookup(void *context, const uint8_t *id, size_t n, uint8_t key[C703_AP_KEY]) {
    const struct c703_gt_pair *pair = context;
    if (!n || n != pair->record.airplay_size || sodium_memcmp(id, pair->record.airplay_id, n)) return false;
    memcpy(key, pair->record.airplay_key, C703_AP_KEY);
    return true;
}

bool c703_gt_air_save(void *context, const uint8_t *id, size_t n, const uint8_t key[C703_AP_KEY]) {
    struct c703_gt_pair *pair = context;
    if (!n || n > C703_AP_ID_MAX) return false;
    struct c703_gt_pair_record updated = pair->record;
    updated.airplay_size = (uint8_t)n;
    memcpy(updated.airplay_id, id, n);
    memcpy(updated.airplay_key, key, C703_AP_KEY);
    bool ok = commit(pair, &updated);
    sodium_memzero(&updated, sizeof(updated));
    return ok;
}

bool c703_gt_bt_lookup(void *context, const uint8_t peer[6], uint8_t key[C703_BT_LINK_KEY_SIZE]) {
    const struct c703_gt_pair *pair = context;
    if (!pair->record.have_bond || sodium_memcmp(peer, pair->peer, 6)) return false;
    memcpy(key, pair->record.bond, C703_BT_LINK_KEY_SIZE);
    return true;
}

bool c703_gt_bt_save(void *context, const uint8_t peer[6], const uint8_t key[C703_BT_LINK_KEY_SIZE]) {
    struct c703_gt_pair *pair = context;
    if (sodium_memcmp(peer, pair->peer, 6) || sodium_is_zero(key, C703_BT_LINK_KEY_SIZE)) return false;
    if (pair->record.have_bond && !sodium_memcmp(key, pair->record.bond, C703_BT_LINK_KEY_SIZE)) return true;
    /* Another key than before: the phone had lost the pairing, and its owner has agreed to a new one. */
    struct c703_gt_pair_record updated = pair->record;
    updated.have_bond = 1;
    memcpy(updated.bond, key, C703_BT_LINK_KEY_SIZE);
    bool ok = commit(pair, &updated);
    sodium_memzero(&updated, sizeof(updated));
    return ok;
}

void c703_gt_bt_forget(void *context, const uint8_t peer[6]) {
    struct c703_gt_pair *pair = context;
    if (!pair->record.have_bond || sodium_memcmp(peer, pair->peer, 6)) return;
    struct c703_gt_pair_record updated = pair->record;
    updated.have_bond = 0;
    sodium_memzero(updated.bond, sizeof(updated.bond));
    (void)commit(pair, &updated);
    sodium_memzero(&updated, sizeof(updated));
}
