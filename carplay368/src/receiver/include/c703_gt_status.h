/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_GT_STATUS_H
#define C703_GT_STATUS_H

#include <pthread.h>
#include <stdbool.h>

/* One optional latest-state file, not a log. The caller keeps path alive and
 * validates the production RAM path. Stage/reason are trusted ASCII identifiers
 * (at most 31/63 bytes), never request contents, peer IDs or key material. */
struct c703_gt_status {
    pthread_mutex_t mutex;
    const char *path;
    char stage[32], reason[64], wireless_stage[32];
    int session_result, wireless_result;
    bool have_session, have_wireless;
};

/* init does not create a file; NULL path disables output. Mutation functions
 * return zero on a complete replacement, -1 on file I/O failure. The caller
 * must not change connection behavior because this optional output failed. */
int c703_gt_status_init(struct c703_gt_status *, const char *path);
int c703_gt_status_stage(struct c703_gt_status *, const char *stage);
int c703_gt_status_session(struct c703_gt_status *, const char *reason, int result);
int c703_gt_status_wireless(struct c703_gt_status *, int result);
/* All producers must be quiesced before destroy. */
void c703_gt_status_destroy(struct c703_gt_status *);

#endif
