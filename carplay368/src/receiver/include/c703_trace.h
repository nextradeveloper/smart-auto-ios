/* SPDX-License-Identifier: GPL-3.0-only */
#ifndef C703_TRACE_H
#define C703_TRACE_H

/* A line for the log of a dash that nobody can attach to: what happened, in numbers. Never what a
 * message says, and never a name or a whole address. rx368 has this function; a program without
 * it says nothing. */
extern void c703_trace(const char *format, ...) __attribute__((weak, format(printf, 1, 2)));
#define trace(...) do { if (c703_trace) c703_trace(__VA_ARGS__); } while (0)

#endif
