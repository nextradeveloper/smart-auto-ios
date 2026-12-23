/* SPDX-License-Identifier: GPL-3.0-only */
#define _POSIX_C_SOURCE 200809L
#include "c703_gt_status.h"
#include "c703_ram_log.h"

#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

static int replace(struct c703_gt_status *status) {
    if (!status->path) return 0;
    char session[16] = "null", wireless[16] = "null", reason[68] = "null", wireless_stage[36] = "null";
    if (status->have_session) {
        (void)snprintf(session, sizeof(session), "%d", status->session_result);
        (void)snprintf(reason, sizeof(reason), "\"%s\"", status->reason);
    }
    if (status->have_wireless) {
        (void)snprintf(wireless, sizeof(wireless), "%d", status->wireless_result);
        (void)snprintf(wireless_stage, sizeof(wireless_stage), "\"%s\"", status->wireless_stage);
    }
    char json[384], temporary[PATH_MAX];
    const int size = snprintf(json, sizeof(json),
        "{\"stage\":\"%s\",\"last_session_reason\":%s,"
        "\"last_session_result\":%s,\"last_wireless_result\":%s,\"last_wireless_stage\":%s}\n",
        status->stage, reason, session, wireless, wireless_stage);
    const int path_size = snprintf(temporary, sizeof(temporary), "%s.new", status->path);
    if (size < 0 || (size_t)size >= sizeof(json) || path_size < 0 ||
        (size_t)path_size >= sizeof(temporary)) return -1;
    const int result = !c703_ram_log_write(temporary, json, (size_t)size) ? rename(temporary, status->path) : -1;
    if (result) (void)unlink(temporary);
    return result;
}

int c703_gt_status_init(struct c703_gt_status *status, const char *path) {
    *status = (struct c703_gt_status){.path = path, .stage = "INIT"};
    return pthread_mutex_init(&status->mutex, NULL);
}

int c703_gt_status_stage(struct c703_gt_status *status, const char *stage) {
    pthread_mutex_lock(&status->mutex);
    (void)snprintf(status->stage, sizeof(status->stage), "%s", stage);
    const int result = replace(status);
    pthread_mutex_unlock(&status->mutex);
    return result;
}

int c703_gt_status_session(struct c703_gt_status *status, const char *reason, int result) {
    pthread_mutex_lock(&status->mutex);
    (void)snprintf(status->reason, sizeof(status->reason), "%s", reason);
    status->session_result = result;
    status->have_session = true;
    const int written = replace(status);
    pthread_mutex_unlock(&status->mutex);
    return written;
}

int c703_gt_status_wireless(struct c703_gt_status *status, int result) {
    pthread_mutex_lock(&status->mutex);
    status->wireless_result = result;
    (void)snprintf(status->wireless_stage, sizeof(status->wireless_stage), "%s", status->stage);
    status->have_wireless = true;
    const int written = replace(status);
    pthread_mutex_unlock(&status->mutex);
    return written;
}

void c703_gt_status_destroy(struct c703_gt_status *status) {
    pthread_mutex_destroy(&status->mutex);
}
