/* Offline host example. Button IDs and timing here are synthetic test values. */
#include "smartauto_dk.h"
#include <stdio.h>
#include <string.h>

typedef struct { int count; } mock_host;

static int send_navigation(void *ctx, uint32_t command, const char *json, size_t size) {
    mock_host *host = (mock_host *)ctx;
    const char *expected = host->count % 2 == 0
        ? "{\"code\":4208,\"type\":2}" : "{\"code\":4359,\"type\":2}";
    if (command != 0x10350 || size != strlen(expected) || memcmp(json, expected, size)) return 0;
    ++host->count;
    return 1;
}

#define CHECK(x) do { if (!(x)) { printf("DK_FAIL line %d\n", __LINE__); return 1; } } while (0)

static int run(sa_model model, uint32_t mode, uint32_t set) {
    sa_dk ui;
    mock_host host = {0};
    CHECK(sa_dk_open(&ui, model, mode, set, 500, send_navigation, &host));
    sa_dk_focus(&ui, 1);
    CHECK(sa_dk_event(&ui, mode, SA_DK_DOWN, 1, 50) == 0);
    sa_dk_focus(&ui, 0);
    sa_dk_focus(&ui, 1);
    CHECK(sa_dk_event(&ui, mode, SA_DK_UP, 2, 140) == 0);
    CHECK(sa_dk_event(&ui, set, SA_DK_DOWN, 3, 150) == 0);
    CHECK(sa_dk_event(&ui, set, SA_DK_UP, 4, 800) == 0);
    CHECK(host.count == 0);
    for (uint32_t i = 0; i < 200; i++) {
        uint32_t id = i % 2 ? set : mode;
        uint32_t seq = 5 + 2 * i, ms = 900 + i * 300;
        CHECK(sa_dk_event(&ui, id, SA_DK_DOWN, seq, ms) == 0);
        CHECK(sa_dk_event(&ui, id, SA_DK_UP, seq + 1, ms + 95) == 1);
        CHECK(sa_dk_event(&ui, id, SA_DK_UP, seq + 1, ms + 95) == 0);
    }
    sa_dk_close(&ui);
    CHECK(host.count == 200);
    CHECK(sa_dk_event(&ui, set, SA_DK_UP, 405, 62000) == -1);
    const char *name = model == SA_368G ? "368G V1" : model == SA_368D ? "368D" : "368K";
    printf("%s %d clicks OK\n", name, host.count);
    return 0;
}

int main(void) {
    CHECK(run(SA_368G, 13701, 64538) == 0);
    CHECK(run(SA_368D, 23450, 67890) == 0);
    CHECK(run(SA_368K, 67890, 23450) == 0);
    puts("DK_PASS");
    return 0;
}
