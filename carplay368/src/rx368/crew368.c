/* SPDX-License-Identifier: AGPL-3.0-or-later */
#define _GNU_SOURCE
#include "crew368.h"
#include <limits.h>
#include <linux/futex.h>
#include <pthread.h>
#include <stddef.h>
#include <stdint.h>
#include <sys/syscall.h>
#include <unistd.h>

/* Futexes, not the types of pthread.h: this is compiled with the headers of musl and runs with the
 * dash's glibc, and their sizes are not the same. */
static crew_work *work;
static void *context;
static uint32_t turn = CREW_PARTS;   /* the number of the job, 256 times, and the next part to take */
static uint32_t done;

static void futex(uint32_t *word, int operation, uint32_t value) {
    (void)syscall(SYS_futex, word, operation | FUTEX_PRIVATE_FLAG, value, NULL, NULL, 0);
}

/* Part after part until none is left. The value of `turn` that says so. */
static uint32_t take_parts(void) {
    uint32_t now = __atomic_load_n(&turn, __ATOMIC_ACQUIRE);
    while ((now & 255u) < CREW_PARTS) {
        /* The job number is in it: a thread that slept meanwhile does not take a part of a later job. */
        if (!__atomic_compare_exchange_n(&turn, &now, now + 1, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) continue;
        work(context, (int)(now & 255u));
#ifdef __aarch64__
        __asm__ volatile("dsb st" ::: "memory");   /* what this core wrote is in memory: the display reads it there */
#endif
        if (__atomic_add_fetch(&done, 1, __ATOMIC_ACQ_REL) == CREW_PARTS) futex(&done, FUTEX_WAKE, 1);
        now = __atomic_load_n(&turn, __ATOMIC_ACQUIRE);
    }
    return now;
}

static void *helper(void *unused) {
    for (;;) futex(&turn, FUTEX_WAIT, take_parts());
    return unused;
}

void crew_start(void) {
    pthread_t thread;
    for (int i = 0; i < CREW_HELPERS; ++i)
        if (!pthread_create(&thread, NULL, helper, NULL)) (void)pthread_detach(thread);
}

void crew_do(crew_work *what, void *with) {
    work = what;
    context = with;
    __atomic_store_n(&done, 0, __ATOMIC_RELAXED);
    __atomic_store_n(&turn, (__atomic_load_n(&turn, __ATOMIC_RELAXED) | 255u) + 1u, __ATOMIC_RELEASE);
    futex(&turn, FUTEX_WAKE, INT_MAX);
    (void)take_parts();
    for (uint32_t n; (n = __atomic_load_n(&done, __ATOMIC_ACQUIRE)) < CREW_PARTS;) futex(&done, FUTEX_WAIT, n);
}
