/* SPDX-License-Identifier: GPL-3.0-only */
/* rx368: wireless CarPlay on the ZONTES 368G's own dash.
 *
 * Derived from src/gt_trial.c of evoking6/zontes-carplay (the 703T receiver),
 * with that project's Bluetooth, iAP2, AirPlay and video modules in ../receiver
 * (what was changed in them: ../../NOTICE.md). What is different on the 368G:
 *   - the Launcher is not restarted, replaced or loaded into. The picture is a
 *     layer of its own over the dashboard (worker368), only on the Connection page;
 *   - page and keys come from zt_keyd, which only reads;
 *   - the phone is chosen from the Smart Auto app, not on a terminal.
 *
 * NO PICTURE ON A REAL BIKE YET. "probe" finds out what the dash has.
 *
 *   rx368 probe           what this dash has; changes nothing
 *   rx368 demo [seconds]  a moving test picture on the screen, no phone needed
 *   rx368 mfi <folder>    can the identity in this folder be used?
 *   rx368 scan            phones in Bluetooth range: "PHONE <address> <name>"
 *   rx368 use <address>   use this phone (from the last scan)
 *   rx368 run             the receiver
 *   rx368 clear           take a picture left on the screen off
 *     -c file  settings (default /etc/carplay368.conf); -w path  worker368
 *     -m path  mdnsd
 * Results are lines; the last is "OK" or "FAIL <why>".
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
#include "c703_wireless.h"
#include "dash368.h"
#include "demo_sum.h"
#include "disp368.h"
#include "hotspot368.h"
#include "link368.h"

#include <arpa/inet.h>
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <openssl/pem.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <sodium.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/eventfd.h>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <termios.h>
#include <time.h>
#include <unistd.h>

#define UART "/dev/ttyS1"
#define DATA_DIR "/data/carplay368"
#define SCAN_FILE DATA_DIR "/scan"
#define PHONE_FILE DATA_DIR "/phone"
#define PAIR_DIR DATA_DIR "/pair"
#define MFI_DIR DATA_DIR "/mfi"             /* certificate.p7b and key.pem */
#define MDNS_SOCKET RUN_DIR "/dnssd.sock"

/* As upstream: discovery and a video-only /info. The sound stays on the phone
 * and the rider's own headset. */
static const uint64_t carplay_features = UINT64_C(0x615653aee2) & ~UINT64_C(0x10004540a00);

struct settings {
    struct disp_rect area;
    const char *worker, *mdnsd;
    struct dash dash;
};

struct identity {
    uint8_t certificate[C703_MFI_V3_CERT_MAX];
    c703_mfi_v3 signer;
};

struct session {
    struct settings *settings;
    struct c703_gt_status *status;
    int screen_link;            /* to worker368, -1 when there is none */
    pthread_mutex_t link_mutex;
    int stop_fd;                /* readable: the picture process and the connection are to end */
    atomic_bool screen_lost;    /* worker368 is gone, though nobody asked it to end */
    bool decoded, forgotten;    /* forgotten: the phone no longer has the pairing */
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

/* "<dash address> <phone address>" */
static bool phone_read(uint8_t local[6], uint8_t phone[6]) {
    char text[64] = "", a[18], b[18];
    return file_read(PHONE_FILE, (uint8_t *)text, sizeof(text) - 1) > 0 && sscanf(text, "%17s %17s", a, b) == 2 &&
           mac_parse(a, local) && mac_parse(b, phone);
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
    const char order = visible ? LINK_SHOW : LINK_HIDE;
    pthread_mutex_lock(&s->link_mutex);
    const bool there = s->screen_link < 0 || send(s->screen_link, &order, 1, MSG_NOSIGNAL | MSG_DONTWAIT) == 1 ||
                       errno == EAGAIN || errno == EINTR;
    pthread_mutex_unlock(&s->link_mutex);
    return there;
}

/* At once when the page changes, and every second. */
static void page_changed(void *context, bool visible) {
    struct session *s = context;
    if (!screen_show(s, visible) && !atomic_exchange(&s->screen_lost, true)) {
        disp_off_noted();       /* the phone may not send another picture for minutes */
        (void)eventfd_write(s->stop_fd, 1);
    }
    if (visible) return;
    /* worker368 takes the picture off within some milliseconds. If it hangs, this does: the
     * speed must not stay covered. */
    for (int i = 0; i < 25 && !access(LAYER_FILE, F_OK); ++i) (void)poll(NULL, 0, 10);
    disp_off_noted();
}

static void first_picture(void *context, int width, int height) {
    struct session *s = context;
    if (!s->decoded) printf("PICTURE %d %d\n", width, height);
    s->decoded = true;
    if (s->status) (void)c703_gt_status_stage(s->status, "PICTURE");
}

static struct c703_cedar *screen_open(struct session *s) {
    int link[2];
    char area[64];
    const struct disp_rect r = s->settings->area;
    (void)snprintf(area, sizeof(area), "%d,%d,%d,%d", r.x, r.y, r.w, r.h);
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
    return cedar;
}

static void screen_close(struct session *s, struct c703_cedar *cedar) {
    pthread_mutex_lock(&s->link_mutex);
    if (s->screen_link >= 0) close(s->screen_link);
    s->screen_link = -1;
    pthread_mutex_unlock(&s->link_mutex);
    c703_cedar_free(cedar);
    disp_off_noted();          /* only if worker368 was killed */
}

static void screen_error(void) {
    char text[512] = "";
    if (file_read(C703_RAM_LOG_CEDAR, (uint8_t *)text, sizeof(text) - 1) > 0) printf("SCREEN %s", text);
}

/* ---- probe, demo, scan, use ---- */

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
    for (unsigned c = 0; fd >= 0 && c < DISP_CHANNELS; ++c)
        for (unsigned n = 0; n < DISP_LAYERS; ++n) {
            struct disp_layer l;
            if (disp_get(fd, c, n, &l) != 1 || !l.enable) continue;
            printf("LAYER %u.%u z %u alpha %u/%u at %d,%d %dx%d size %ux%u format 0x%x\n", c, n, l.zorder, l.alpha_mode,
                   l.alpha_value, l.win[0], l.win[1], l.win[2], l.win[3], l.size[0][0], l.size[0][1], l.format);
        }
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
    struct session session = {.settings = s, .screen_link = -1, .link_mutex = PTHREAD_MUTEX_INITIALIZER, .stop_fd = stop_pipe[0]};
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

static int cmd_scan(void) {
    int fd;
    struct termios saved;
    const char *error = chip_open(&fd, &saved);
    if (error) {
        printf("FAIL %s\n", error);
        return 1;
    }
    struct c703_gt_discovery found = {0};
    const int rc = c703_gt_discover(fd, &found);
    chip_close(fd, &saved);
    if (rc) {
        printf("FAIL scan %d\n", rc);
        return 1;
    }
    char text[C703_GT_PHONE_MAX * 40 + 32], mac[18];
    mac_format(mac, found.local);
    int used = snprintf(text, sizeof(text), "%s\n", mac);
    for (size_t i = 0; i < found.count; ++i) {
        char *name = found.phones[i].name;
        for (char *c = name; *c; ++c)
            if ((unsigned char)*c < 32 || *c == 127) *c = ' ';
        mac_format(mac, found.phones[i].address);
        printf("PHONE %s %s\n", mac, name);
        used += snprintf(text + used, sizeof(text) - (size_t)used, "%s\n", mac);
    }
    if (!file_write(SCAN_FILE, text)) {
        puts("FAIL cannot write " DATA_DIR);
        return 1;
    }
    puts("OK");
    return 0;
}

/* Only a phone the last scan saw: a mistyped address would be tried for ever. */
static int cmd_use(const char *address) {
    char text[1024] = "", line[64];
    uint8_t mac[6];
    if (!mac_parse(address, mac) || file_read(SCAN_FILE, (uint8_t *)text, sizeof(text) - 1) <= 0 ||
        strlen(text) < 18 || !strstr(text + 18, address)) {
        puts("FAIL not in the last scan");
        return 1;
    }
    (void)snprintf(line, sizeof(line), "%.17s %s\n", text, address);
    const bool ok = file_write(PHONE_FILE, line);
    puts(ok ? "OK" : "FAIL cannot write " DATA_DIR);
    return ok ? 0 : 1;
}

/* ---- run ---- */

static void on_status(void *context, c703_wireless_state state, uint32_t number) {
    static const char *const stages[] = {"BLUETOOTH", "CONFIRM", "WAIT_WIFI", "CONTROL", "WIFI_IAP2", "ENDED",
                                         "IAP2_READY", "AUTHENTICATED"};
    struct session *s = context;
    if (state == C703_WIRELESS_CONFIRM_NUMBER) printf("CONFIRM %06u\n", (unsigned)number);
    else printf("STAGE %s\n", stages[state]);
    /* The iAP2 link over Wi-Fi may come up after the first picture, and no other may follow soon. */
    if (state != C703_WIRELESS_ENDED && !s->decoded) (void)c703_gt_status_stage(s->status, stages[state]);
}

/* The rider chose this phone by hand, and the phone shows the number and asks
 * its owner; only the dash's side is answered for them. */
static int on_confirm(void *context, uint32_t number) { (void)context; (void)number; return 1; }

static void on_session_end(void *context, enum c703_session_stop_reason reason, int result) {
    struct session *s = context;
    printf("SESSION %s %d\n", c703_session_stop_name(reason), result);
    (void)c703_gt_status_session(s->status, c703_session_stop_name(reason), result);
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

/* A pairing belongs to one phone, one dash and one identity; for others, or if it is damaged, it
 * is of no use and a new one is begun. */
static bool pair_open(struct c703_gt_pair *pair, const uint8_t phone[6], const uint8_t local[6],
                      const c703_mfi_identity *id) {
    if (c703_gt_pair_open(pair, PAIR_DIR, phone, local, id->certificate, id->size)) return true;
    DIR *dir = opendir(PAIR_DIR);
    for (struct dirent *e; dir && (e = readdir(dir));)
        if (e->d_name[0] != '.') (void)unlinkat(dirfd(dir), e->d_name, 0);
    if (dir) closedir(dir);
    return c703_gt_pair_open(pair, PAIR_DIR, phone, local, id->certificate, id->size);
}

/* One connection, from Bluetooth to its end. Returns what is missing before it
 * can start, or NULL with the wireless result in *result. */
static const char *connect_once(struct session *s, struct identity *id, uint8_t *screen, int *result) {
    struct settings *set = s->settings;
    uint8_t local[6], phone[6];
    struct hotspot hotspot;
    if (!id->signer.key && !identity_open(id, MFI_DIR)) return "NEED_MFI";
    if (!phone_read(local, phone)) return "NEED_PHONE";
    const char *error = hotspot_read(&hotspot);
    if (error) return error;
    if (!mdnsd_ready(set->mdnsd)) return "BONJOUR";

    char mac[18], uuid[37], name[32];
    mac_format(mac, local);
    uuid_for(uuid, local);
    (void)snprintf(name, sizeof(name), "ZONTES %02X%02X", local[4], local[5]);
    c703_wireless_config w = {
        .ap_peer = {DASH_WIFI, "/run/hostapd/" DASH_WIFI},
        .accessory = {.name = name, .model = "ZT368G", .manufacturer = "ZONTES", .firmware = "1.0",
                      .serial = mac, .hardware = "ZT368G", .language = "en"},
        .wifi = {hotspot.ssid, hotspot.passphrase, (uint8_t)hotspot.channel, 2, hotspot.bssid},
        .setup_ms = 60000,
        .dns_sd_client = &c703_bonjour_client,
        .status = on_status, .confirmation = on_confirm, .ui = s,
    };
    memcpy(w.accessory.bluetooth_address, local, 6);
    for (size_t i = 0; i < 6; ++i) w.bluetooth_peer[i] = phone[5 - i];
    const c703_info info = {
        .device_id = mac, .source_version = "950.7.1", .features = carplay_features, .hid_knob = true,
        .display = {{set->area.x, set->area.y, set->area.w, set->area.h}, 179,
                    (unsigned)(101 * set->area.h / 720), 30, uuid},
    };
    uint8_t *plist = NULL;
    size_t plist_size = 0;
    struct c703_gt_pair pair;
    if (c703_info_build(&info, &w.accessory, &plist, &plist_size)) return "SETTINGS";
    if (!pair_open(&pair, w.bluetooth_peer, local, &id->signer.identity)) {
        c703_info_free(plist);
        return "PAIR_FILE";
    }
    const struct c703_hci_bond bond = {&pair, c703_gt_bt_lookup, c703_gt_bt_save, c703_gt_bt_forget};
    const bool bonded = pair.record.have_bond;
    const struct c703_hid_source keys = {c703_hid_queue_fd(set->dash.keys), c703_hid_queue_next, set->dash.keys};
    w.bluetooth_bond = &bond;

    int fd = -1;
    struct termios saved;
    struct c703_cedar *cedar = NULL;
    error = chip_open(&fd, &saved);
    if (!error && !(cedar = screen_open(s))) {
        screen_error();
        chip_close(fd, &saved);
        error = "DECODER";
    }
    if (!error) {
        (void)screen_show(s, atomic_load(&set->dash.visible));
        w.session = (struct c703_session_config){
            .receiver_id = (const uint8_t *)pair.receiver_id, .receiver_id_size = sizeof(pair.receiver_id) - 1,
            .signing_key = pair.signing_key, .lookup = c703_gt_air_lookup, .save = c703_gt_air_save,
            .pair_context = &pair, .setup_pin = "3939", .info_plist = plist, .info_plist_size = plist_size,
            .screen_buffer = screen, .screen_capacity = C703_SCREEN_MAX_BODY,
            .on_screen = c703_cedar_input, .screen_context = cedar,
            .take_keyframe_request = c703_cedar_keyframe_requested, .screen_caught_up = c703_cedar_caught_up,
            .hid = &keys, .handshake_ms = 30000, .idle_ms = 10000, .mfi = &id->signer.identity,
            .on_stop = on_session_end, .stop_context = s,
        };
        (void)inet_pton(AF_INET, DASH_IP, &w.session.local);
        (void)c703_gt_status_stage(s->status, "CONNECTING");
        *result = c703_wireless_run_h4(&w, fd, s->stop_fd);
        s->forgotten = bonded && !pair.record.have_bond;
        (void)c703_gt_status_wireless(s->status, *result);
        chip_close(fd, &saved);
        screen_close(s, cedar);
    }
    c703_gt_pair_close(&pair);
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

/* What the phone, or its owner, said no to. NULL: nothing. */
static const char *refused(int result) {
    return result == C703_HCI_DENIED ? "PAIRING_REFUSED" : result == C703_MFI_DENIED ? "MFI_REFUSED" :
           result == C703_BOOT_REJECTED ? "REFUSED" : NULL;
}

static int cmd_run(struct settings *s) {
    static struct identity id;
    struct c703_gt_status status;
    struct session session = {.settings = s, .status = &status, .screen_link = -1,
                              .link_mutex = PTHREAD_MUTEX_INITIALIZER, .stop_fd = eventfd(0, EFD_NONBLOCK | EFD_CLOEXEC)};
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
    const char *said = NULL;
    unsigned wait = 0;
    /* Looks for the phone only while the rider has the Connection page open;
     * once connected it stays so on the other pages, hidden. */
    while (!pause_ms(wait ? (int)wait * 1000 : 200)) {
        const char *stage = !atomic_load(&dash->connected) ? "NO_KEY_READER" :
                            !atomic_load(&dash->visible) ? "WAIT_PAGE" : NULL;
        int result = 0;
        if (!stage) {
            const int entered = atomic_load(&dash->entered);
            eventfd_t end;
            (void)eventfd_read(session.stop_fd, &end);   /* that of the connection before; */
            if (pause_ms(0)) break;                      /* after a stop there is none */
            session.decoded = session.forgotten = false;
            stage = connect_once(&session, &id, screen, &result);
            if (!stage) {
                printf("WIRELESS %d\n", result);
                said = NULL;
                if (atomic_load(&session.screen_lost)) {
                    puts("SCREEN lost");
                    wait = 3;
                    continue;
                }
                if (refused(result) && !session.forgotten) {
                    /* Asking again would only annoy; opening the page again does. */
                    printf("STAGE %s\n", refused(result));
                    (void)c703_gt_status_stage(&status, refused(result));
                    while (atomic_load(&dash->entered) == entered && !pause_ms(500)) {}
                    wait = 0;
                    continue;
                }
                wait = session.decoded || session.forgotten || !wait ? 1 : wait < 16 ? wait * 2 : 16;
                continue;
            }
            wait = 3;
        } else wait = 0;
        if (!said || strcmp(said, stage)) {
            printf("STAGE %s\n", stage);
            (void)c703_gt_status_stage(&status, stage);
            said = stage;
        }
    }
    pthread_join(reader, NULL);
    if (mdnsd_pid > 0) {
        (void)kill(mdnsd_pid, SIGTERM);
        (void)waitpid(mdnsd_pid, NULL, 0);
    }
    c703_hid_queue_free(dash->keys);
    c703_mfi_v3_close(&id.signer);
    c703_gt_status_destroy(&status);
    free(screen);
    puts("OK");
    return 0;
}

/* The receiver as a child of a process that only waits: if it crashes, its picture goes and it
 * is started again. Both end when they are asked to, since they share stop_pipe. */
static int cmd_guard(struct settings *s) {
    for (int wait = 3;; wait = wait < 60 ? wait * 2 : 60) {
        disp_off_noted();
        (void)fflush(stdout);
        const pid_t child = fork();
        if (!child) {
            (void)prctl(PR_SET_PDEATHSIG, SIGTERM);
            return cmd_run(s);
        }
        int status = 0;
        while (child > 0 && waitpid(child, &status, 0) < 0 && errno == EINTR) {}
        disp_off_noted();
        if (child < 0 || !WIFSIGNALED(status)) return child < 0 ? 1 : WEXITSTATUS(status);
        printf("CRASHED signal %d\n", WTERMSIG(status));
        if (pause_ms(wait * 1000)) return 0;
    }
}

int main(int argc, char **argv) {
    static struct settings s = {.area = {0, 66, 1280, 524}, .worker = "/usr/bin/worker368", .mdnsd = "/usr/bin/mdnsd368"};
    const char *file = NULL;
    dash_defaults(&s.dash);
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
    if (strcmp(command, "scan") && strcmp(command, "use") && strcmp(command, "run")) {
        fputs("usage: rx368 [-c file] [-w worker368] [-m mdnsd] probe|demo|mfi <folder>|scan|use <address>|run|clear\n", stderr);
        return 2;
    }
    if ((mkdir(DATA_DIR, 0700) && errno != EEXIST) || (mkdir(PAIR_DIR, 0700) && errno != EEXIST)) {
        puts("FAIL cannot write " DATA_DIR);
        return 1;
    }
    if (!strcmp(command, "scan")) return cmd_scan();
    if (!strcmp(command, "use")) return cmd_use(argument);
    return cmd_guard(&s);
}
