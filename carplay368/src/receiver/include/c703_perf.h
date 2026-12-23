/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_PERF_H
#define C703_PERF_H
#include <stdint.h>
#include <time.h>
struct c703_measure { uint64_t samples,total_us,last_us,max_us; };
static inline uint64_t c703_perf_ns(void) {
    struct timespec t;
    (void)clock_gettime(CLOCK_MONOTONIC,&t);
    return (uint64_t)t.tv_sec*1000000000u+(uint64_t)t.tv_nsec;
}
static inline void c703_measure_add(struct c703_measure *m,uint64_t ns) {
    m->last_us=ns/1000u;m->total_us+=m->last_us;++m->samples;
    if (m->last_us>m->max_us) m->max_us=m->last_us;
}
static inline uint64_t c703_measure_mean(const struct c703_measure *m) {
    return m->samples?m->total_us/m->samples:0;
}
#endif
