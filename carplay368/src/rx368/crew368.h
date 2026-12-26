/* SPDX-License-Identifier: AGPL-3.0-or-later */
/* A piece of work cut into parts, done by the caller and by a few threads that wait for it.
 *
 * Each takes the next part when it has finished one, so a thread that the kernel keeps waiting holds
 * up one part at most, and with no thread at all the caller does everything. */
#ifndef CREW368_H
#define CREW368_H

enum { CREW_HELPERS = 2, CREW_PARTS = 12 };   /* four cores, and the Launcher and DVR need theirs */

typedef void crew_work(void *context, int part);

/* Starts the threads. They end with the process. */
void crew_start(void);
/* All CREW_PARTS parts are done when it returns. One caller at a time. */
void crew_do(crew_work *, void *context);

#endif
