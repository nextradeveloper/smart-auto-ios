/* SPDX-License-Identifier: AGPL-3.0-or-later */
/* Every part of every job is done exactly once, and is done when crew_do returns.
 *   gcc -O2 -fsanitize=thread -I../src/rx368 test_crew368.c ../src/rx368/crew368.c -lpthread -o t && ./t */
#include "crew368.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

struct job { int number, times[CREW_PARTS], numbers[CREW_PARTS]; };

static void work(void *context, int part) {
    struct job *j = context;
    ++j->times[part];
    j->numbers[part] = j->number;
    if (j->number % 997 == part) usleep(50);   /* one is held up: the others go on */
}

int main(void) {
    int bad = 0;
    for (int helpers = 0; helpers < 2; ++helpers) {
        if (helpers) crew_start();
        for (int n = 0; n < 20000; ++n) {
            struct job *j = calloc(1, sizeof(*j));      /* a thread still at the last job writes to freed memory */
            j->number = n;
            crew_do(work, j);
            for (int i = 0; i < CREW_PARTS; ++i) bad += j->times[i] != 1 || j->numbers[i] != n;
            free(j);
        }
    }
    printf("%d wrong\n%s\n", bad, bad ? "FAIL" : "OK");
    return bad != 0;
}
