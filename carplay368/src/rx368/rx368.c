/* SPDX-License-Identifier: GPL-3.0-only */
/* rx368: wireless CarPlay on the ZONTES 368G's own dash.
 *
 * Derived from src/gt_trial.c of evoking6/zontes-carplay (the 703T receiver),
 * with that project's Bluetooth, iAP2, AirPlay and video modules in ../receiver
 * (what was changed in them: ../../NOTICE.md). What is different on the 368G:
 *   - the Launcher is not restarted, replaced or loaded into. The picture is a
 *     layer of its own over the dashboard (worker368), only on the Connection page;
 *   - a phone that was here before is called as soon as the dash is on, whatever page is open;
 *   - page and keys come from zt_keyd, which only reads;
 *   - nobody chooses the phone: with none paired, the dash looks for one whose
 *     Bluetooth settings are open, and its owner agrees to pair on the phone;
 *   - the page itself says what to do next, in the words the app brought.
 *
 * On a 368G (2026-12-24) an iPhone showed its own picture with build 3.
 *
 *   rx368 probe           what this dash has; changes nothing
 *   rx368 demo [seconds]  a moving test picture on the screen, no phone needed
 *   rx368 mfi <folder>    can the identity in this folder be used?
 *   rx368 run             the receiver
 *   rx368 clear           take a picture left on the screen off
 *     -c file  settings (default /etc/carplay368.conf); -w path  worker368
 *     -m path  mdnsd
 * Results are lines; the last is "OK" or "FAIL <why>". Those of "run" begin with
 * the seconds since the dash was switched on.
 */
#define _GNU_SOURCE
#include "c703_bonjour_client.h"
#include "c703_cedar.h"
#include "c703_gt_discovery.h"
#include "c703_gt_pair.h"
#include "c703_gt_serial.h"
#include "c703_gt_status.h"
#include "c703_h4.h"
#include "c703_info.h"
#include "c703_mfi_v3.h"
#include "c703_ram_log.h"
#include "c703_sdp.h"
#include "c703_trace.h"
#include "c703_wireless.h"
#include "dash368.h"
#include "demo_sum.h"
#include "disp368.h"
#include "guide368.h"
#include "hotspot368.h"
#include "link368.h"

#include <arpa/inet.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/fb.h>
#include <openssl/pem.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <sodium.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/eventfd.h>
#include <sys/ioctl.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#define UART "/dev/ttyS1"
#define DATA_DIR "/data/carplay368"
#define BUTTONS_FILE DATA_DIR "/buttons"    /* this bike has more than MOD and SET */
#define PHONE_FILE DATA_DIR "/phone"        /* the paired one: "<dash address> <phone address>" */
#define PAIR_DIR DATA_DIR "/pair"
#define GUIDE_FILE DATA_DIR "/guide"        /* the words for the page, made by the app */
#define MFI_DIR DATA_DIR "/mfi"             /* certificate.p7b and key.pem */
#define MDNS_SOCKET RUN_DIR "/dnssd.sock"

/* As upstream: discovery and a video-only /info. The sound stays on the phone
 * and the rider's own headset. */
static const uint64_t carplay_features = UINT64_C(0x615653aee2) & ~UINT64_C(0x10004540a00);

struct settings {
    struct disp_rect area;      /* CarPlay's place on the screen; w 0: by the size of the screen */
    bool usual;                 /* the area is that of a 368G, not one from the settings */
    int top;                    /* rows above the picture kept for the stock indicators */
    int width, height;          /* of the picture the iPhone is asked for */
    const char *worker, *mdnsd;
    struct dash dash;
};

struct identity {
    uint8_t certificate[C703_MFI_V3_CERT_MAX];
    c703_mfi_v3 signer;
};

enum {
    REFUSALS = 3,               /* then the page has to be opened again */
    LISTEN_S = 8,
    SETUP_MS = 180000,          /* the phone may be asking its owner about CarPlay, and join the hotspot first */
    BLANKS = 3,                 /* sessions in a row without a picture: only a restart of the phone helps */
    BLANK_WAIT_MS = 30000,
};

struct session {
    struct settings *settings;
    struct c703_gt_status *status;
    struct c703_cedar *cedar;
    bool picture;               /* there is one to show; with link_mutex */
    unsigned blanks;            /* sessions in a row without one */
    int screen_link;            /* to worker368, -1 when there is none */
    pthread_mutex_t link_mutex;
    int stop_fd;                /* readable: the picture process and the connection are to end */
    atomic_bool screen_lost;    /* worker368 is gone, though nobody asked it to end */
    bool decoded, forgotten;    /* forgotten: the phone no longer has the pairing */
    bool known;                 /* the phone was paired before */
    bool allowed;               /* and has shown CarPlay: its owner is not asked again */
    const char *said;           /* the stage the app was told last */
    int guide_link;             /* to the process that shows the words on the page */
    enum guide_message guide;   /* those for the stage; with link_mutex */
    int listen_s;               /* before the known phone is called again it may call, for so long */
    bool asked;                 /* the last phone that was found or called did not stay: listen before the next search */
    uint8_t refused[REFUSALS][6];   /* phones that said no since the page was opened */
    unsigned refusals;
};

/* One phone and what was agreed with it. "pair" comes first: the receiver's modules get this too. */
struct pairing {
    struct c703_gt_pair pair;
    uint8_t local[6], phone[6]; /* as they are written; the modules want the phone's the other way round */
};

static int stop_pipe[2] = {-1, -1};

static void on_signal(int number) {
    (void)number;
    const int saved = errno;
    (void)!write(stop_pipe[1], "x", 1);
    errno = saved;
}

/* True when it is time to end. */
static bool pause_ms(int ms) {
    struct pollfd p = {stop_pipe[0], POLLIN, 0};
    int n;
    do { n = poll(&p, 1, ms); } while (n < 0 && errno == EINTR);
    return n != 0;
}

/* ---- the log ---- */

enum { LOG_MAX = 128 * 1024 };
static bool dated;              /* "run": a line begins with the time */

static time_t uptime(void) {
    struct timespec t;
    (void)clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec;
}

static void note_list(const char *format, va_list list) {
    struct stat st;
    flockfile(stdout);
    if (!fstat(STDOUT_FILENO, &st) && S_ISREG(st.st_mode) && st.st_size > LOG_MAX) {
        (void)fflush(stdout);       /* it is in memory: begin again */
        (void)ftruncate(STDOUT_FILENO, 0);
        (void)lseek(STDOUT_FILENO, 0, SEEK_SET);
    }
    if (dated) printf("%5ld ", (long)uptime());
    (void)vprintf(format, list);
    (void)putchar('\n');
    funlockfile(stdout);
}

static void __attribute__((format(printf, 1, 2))) note(const char *format, ...) {
    va_list list;
    va_start(list, format);
    note_list(format, list);
    va_end(list);
}

/* What the receiver's modules have to say. */
void c703_trace(const char *format, ...) {
    va_list list;
    va_start(list, format);
    note_list(format, list);
    va_end(list);
}

/* ---- what the rider is told ---- */

/* On the page while it is open. Said again every second, as to worker368. */
static void guide_order(struct session *s, bool visible) {
    const uint8_t order = (uint8_t)(visible ? s->guide : GUIDE_NONE);
    (void)!send(s->guide_link, &order, 1, MSG_NOSIGNAL | MSG_DONTWAIT);
}

/* The words, and CarPlay's picture too: gone within some milliseconds. If what shows them hangs,
 * this takes them off. */
static void layer_gone(void) {
    for (int i = 0; i < 25 && !access(LAYER_FILE, F_OK); ++i) (void)poll(NULL, 0, 10);
    disp_off_noted();
}

static void guide(struct session *s, enum guide_message message) {
    pthread_mutex_lock(&s->link_mutex);
    const bool was = s->guide != GUIDE_NONE;
    s->guide = message;
    guide_order(s, atomic_load(&s->settings->dash.visible));
    pthread_mutex_unlock(&s->link_mutex);
    if (was && message == GUIDE_NONE) layer_gone();     /* CarPlay's picture comes in its place */
}

static enum guide_message guide_for(const struct session *s, const char *stage) {
    static const struct { const char *stage; enum guide_message message; } table[] = {
        {"SEARCH", GUIDE_SETTINGS}, {"BLUETOOTH", GUIDE_CALLING}, {"CONFIRM", GUIDE_PAIR}, {"IAP2_READY", GUIDE_ALLOW},
        {"AUTHENTICATED", GUIDE_ALLOW}, {"WAIT_WIFI", GUIDE_ALLOW}, {"CONTROL", GUIDE_OPENING}, {"WIFI_IAP2", GUIDE_OPENING},
        {"NO_PICTURE", GUIDE_RESTART},
        {"WAIT_PAGE", GUIDE_NONE}, {"NO_KEY_READER", GUIDE_NONE}, {"HOTSPOT_OFF", GUIDE_NONE},
    };
    for (size_t i = 0; i < sizeof(table) / sizeof(*table); ++i)
        if (!strcmp(table[i].stage, stage))
            return table[i].message == GUIDE_ALLOW && s->allowed ? GUIDE_CALLING : table[i].message;
    return GUIDE_APP;
}

/* The stage: for the app, for the page, and in the log when it changes. */
static void say(struct session *s, const char *stage) {
    if (s->said && !strcmp(s->said, stage)) return;
    s->said = stage;
    note("STAGE %s", stage);
    (void)c703_gt_status_stage(s->status, stage);
    guide(s, guide_for(s, stage));
}

/* ---- settings ---- */

static bool settings_line(struct settings *s, char *line) {
    line[strcspn(line, "\r\n")] = 0;
    if (!*line || *line == '#') return true;
    struct disp_rect r;
    int page;
    if (sscanf(line, "area=%d,%d,%d,%d", &r.x, &r.y, &r.w, &r.h) == 4) {
        /* The bounds upstream's /info accepts; the phone wants even numbers. */
        if (r.x < 0 || r.y < 0 || r.w < 320 || r.h < 240 || r.x + r.w > 1280 || r.y + r.h > 600 ||
            (r.w & 1) || (r.h & 1)) return false;
        s->area = r;
        s->width = r.w;
        s->height = r.h;
        return true;
    }
    if (sscanf(line, "page=%d", &page) == 1) {
        s->dash.page = page;
        return page > 0;       /* 0 is the ignition off */
    }
    return !strncmp(line, "key=", 4) && dash_map(&s->dash, line + 4);
}

static bool settings_read(struct settings *s, const char *path, bool required) {
    FILE *f = fopen(path, "re");
    if (!f) return !required;
    char line[128];
    bool ok = true;
    while (ok && fgets(line, sizeof(line), f)) ok = settings_line(s, line);
    if (!ok) printf("SETTINGS bad line: %s\n", line);
    fclose(f);
    return ok;
}

/* The rear ABS pictogram extends below the top bar to y 90 (368G) or 82 (368K/D).
 * On the small screen keep the layer up to y 60 to hide the top of the stock QR code. */
static void settings_screen(struct settings *s) {
    struct fb_var_screeninfo screen = {0};
    const int fd = open("/dev/fb0", O_RDONLY | O_CLOEXEC);
    const bool known = fd >= 0 && !ioctl(fd, FBIOGET_VSCREENINFO, &screen);
    if (fd >= 0) close(fd);
    if (!s->area.w) {
        s->area = known && screen.xres == 1024 ? (struct disp_rect){0, 60, 1024, 420} : (struct disp_rect){0, 94, 1280, 496};
        s->usual = s->area.w == 1280;
        s->top = s->usual ? 0 : 24;
        s->width = 1280;
        s->height = 496;
    }
}

/* The Launchers of the ETC dash have the same screen, but three of the five known ones paint the bar at
 * the top down to y 77 (a 368G: 64), and down both sides are lamps: TCS and ABS from x 10 to 83, high beam
 * and fog from 1201 to 1271. The fuel and water gauges begin at y 581. A mirrored phone lies behind all of
 * them, CarPlay in front, so it stays between. */
static const struct disp_rect ETC_AREA = {96, 76, 1088, 504};

static bool settings_etc(const struct settings *s) { return s->usual && atomic_load(&s->dash.joystick); }
static struct disp_rect settings_area(const struct settings *s) { return settings_etc(s) ? ETC_AREA : s->area; }

/* ---- the Bluetooth chip ---- */

/* Who else has the port open; the MCU and the headset module are on others,
 * but nothing may be sent to a port another program uses. */
static bool port_in_use(char *who, size_t size) {
    DIR *proc = opendir("/proc");
    bool found = false;
    for (struct dirent *p; proc && !found && (p = readdir(proc));) {
        if (p->d_name[0] < '1' || p->d_name[0] > '9' || atoi(p->d_name) == getpid()) continue;
        char path[300];
        (void)snprintf(path, sizeof(path), "/proc/%s/fd", p->d_name);
        DIR *fds = opendir(path);
        for (struct dirent *e; fds && !found && (e = readdir(fds));) {
            char link[64] = "", full[600];
            (void)snprintf(full, sizeof(full), "%s/%s", path, e->d_name);
            if (readlink(full, link, sizeof(link) - 1) > 0 && !strcmp(link, UART)) found = true;
        }
        if (fds) closedir(fds);
        if (!found) continue;
        (void)snprintf(path, sizeof(path), "/proc/%s/comm", p->d_name);
        FILE *f = fopen(path, "re");
        if (!f || !fgets(who, (int)size, f)) (void)snprintf(who, size, "%s", p->d_name);
        if (f) fclose(f);
        who[strcspn(who, "\n")] = 0;
    }
    if (proc) closedir(proc);
    return found;
}

struct command { uint16_t code; bool done; uint8_t reply[32]; size_t size; };

static int command_reply(void *context, uint8_t type, const uint8_t *p, size_t n) {
    struct command *c = context;
    if (type == C703_HCI_EVENT && n >= 6 && p[0] == 0x0e && (p[3] | p[4] << 8) == c->code && !p[5]) {
        c->done = true;
        c->size = n - 6 < sizeof(c->reply) ? n - 6 : sizeof(c->reply);
        memcpy(c->reply, p + 6, c->size);
    }
    return 0;
}

/* One HCI command without arguments. False: no answer in a second. */
static bool chip_ask(int fd, struct command *c) {
    c703_h4 *h4 = calloc(1, sizeof(*h4));
    const uint8_t bytes[] = {(uint8_t)c->code, (uint8_t)(c->code >> 8), 0};
    if (h4 && !tcflush(fd, TCIOFLUSH) && !c703_h4_init(h4, fd)) {
        if (!c703_h4_write(h4, C703_HCI_COMMAND, bytes, sizeof(bytes)))
            for (unsigned i = 0; i < 5 && !c->done; ++i) {
                struct pollfd p = c703_h4_poll(h4);
                if (poll(&p, 1, 200) > 0 && c703_h4_dispatch(h4, p.revents, command_reply, c)) break;
            }
        c703_h4_close(h4);
    }
    free(h4);
    return c->done;
}

static bool chip_reset(int fd) { return chip_ask(fd, &(struct command){.code = 0x0c03}); }

static const char *chip_open(int *fd, struct termios *saved) {
    char who[32];
    if (port_in_use(who, sizeof(who))) {
        printf("BLUETOOTH port held by %s\n", who);
        return "BLUETOOTH_BUSY";
    }
    *fd = c703_gt_serial_open(UART, saved);
    if (*fd < 0) return "BLUETOOTH_PORT";
    if (chip_reset(*fd)) return NULL;
    (void)tcsetattr(*fd, TCSANOW, saved);
    close(*fd);
    return "BLUETOOTH_SILENT";
}

static void chip_close(int fd, const struct termios *saved) {
    (void)chip_reset(fd);
    (void)tcsetattr(fd, TCSANOW, saved);
    close(fd);
}

/* ---- files ---- */

static ssize_t file_read(const char *path, uint8_t *out, size_t capacity) {
    const int fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
    size_t used = 0;
    ssize_t n = -1;
    while (fd >= 0 && used < capacity && (n = read(fd, out + used, capacity - used)) > 0) used += (size_t)n;
    if (fd >= 0) close(fd);
    return n == 0 && used ? (ssize_t)used : -1; /* a full buffer is a file too large */
}

static bool file_write(const char *path, const char *text) {
    char stage[128];
    (void)snprintf(stage, sizeof(stage), "%s.new", path);
    FILE *f = fopen(stage, "we");
    if (!f) return false;
    bool ok = fchmod(fileno(f), 0600) == 0 && fputs(text, f) >= 0 && !fflush(f) && !fsync(fileno(f));
    if (fclose(f)) ok = false;
    if (ok) ok = !rename(stage, path);
    if (!ok) (void)unlink(stage);
    return ok;
}

static bool phone_read(uint8_t local[6], uint8_t phone[6]) {
    char text[64] = "", a[18], b[18];
    return file_read(PHONE_FILE, (uint8_t *)text, sizeof(text) - 1) > 0 && sscanf(text, "%17s %17s", a, b) == 2 &&
           mac_parse(a, local) && mac_parse(b, phone);
}

static bool phone_write(const uint8_t local[6], const uint8_t phone[6]) {
    char text[64], a[18], b[18];
    mac_format(a, local);
    mac_format(b, phone);
    (void)snprintf(text, sizeof(text), "%s %s\n", a, b);
    return file_write(PHONE_FILE, text);
}

static int no_password(char *buf, int length, int writing, void *context) {
    (void)buf; (void)length; (void)writing; (void)context;
    return 0;
}

/* The accessory identity the owner put on the dash. It is never in this program. */
static bool identity_open(struct identity *id, const char *folder) {
    char path[256];
    uint8_t pem[4096];
    (void)snprintf(path, sizeof(path), "%s/certificate.p7b", folder);
    const ssize_t n = file_read(path, id->certificate, sizeof(id->certificate));
    (void)snprintf(path, sizeof(path), "%s/key.pem", folder);
    const ssize_t size = file_read(path, pem, sizeof(pem));
    BIO *bio = n > 0 && size > 0 ? BIO_new_mem_buf(pem, (int)size) : NULL;
    EVP_PKEY *key = bio ? PEM_read_bio_PrivateKey(bio, NULL, no_password, NULL) : NULL;
    BIO_free(bio);
    sodium_memzero(pem, sizeof(pem));
    const bool ok = key && !c703_mfi_v3_open(&id->signer, key, id->certificate, (size_t)n);
    EVP_PKEY_free(key);
    return ok;
}

/* ---- the picture ---- */

/* Upstream's client drives a frame store that the Launcher draws from. Here
 * worker368 draws by itself, and hides when its request socket closes. */
struct c703_frame_bridge { int unused; };
struct c703_frame_bridge *c703_frame_bridge_open(int fd, bool writer);
void c703_frame_bridge_close(struct c703_frame_bridge *b);
void c703_frame_bridge_hide(struct c703_frame_bridge *b);
struct c703_frame_bridge *c703_frame_bridge_open(int fd, bool writer) {
    (void)fd; (void)writer;
    return calloc(1, sizeof(struct c703_frame_bridge));
}
void c703_frame_bridge_close(struct c703_frame_bridge *b) { free(b); }
void c703_frame_bridge_hide(struct c703_frame_bridge *b) { (void)b; }

/* False: worker368 is gone. */
static bool screen_show(struct session *s, bool visible) {
    pthread_mutex_lock(&s->link_mutex);
    const char order = visible && s->picture ? LINK_SHOW : LINK_HIDE;
    const bool there = s->screen_link < 0 || send(s->screen_link, &order, 1, MSG_NOSIGNAL | MSG_DONTWAIT) == 1 ||
                       errno == EAGAIN || errno == EINTR;
    pthread_mutex_unlock(&s->link_mutex);
    return there;
}

/* At once when the page changes, and every second. */
static void page_changed(void *context, bool visible) {
    struct session *s = context;
    pthread_mutex_lock(&s->link_mutex);
    guide_order(s, visible);
    pthread_mutex_unlock(&s->link_mutex);
    if (!screen_show(s, visible) && !atomic_exchange(&s->screen_lost, true)) {
        disp_off_noted();       /* the phone may not send another picture for minutes */
        (void)eventfd_write(s->stop_fd, 1);
    }
    if (!visible) layer_gone();     /* the speed must not stay covered */
}

static void picture_is(struct session *s, bool there) {
    pthread_mutex_lock(&s->link_mutex);
    s->picture = there;
    pthread_mutex_unlock(&s->link_mutex);
}

/* The first that is not black: it takes the place of the words. */
static void first_picture(void *context, int width, int height) {
    struct session *s = context;
    if (!s->decoded) note("PICTURE %d %d", width, height);
    s->decoded = true;
    s->blanks = 0;
    if (!s->status) return;     /* the demo */
    (void)c703_gt_status_stage(s->status, "PICTURE");
    guide(s, GUIDE_NONE);
    picture_is(s, true);
    (void)screen_show(s, atomic_load(&s->settings->dash.visible));
}

/* The phone sends no more pictures: the words come back, when the last picture has gone. A worker368
 * that hangs or has failed does not take it off. */
static void screen_ended(void *context) {
    struct session *s = context;
    const bool words = s->guide != GUIDE_NONE;
    picture_is(s, false);
    c703_cedar_forget(s->cedar);
    if (!words) layer_gone();
    guide(s, GUIDE_OPENING);
}

static struct c703_cedar *screen_open(struct session *s) {
    int link[2];
    char area[64];
    const struct disp_rect r = settings_area(s->settings);
    (void)snprintf(area, sizeof(area), "%d,%d,%d,%d,%d", r.x, r.y, r.w, r.h, s->settings->top);
    if (setenv(AREA_ENV, area, 1) || setenv("LD_LIBRARY_PATH", "/usr/lib/cedarx:/usr/lib:/lib", 1) ||
        socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, link)) return NULL;
    struct c703_cedar *cedar = c703_cedar_new(s->settings->worker, link[1], s->stop_fd, first_picture, s);
    close(link[1]);
    if (!cedar) {
        close(link[0]);
        return NULL;
    }
    pthread_mutex_lock(&s->link_mutex);
    s->screen_link = link[0];
    pthread_mutex_unlock(&s->link_mutex);
    atomic_store(&s->screen_lost, false);
    s->cedar = cedar;
    return cedar;
}

static void screen_close(struct session *s, struct c703_cedar *cedar) {
    pthread_mutex_lock(&s->link_mutex);
    if (s->screen_link >= 0) close(s->screen_link);
    s->screen_link = -1;
    s->picture = false;
    const bool words = s->guide != GUIDE_NONE;
    pthread_mutex_unlock(&s->link_mutex);
    c703_cedar_free(cedar);
    if (!words) disp_off_noted();       /* only if worker368 was killed */
}

static void screen_error(void) {
    char text[512] = "";
    if (file_read(C703_RAM_LOG_CEDAR, (uint8_t *)text, sizeof(text) - 1) > 0) printf("SCREEN %s", text);
}

/* ---- probe, demo, mfi ---- */

/* An invisible spot in the place where CarPlay would be: shows that this display takes a
 * picture there from memory of ours. */
static const char *screen_try(int fd, const struct disp_place *place, const struct disp_rect *area) {
    struct disp_memory spot;
    if (!disp_memory_new(&spot, 64, 64)) return "memory";
    memset(spot.pixels, 0, (size_t)spot.stride * (size_t)spot.height);
    const struct disp_rect window = {area->x, area->y, spot.width, spot.height};
    struct disp_layer l = disp_picture(&spot, place, &window);
    l.alpha_value = 0;
    const bool on = disp_note(&l) && disp_put(fd, &l);
    (void)pause_ms(50);
    disp_off(fd, &l);
    disp_memory_free(&spot);
    return on ? NULL : "refused";
}

/* demo.h264: made by tools/make_demo.sh, one IDR a second, one slice a picture. */
__asm__(".section .rodata\n.global demo_start\n.global demo_end\n"
        "demo_start: .incbin \"" DEMO_FILE "\"\ndemo_end:\n.previous\n");
extern const uint8_t demo_start[], demo_end[];
enum { DEMO_PICTURES = 20, DEMO_MS = 100 };

static const uint8_t *next_unit(const uint8_t *p) { /* the start code after p, or the end */
    for (p += 3; p + 4 <= demo_end; ++p)
        if (!p[0] && !p[1] && !p[2] && p[3] == 1) return p;
    return demo_end;
}

/* So many pictures of the clip, over and over: seen, or as fast as they can be decoded. */
static int demo_play(struct session *s, struct c703_cedar *cedar, unsigned wanted, bool seen, unsigned *pictures) {
    bool configured = false;
    for (*pictures = 0; *pictures < wanted;) {
        const uint8_t *settings_unit = NULL;
        for (const uint8_t *p = demo_start, *next; p < demo_end && *pictures < wanted; p = next) {
            next = next_unit(p);
            const unsigned type = p[4] & 31u;
            if (type == 7) settings_unit = p;
            if (type != 1 && type != 5) continue;
            if (type == 5 && settings_unit && !configured) {
                if (c703_cedar_input(cedar, C703_SCREEN_CONFIG, false, 0, settings_unit, (size_t)(p - settings_unit))) return -1;
                configured = true;
            }
            struct timespec t;
            (void)clock_gettime(CLOCK_MONOTONIC, &t);
            if (seen) (void)screen_show(s, true);
            if (c703_cedar_input(cedar, C703_SCREEN_FRAME, type == 5,
                    (uint64_t)t.tv_sec * 1000000000u + (uint64_t)t.tv_nsec, p, (size_t)(next - p))) return -1;
            ++*pictures;
            if (pause_ms(seen ? DEMO_MS : 0)) return 0;
        }
    }
    return 0;
}

/* The clip through this dash's own decoder, unseen. The last picture must be the one that was
 * encoded, to the bit: decoding leaves nothing to taste. */
static bool probe_picture(struct session *s, struct c703_cedar *cedar) {
    uint8_t data[sizeof(struct measure) + 1];
    struct measure m = {0};
    unsigned pictures;
    const bool played = !demo_play(s, cedar, DEMO_PICTURES, false, &pictures) &&
                        file_read(MEASURE_FILE, data, sizeof(data)) == sizeof(m);
    if (played) memcpy(&m, data, sizeof(m));
    (void)unlink(MEASURE_FILE);
    const bool right = played && m.pictures == DEMO_PICTURES && m.sum == DEMO_SUM;
    printf("PICTURE %s", right ? "ok" : played ? "wrong" : "none\n");
    if (played) printf(" %u of %dx%d at %d,%d format %d stride %d rows %d matrix %d range %d sum %08x decode %u us colours %u us\n",
                       m.pictures, m.width, m.height, m.left, m.top, m.format, m.stride, m.rows, m.matrix, m.full_range,
                       m.sum, m.decode_us, m.colours_us);
    else screen_error();
    return right;
}

static int cmd_probe(struct settings *s) {
    unsigned missing = 0;
    struct hotspot hotspot;
    const char *error = hotspot_read(&hotspot);
    printf("HOTSPOT %s\n", error ? error : "ok");
    missing += error != NULL;
    sodium_memzero(&hotspot, sizeof(hotspot));

    int fd;
    struct termios saved;
    error = chip_open(&fd, &saved);
    if (!error) {
        struct command version = {.code = 0x1001}, address = {.code = 0x1009};
        if (chip_ask(fd, &version) && version.size >= 8 && chip_ask(fd, &address) && address.size >= 6)
            printf("BLUETOOTH ok hci %u maker %u address %02X:%02X:%02X:%02X:%02X:%02X\n", version.reply[0],
                   version.reply[4] | (unsigned)version.reply[5] << 8, address.reply[5], address.reply[4],
                   address.reply[3], address.reply[2], address.reply[1], address.reply[0]);
        else error = "BLUETOOTH_ANSWER";
        chip_close(fd, &saved);
    }
    if (error) printf("BLUETOOTH %s\n", error);
    missing += error != NULL;

    fd = open("/dev/disp", O_RDWR | O_CLOEXEC);
    struct disp_layer on[DISP_CHANNELS * DISP_LAYERS];
    const int count = fd < 0 ? 0 : disp_all(fd, on);
    for (int i = 0; i < count; ++i) {
        const struct disp_layer *l = &on[i];
        printf("LAYER %u.%u z %u alpha %u/%u at %d,%d %dx%d size %ux%u format 0x%x\n", l->channel, l->layer, l->zorder, l->alpha_mode,
               l->alpha_value, l->win[0], l->win[1], l->win[2], l->win[3], l->size[0][0], l->size[0][1], l->format);
    }
    printf("AREA %d,%d %dx%d\n", s->area.x, s->area.y, s->area.w, s->area.h);
    struct disp_place place;
    const enum disp_answer answer = fd < 0 ? DISP_SILENT : disp_find_place(fd, &s->area, NULL, &place);
    error = answer == DISP_OK ? screen_try(fd, &place, &s->area) : disp_answer_name(answer);
    if (error) printf("SCREEN %s\n", error);
    else printf("SCREEN ok channel %u z %u\n", place.channel, place.zorder);
    missing += error != NULL;
    if (fd >= 0) close(fd);

    struct session session = {.settings = s, .screen_link = -1, .link_mutex = PTHREAD_MUTEX_INITIALIZER, .stop_fd = stop_pipe[0]};
    (void)setenv(MEASURE_ENV, MEASURE_FILE, 1);
    struct c703_cedar *cedar = screen_open(&session);
    (void)unsetenv(MEASURE_ENV);
    printf("DECODER %s\n", cedar ? "ok" : "failed");
    if (cedar) {
        missing += !probe_picture(&session, cedar);
        screen_close(&session, cedar);
    } else { screen_error(); ++missing; }

    static struct identity id;
    printf("MFI %s\n", identity_open(&id, MFI_DIR) ? "ok" : access(MFI_DIR "/key.pem", F_OK) ? "none" : "unusable");
    c703_mfi_v3_close(&id.signer);
    if (missing) printf("FAIL %u missing\n", missing);
    else puts("OK");
    return missing ? 1 : 0;
}

static int cmd_demo(struct settings *s, int seconds) {
    if (seconds < 1 || seconds > 60) seconds = 8;
    struct session session = {.settings = s, .picture = true, .screen_link = -1, .link_mutex = PTHREAD_MUTEX_INITIALIZER,
                              .stop_fd = stop_pipe[0]};
    struct c703_cedar *cedar = screen_open(&session);
    if (!cedar) {
        screen_error();
        puts("FAIL decoder");
        return 1;
    }
    unsigned pictures;
    const int result = demo_play(&session, cedar, (unsigned)seconds * 1000u / DEMO_MS, true, &pictures);
    screen_close(&session, cedar);
    if (result) screen_error();
    printf("SHOWN %u\n", pictures);
    puts(result ? "FAIL picture" : session.decoded ? "OK" : "FAIL no picture");
    return result || !session.decoded ? 1 : 0;
}

/* Before it is installed: a key that belongs to one certificate of the bag. Whether Apple knows
 * them only a phone can say. */
static int cmd_mfi(const char *folder) {
    static struct identity id;
    const bool ok = identity_open(&id, folder);
    c703_mfi_v3_close(&id.signer);
    puts(ok ? "OK" : "FAIL badmfi");
    return ok ? 0 : 1;
}

/* ---- run ---- */

static void on_status(void *context, c703_wireless_state state, uint32_t number) {
    static const char *const stages[] = {"BLUETOOTH", "CONFIRM", "WAIT_WIFI", "CONTROL", "WIFI_IAP2", "ENDED",
                                         "IAP2_READY", "AUTHENTICATED"};
    struct session *s = context;
    if (state == C703_WIRELESS_WAIT_WIFI && number) {
        unsigned joined, reached;
        hotspot_devices(&joined, &reached);
        note("ASKED again %u, on the hotspot %u, spoken to %u", (unsigned)number, joined, reached);
        guide(s, s->allowed ? GUIDE_CALLING : GUIDE_ALLOW);
        return;
    }
    /* A new phone is still being looked for until it asks its owner about the number, and then it
     * waits for them. The dash's own yes changes neither. */
    if (state == C703_WIRELESS_BLUETOOTH && !s->known) return;
    /* The iAP2 link over Wi-Fi may come up after the first picture, and no other may follow soon. */
    if (state == C703_WIRELESS_ENDED || s->decoded) note("STAGE %s", stages[state]);
    else say(s, stages[state]);
}

/* The phone shows the number and asks its owner; only the dash's side is answered for them. */
static int on_confirm(void *context, uint32_t number) { (void)context; (void)number; return 1; }

static void on_session_end(void *context, enum c703_session_stop_reason reason, int result) {
    struct session *s = context;
    note("SESSION %s %d", c703_session_stop_name(reason), result);
    (void)c703_gt_status_session(s->status, c703_session_stop_name(reason), result);
    if (reason == C703_SESSION_STOP_NO_PICTURE) ++s->blanks;
    screen_ended(s);
}

static pid_t mdnsd_pid;

static bool mdnsd_ready(const char *path) {
    struct stat st;
    if (mdnsd_pid > 0 && waitpid(mdnsd_pid, NULL, WNOHANG)) mdnsd_pid = 0;
    if (mdnsd_pid > 0 && !stat(MDNS_SOCKET, &st)) return true;
    if (setenv("DNSSD_UDS_PATH", MDNS_SOCKET, 1)) return false;
    if (mdnsd_pid <= 0) {
        (void)unlink(MDNS_SOCKET);
        mdnsd_pid = fork();
        if (!mdnsd_pid) {
            (void)prctl(PR_SET_PDEATHSIG, SIGTERM);
            const int null = open("/dev/null", O_RDWR);
            for (int i = 0; i < 3; ++i) (void)dup2(null, i);
            /* It makes its socket in the folder it is started in. */
            if (!chdir(RUN_DIR)) execl(path, "mdnsd", "-debug", (char *)NULL);
            _exit(127);
        }
    }
    for (int i = 0; i < 50 && mdnsd_pid > 0; ++i) {
        if (!stat(MDNS_SOCKET, &st)) return true;
        if (pause_ms(100)) return false;
    }
    return false;
}

static void uuid_for(char text[37], const uint8_t address[6]) {
    uint8_t hash[crypto_hash_sha256_BYTES];
    crypto_hash_sha256(hash, address, 6);
    hash[6] = (uint8_t)((hash[6] & 0x0f) | 0x80); /* UUIDv8, the same every time on one dash */
    hash[8] = (uint8_t)((hash[8] & 0x3f) | 0x80);
    char hex[33];
    sodium_bin2hex(hex, sizeof(hex), hash, 16);
    (void)snprintf(text, 37, "%.8s-%.4s-%.4s-%.4s-%.12s", hex, hex + 8, hex + 12, hex + 16, hex + 20);
}

/* ---- the phone ---- */

/* A pairing belongs to one phone, one dash and one identity; for others, or if it is damaged, it
 * is of no use and a new one is begun. */
static bool pairing_open(struct pairing *p, const c703_mfi_identity *id) {
    uint8_t phone[6];
    for (size_t i = 0; i < 6; ++i) phone[i] = p->phone[5 - i];
    if (c703_gt_pair_open(&p->pair, PAIR_DIR, phone, p->local, id->certificate, id->size)) return true;
    DIR *dir = opendir(PAIR_DIR);
    for (struct dirent *e; dir && (e = readdir(dir));)
        if (e->d_name[0] != '.') (void)unlinkat(dirfd(dir), e->d_name, 0);
    if (dir) closedir(dir);
    return c703_gt_pair_open(&p->pair, PAIR_DIR, phone, p->local, id->certificate, id->size);
}

/* As soon as the two are paired: the ignition may go off at any time after it. */
static bool pairing_save(void *context, const uint8_t peer[6], const uint8_t key[C703_BT_LINK_KEY_SIZE]) {
    const struct pairing *p = context;
    if (!c703_gt_bt_save(context, peer, key)) return false;
    if (!phone_write(p->local, p->phone)) note("PHONE cannot be written");
    return true;
}

/* The phone that was paired before, if the pairing is still good. */
static bool pairing_known(struct pairing *p, const c703_mfi_identity *id) {
    if (!phone_read(p->local, p->phone) || !pairing_open(p, id)) return false;
    if (p->pair.record.have_bond) return true;
    c703_gt_pair_close(&p->pair);
    return false;
}

static unsigned refusals_of(const struct session *s, const uint8_t phone[6]) {
    unsigned n = 0;
    for (unsigned i = 0; i < s->refusals; ++i) n += !memcmp(s->refused[i], phone, 6);
    return n;
}

/* The page is open, and was not closed since the search began. */
struct looking { const struct dash *dash; int entered; time_t end; /* 0: none */ };

static bool still_wanted(void *context) {
    const struct looking *l = context;
    return atomic_load(&l->dash->visible) && atomic_load(&l->dash->entered) == l->entered && (!l->end || uptime() < l->end);
}

/* The known phone did not come when it was called. One that has lost the pairing never will, until its
 * owner chooses the dash in the app's list; so for some seconds it can be found, and may call. */
static void phone_listen(struct session *s, const struct pairing *p, int *calling, struct termios *settings) {
    int fd;
    struct termios saved;
    struct c703_gt_discovery found;
    struct looking looking = {&s->settings->dash, atomic_load(&s->settings->dash.entered), uptime() + s->listen_s};
    const struct c703_gt_search search = {.name = "ZONTES", .listen_only = true, .from = p->phone,
                                          .wanted = still_wanted, .context = &looking};
    if (chip_open(&fd, &saved)) return;
    say(s, "BLUETOOTH");
    if (c703_gt_discover(fd, stop_pipe[0], &search, &found) || !found.called) {
        chip_close(fd, &saved);
        return;
    }
    note("PHONE calls again");
    *calling = fd;
    *settings = saved;
}

/* As long as the page is open. A phone can be found only while its Bluetooth settings are open. But it
 * can find the dash all this time: chosen in the app's list, it calls. Then the port stays open, in
 * *calling, because a reset would lose the call. Of several that are found: the one that said no
 * least often, then the nearest. After too many a no the dash asks nobody, but takes a call.
 * NULL, or why there is none. */
static const char *phone_find(struct session *s, struct pairing *p, int *calling, struct termios *settings) {
    int fd;
    struct termios saved;
    struct c703_gt_discovery found;
    struct looking looking = {&s->settings->dash, atomic_load(&s->settings->dash.entered), 0};
    const struct c703_gt_search search = {.name = "ZONTES", .listen_first = s->asked, .listen_only = s->refusals == REFUSALS,
                                          .wanted = still_wanted, .context = &looking};
    const char *error = chip_open(&fd, &saved);
    if (error) return error;
    if (!search.listen_only) say(s, "SEARCH");
    s->asked = false;
    const int rc = c703_gt_discover(fd, stop_pipe[0], &search, &found);
    if (!rc && found.called) {
        note("PHONE calls, after %u searches", found.searches);
        s->refusals = 0;        /* its owner wants it now */
        memcpy(p->local, found.local, 6);
        memcpy(p->phone, found.phones[0].address, 6);
        *calling = fd;
        *settings = saved;
        return NULL;
    }
    chip_close(fd, &saved);
    const struct c703_gt_phone *best = found.phones;
    for (const struct c703_gt_phone *f = best; f < found.phones + found.count; ++f) {
        const unsigned no = refusals_of(s, f->address), least = refusals_of(s, best->address);
        if (no < least || (no == least && f->dbm > best->dbm)) best = f;
    }
    if (rc == C703_LINK_STOPPED) {
        note("SEARCH ended, %u searches", found.searches);
        return "WAIT_PAGE";
    }
    if (rc) note("SEARCH failed %d", rc);
    if (!found.count) return "SEARCH";
    note("PHONES %zu, trying one at %d dBm, after %u searches", found.count, best->dbm, found.searches);
    memcpy(p->local, found.local, 6);
    memcpy(p->phone, best->address, 6);
    return NULL;
}

/* One connection, from Bluetooth to its end. Returns what is missing before it
 * can start, or NULL with the wireless result in *result. */
static const char *connect_once(struct session *s, struct identity *id, uint8_t *screen, int *result) {
    struct settings *set = s->settings;
    struct hotspot hotspot;
    struct pairing p;
    if (!id->signer.key && !identity_open(id, MFI_DIR)) return "NEED_MFI";
    int fd = -1;
    struct termios saved;
    const char *error = hotspot_read(&hotspot);
    if (error) return error;
    if (!mdnsd_ready(set->mdnsd)) return "BONJOUR";
    s->known = pairing_known(&p, &id->signer.identity);
    s->allowed = s->known && p.pair.record.airplay_size;
    if (s->known && s->listen_s && atomic_load(&set->dash.visible)) phone_listen(s, &p, &fd, &saved);
    s->listen_s = 0;
    if (!s->known) {
        if (!atomic_load(&set->dash.visible)) return "WAIT_PAGE";       /* a new one only while its owner looks on */
        if ((error = phone_find(s, &p, &fd, &saved))) return error;
        if (!pairing_open(&p, &id->signer.identity)) {
            if (fd >= 0) chip_close(fd, &saved);
            return "PAIR_FILE";
        }
    }

    char mac[18], uuid[37], name[32];
    mac_format(mac, p.local);
    uuid_for(uuid, p.local);
    (void)snprintf(name, sizeof(name), "ZONTES %02X%02X", p.local[4], p.local[5]);
    const struct c703_hci_bond bond = {&p, c703_gt_bt_lookup, pairing_save, c703_gt_bt_forget};
    const struct c703_hid_source keys = {c703_hid_queue_fd(set->dash.keys), c703_hid_queue_next, set->dash.keys};
    c703_wireless_config w = {
        .bluetooth_bond = &bond,
        .ap_peer = {DASH_WIFI, "/run/hostapd/" DASH_WIFI},
        .accessory = {.name = name, .model = "ZT368G", .manufacturer = "ZONTES", .firmware = "1.0",
                      .serial = mac, .hardware = "ZT368G", .language = "en"},
        .wifi = {hotspot.ssid, hotspot.passphrase, (uint8_t)hotspot.channel, 2, hotspot.bssid},
        .setup_ms = SETUP_MS,
        .dns_sd_client = &c703_bonjour_client,
        .status = on_status, .confirmation = on_confirm, .ui = s,
    };
    memcpy(w.accessory.bluetooth_address, p.local, 6);
    memcpy(w.bluetooth_peer, p.pair.peer, 6);
    const bool etc = settings_etc(set);
    const int width = etc ? ETC_AREA.w : set->width, height = etc ? ETC_AREA.h : set->height;
    const c703_info info = {
        .device_id = mac, .source_version = "950.7.1", .features = carplay_features, .hid_knob = true,
        .display = {{0, 0, width, height}, (unsigned)(179 * width / 1280), (unsigned)(101 * height / 720), 30, uuid},
    };
    uint8_t *plist = NULL;
    size_t plist_size = 0;
    const bool calls = fd >= 0;
    w.bluetooth_calls = calls;
    struct c703_cedar *cedar = NULL;
    if (c703_info_build(&info, &w.accessory, &plist, &plist_size)) error = "SETTINGS";
    if (!error && !calls) error = chip_open(&fd, &saved);
    else if (error && calls) chip_close(fd, &saved);
    if (!error && !(cedar = screen_open(s))) {
        screen_error();
        chip_close(fd, &saved);
        error = "DECODER";
    }
    if (!error) {
        (void)screen_show(s, atomic_load(&set->dash.visible));
        w.session = (struct c703_session_config){
            .receiver_id = (const uint8_t *)p.pair.receiver_id, .receiver_id_size = sizeof(p.pair.receiver_id) - 1,
            .signing_key = p.pair.signing_key, .lookup = c703_gt_air_lookup, .save = c703_gt_air_save,
            .pair_context = &p, .setup_pin = "3939", .info_plist = plist, .info_plist_size = plist_size,
            .screen_buffer = screen, .screen_capacity = C703_SCREEN_MAX_BODY,
            .on_screen = c703_cedar_input, .screen_context = cedar,
            .take_keyframe_request = c703_cedar_keyframe_requested, .screen_seen = c703_cedar_seen,
            .screen_ended = screen_ended,
            .hid = &keys, .handshake_ms = 30000, .idle_ms = 10000, .mfi = &id->signer.identity,
            .on_stop = on_session_end, .stop_context = s,
        };
        (void)inet_pton(AF_INET, DASH_IP, &w.session.local);
        const bool bonded = p.pair.record.have_bond;
        *result = c703_wireless_run_h4(&w, fd, s->stop_fd);
        s->forgotten = bonded && !p.pair.record.have_bond;
        (void)c703_gt_status_wireless(s->status, *result);
        note("WIRELESS %d", *result);
        chip_close(fd, &saved);
        screen_close(s, cedar);
        /* A phone without the service of CarPlay, that never had a session: no iPhone. */
        const bool stranger = *result == C703_SDP_NO_SERVICE && !p.pair.record.airplay_size;
        if (stranger) (void)unlink(PHONE_FILE);
        if ((stranger || (*result == C703_HCI_DENIED && !s->forgotten)) && s->refusals < REFUSALS)
            memcpy(s->refused[s->refusals++], p.phone, 6);
    }
    c703_gt_pair_close(&p.pair);
    c703_info_free(plist);
    sodium_memzero(&hotspot, sizeof(hotspot));
    return error;
}

static void *read_dash(void *context) {
    struct session *s = context;
    dash_run(&s->settings->dash, stop_pipe[0]);
    (void)eventfd_write(s->stop_fd, 1);
    return NULL;
}

/* What the phone, or its owner, said no to; asking again would only annoy. NULL: nothing. */
static const char *refused(const struct session *s, int result) {
    return result == C703_MFI_DENIED ? "MFI_REFUSED" : result == C703_BOOT_REJECTED ? "REFUSED" :
           s->refusals == REFUSALS ? "PAIRING_REFUSED" : NULL;
}

/* Opening the page ends the wait. True when it is time to end. */
static bool rest(const struct dash *dash, int opened, int ms) {
    do {
        if (pause_ms(200)) return true;
        ms -= 200;
    } while (ms > 0 && atomic_load(&dash->entered) == opened);
    return false;
}

/* How long to wait after a connection that did not come up. The chip is the one of the hotspot too,
 * so after some minutes without a phone it is left alone more. */
static int next_wait_ms(const struct session *s, int result, int before, time_t trying) {
    if (s->decoded || s->forgotten) return 1000;
    /* A phone that is here and hung up by itself, as an iPhone does while it is not ready yet. */
    if (result == C703_LINK_STOPPED && s->known && trying < 180) return 1000;
    if (s->refusals) return 5000;
    const int most = trying < 180 ? 4000 : atomic_load(&s->settings->dash.visible) ? 16000 : 60000;
    return before * 2 < 1000 ? 1000 : before * 2 < most ? before * 2 : most;
}

static int cmd_run(struct settings *s, int guide_link) {
    static struct identity id;
    struct c703_gt_status status;
    struct session session = {.settings = s, .status = &status, .screen_link = -1, .guide_link = guide_link,
                              .link_mutex = PTHREAD_MUTEX_INITIALIZER,
                              .stop_fd = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC)};
    uint8_t *screen = malloc(C703_SCREEN_MAX_BODY);
    struct dash *dash = &s->dash;
    dash->keys = c703_hid_queue_new();
    dash->changed = page_changed;
    dash->context = &session;
    pthread_t reader;
    if (!screen || !dash->keys || session.stop_fd < 0 || c703_gt_status_init(&status, C703_RAM_LOG_STATUS) ||
        pthread_create(&reader, NULL, read_dash, &session)) {
        puts("FAIL start");
        return 1;
    }
    /* A new phone is looked for only while the rider has the Connection page open. One that was here
     * before is called from the start. Once connected it stays so on the other pages, hidden. */
    const char *no = NULL;      /* what was refused since the page was opened */
    int opened = 0, wait = 0;
    time_t since = uptime();
    while (!rest(dash, opened, wait)) {
        const char *missing = !atomic_load(&dash->connected) ? "NO_KEY_READER" :
                              !atomic_load(&dash->visible) && access(PHONE_FILE, F_OK) ? "WAIT_PAGE" : NULL;
        const int entered = atomic_load(&dash->entered);
        if (!missing && opened != entered) {
            opened = entered;
            since = uptime();
            session.refusals = 0;
            no = NULL;
        }
        const bool known = !access(PHONE_FILE, F_OK);
        if (missing || no) {
            say(&session, missing ? missing : no);
            wait = 0;
            if (missing || known || session.refusals < REFUSALS) continue;      /* or a phone may still call */
        }
        eventfd_t end;
        (void)eventfd_read(session.stop_fd, &end);   /* that of the connection before; */
        if (pause_ms(0)) break;                      /* after a stop there is none */
        session.decoded = session.forgotten = false;
        int result = 0;
        missing = connect_once(&session, &id, screen, &result);
        const time_t trying = uptime() - since;
        if (missing) {
            say(&session, missing);
            wait = !strcmp(missing, "WAIT_PAGE") ? 1000 : strcmp(missing, "SEARCH") ? 3000 : trying < 180 ? 1000 : 16000;
            continue;
        }
        session.said = NULL;
        if (atomic_load(&session.screen_lost)) {
            note("SCREEN lost");
            wait = 3000;
            continue;
        }
        if (session.decoded) since = uptime();
        if (session.blanks >= BLANKS) {
            say(&session, "NO_PICTURE");
            wait = BLANK_WAIT_MS;
            continue;
        }
        no = refused(&session, result);
        wait = next_wait_ms(&session, result, wait, trying);
        if (access(PHONE_FILE, F_OK)) {     /* a new one: the wait is one in which it can call */
            session.asked = true;
            wait = 0;
        } else if (atomic_load(&dash->visible) && !session.decoded &&
                   (result == C703_HCI_FAILED || result == C703_HCI_DENIED || result == C703_HCI_TIMEOUT)) {
            session.listen_s = wait > LISTEN_S * 1000 ? wait / 1000 : LISTEN_S;
            wait = 0;
        }
    }
    pthread_join(reader, NULL);
    if (mdnsd_pid > 0) {
        (void)kill(mdnsd_pid, SIGTERM);
        (void)waitpid(mdnsd_pid, NULL, 0);
    }
    guide(&session, GUIDE_NONE);
    c703_hid_queue_free(dash->keys);
    c703_mfi_v3_close(&id.signer);
    c703_gt_status_destroy(&status);
    free(screen);
    puts("OK");
    return 0;
}

/* The words on the page, as the receiver orders them, until it has ended. An order holds for some
 * seconds: words must not outlive a receiver that hangs. */
static void guide_follow(const struct settings *s, int link) {
    struct guide g;
    note("GUIDE %s", guide_open(&g, GUIDE_FILE, &s->area) ? "ok" : "none");
    uint8_t order = GUIDE_NONE;
    for (struct timespec heard = {0}, now;;) {
        struct pollfd p = {link, POLLIN, 0};
        const int n = poll(&p, 1, order == GUIDE_NONE ? -1 : LINK_AGAIN_MS / 2);
        (void)clock_gettime(CLOCK_MONOTONIC, &now);
        if (n > 0) {
            const ssize_t got = recv(link, &order, 1, 0);
            if (!got || (got < 0 && errno != EINTR)) break;
            heard = now;
        } else if (now.tv_sec - heard.tv_sec > LINK_HOLDS_MS / 1000) order = GUIDE_NONE;
        guide_show(&g, order <= GUIDE_MESSAGES ? (enum guide_message)order : GUIDE_NONE);
    }
    guide_close(&g);
}

/* The receiver as a child of a process that only shows its words: if it crashes, its picture goes
 * and it is started again. Both end when they are asked to, since they share stop_pipe. */
static int cmd_guard(struct settings *s) {
    dated = true;
    for (int wait = 3;; wait = wait < 60 ? wait * 2 : 60) {
        disp_off_noted();
        (void)fflush(stdout);
        int link[2];
        if (socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, link)) return 1;
        const pid_t child = fork();
        if (!child) {
            (void)prctl(PR_SET_PDEATHSIG, SIGTERM);
            close(link[0]);
            return cmd_run(s, link[1]);
        }
        close(link[1]);
        if (child > 0) guide_follow(s, link[0]);
        close(link[0]);
        int status = 0;
        while (child > 0 && waitpid(child, &status, 0) < 0 && errno == EINTR) {}
        disp_off_noted();
        if (child < 0 || !WIFSIGNALED(status)) return child < 0 ? 1 : WEXITSTATUS(status);
        note("CRASHED signal %d", WTERMSIG(status));
        if (pause_ms(wait * 1000)) return 0;
    }
}

int main(int argc, char **argv) {
    static struct settings s = {.worker = "/usr/bin/worker368", .mdnsd = "/usr/bin/mdnsd368"};
    const char *file = NULL;
    dash_defaults(&s.dash);
    s.dash.others_file = BUTTONS_FILE;
    s.dash.others = !access(BUTTONS_FILE, F_OK);
    int option;
    while ((option = getopt(argc, argv, "c:w:m:")) != -1) {
        if (option == 'c') file = optarg;
        else if (option == 'w') s.worker = optarg;
        else if (option == 'm') s.mdnsd = optarg;
        else return 2;
    }
    const char *command = argc > optind ? argv[optind] : "", *argument = argc > optind + 1 ? argv[optind + 1] : "";
    (void)setvbuf(stdout, NULL, _IOLBF, 0);
    if (!settings_read(&s, file ? file : "/etc/carplay368.conf", file != NULL)) {
        puts("FAIL settings");
        return 1;
    }
    settings_screen(&s);
    struct sigaction action = {.sa_handler = on_signal};
    if (sodium_init() < 0 || pipe2(stop_pipe, O_NONBLOCK | O_CLOEXEC) || signal(SIGPIPE, SIG_IGN) == SIG_ERR ||
        sigaction(SIGINT, &action, NULL) || sigaction(SIGTERM, &action, NULL) || sigaction(SIGHUP, &action, NULL) ||
        (mkdir(RUN_DIR, 0700) && errno != EEXIST)) {
        puts("FAIL start");
        return 1;
    }
    if (!strcmp(command, "probe")) return cmd_probe(&s);
    if (!strcmp(command, "demo")) return cmd_demo(&s, atoi(argument));
    if (!strcmp(command, "clear")) { disp_off_noted(); puts("OK"); return 0; }
    if (!strcmp(command, "mfi")) return cmd_mfi(argument);
    /* Before the Launcher and DVR when all four processors are busy: a late picture is one the rider sees. */
    if (!strcmp(command, "run")) (void)setpriority(PRIO_PROCESS, 0, -5);
    if (strcmp(command, "run")) {
        fputs("usage: rx368 [-c file] [-w worker368] [-m mdnsd] probe|demo|mfi <folder>|run|clear\n", stderr);
        return 2;
    }
    if ((mkdir(DATA_DIR, 0700) && errno != EEXIST) || (mkdir(PAIR_DIR, 0700) && errno != EEXIST)) {
        puts("FAIL cannot write " DATA_DIR);
        return 1;
    }
    return cmd_guard(&s);
}
