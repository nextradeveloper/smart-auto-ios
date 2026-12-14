#include "smartauto_buttons.h"

/* Keep these wire names in sync with DashModel.reportKey. The host identifies its model,
 * never a checksum from another dashboard or a rider's report filename. */
static const struct {
    const char *hello;
    int joystick;
} profiles[SA_MODEL_COUNT] = {
    [SA_368G]          = {"BUTTONS 1 368G\n",          0},
    [SA_368G_ETC_2026] = {"BUTTONS 1 368G-ETC-2026\n", 1},
    [SA_368D]          = {"BUTTONS 1 368D\n",          0},
    [SA_368K]          = {"BUTTONS 1 368K\n",          0},
    [SA_368E_ETC]      = {"BUTTONS 1 368E-ETC\n",      1},
    [SA_703F]          = {"BUTTONS 1 703F\n",          1},
    [SA_350D]          = {"BUTTONS 1 350D\n",          0},
    [SA_350E]          = {"BUTTONS 1 350E\n",          0},
    [SA_150X]          = {"BUTTONS 1 150X\n",          0}
};

static const char *const records[SA_KEY_COUNT][2] = {
    [SA_MOD]   = {"KEY MOD SHORT\n",   "KEY MOD LONG\n"},
    [SA_SET]   = {"KEY SET SHORT\n",   "KEY SET LONG\n"},
    [SA_OK]    = {"KEY OK SHORT\n",    "KEY OK LONG\n"},
    [SA_UP]    = {"KEY UP SHORT\n",    "KEY UP LONG\n"},
    [SA_DOWN]  = {"KEY DOWN SHORT\n",  "KEY DOWN LONG\n"},
    [SA_LEFT]  = {"KEY LEFT SHORT\n",  "KEY LEFT LONG\n"},
    [SA_RIGHT] = {"KEY RIGHT SHORT\n", "KEY RIGHT LONG\n"}
};

void sa_buttons_close(sa_buttons *s) {
    if (s) {
        s->write = NULL;
        s->context = NULL;
        s->state = SA_WAITING;
    }
}

static int emit(sa_buttons *s, const char *line, uint32_t now_ms) {
    size_t count = 0;
    while (line[count]) ++count;
    if (s->write(s->context, line, count) != 1) {
        sa_buttons_close(s);
        return 0;
    }
    s->last_record_ms = now_ms;
    return 1;
}

int sa_buttons_open(sa_buttons *s, sa_model model, sa_write_record write, void *context, uint32_t now_ms) {
    if (!s) return 0;
    sa_buttons_close(s);
    if (!write || (unsigned)model >= SA_MODEL_COUNT) return 0;
    s->write = write;
    s->context = context;
    s->model = model;
    s->has_id = 0;
    return emit(s, profiles[model].hello, now_ms) && emit(s, "STATUS waiting\n", now_ms);
}

int sa_buttons_state(sa_buttons *s, sa_source_state state, uint32_t now_ms) {
    static const char *const lines[] = {"STATUS waiting\n", "STATUS ready\n", "STATUS unsupported\n"};
    if (!s || !s->write) return 0;
    if ((unsigned)state > SA_UNSUPPORTED) {
        sa_buttons_close(s);
        return 0;
    }
    if (s->state == state) return 1;
    if (!emit(s, lines[state], now_ms)) return 0;
    s->state = state;
    return 1;
}

int sa_buttons_accepts_key(sa_model model, sa_key key) {
    return (unsigned)model < SA_MODEL_COUNT && (unsigned)key < SA_KEY_COUNT
        && profiles[model].joystick == (key >= SA_OK);
}

int sa_buttons_press(sa_buttons *s, sa_key key, sa_press press, uint32_t event_id, uint32_t now_ms) {
    if (!s || !s->write || s->state != SA_READY) return 0;
    if (!sa_buttons_accepts_key(s->model, key) || (unsigned)press > SA_LONG) return 0;
    /* Ignore redelivery and stale events, including across 32-bit sequence rollover. */
    if (s->has_id && (event_id == s->last_id || event_id - s->last_id >= 0x80000000u)) return 0;
    s->last_id = event_id;
    s->has_id = 1;
    return emit(s, records[key][press], now_ms);
}

int sa_buttons_tick(sa_buttons *s, uint32_t now_ms) {
    if (!s || !s->write) return 0;
    return now_ms - s->last_record_ms < 5000u || emit(s, "ALIVE\n", now_ms);
}
