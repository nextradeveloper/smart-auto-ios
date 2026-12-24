/* SPDX-License-Identifier: GPL-3.0-only */
/* The dash's hotspot, read from hostapd. Taken from src/gt_autoprofile.c of
 * evoking6/zontes-carplay; changed for the 368G: the choice of the phone is
 * elsewhere, and the mode of the settings file is not checked (the dash's own
 * files are open to all). */
#define _GNU_SOURCE
#include "hotspot368.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <sodium.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

static const char interface[] = DASH_WIFI;
static const char hostapd_cli[] = "/usr/bin/hostapd_cli";

static ssize_t collect(int fd, char *data, size_t capacity) {
    size_t used = 0;
    while (used < capacity - 1) {
        const ssize_t n = read(fd, data + used, capacity - 1 - used);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) return -1;
        if (!n) {
            data[used] = '\0';
            return (ssize_t)used;
        }
        used += (size_t)n;
    }
    return -1;
}

static bool hostapd_query(const char *command, char *text, size_t capacity) {
    int output[2];
    if (pipe(output)) return false;
    const pid_t child = fork();
    if (!child) {
        close(output[0]);
        if (dup2(output[1], STDOUT_FILENO) < 0) _exit(127);
        close(output[1]);
        execl(hostapd_cli, hostapd_cli, "-p", "/run/hostapd", "-i", interface, command, (char *)NULL);
        _exit(127);
    }
    close(output[1]);
    const ssize_t n = child > 0 ? collect(output[0], text, capacity) : -1;
    close(output[0]);
    if (child < 0) return false;
    int status;
    pid_t finished;
    do { finished = waitpid(child, &status, 0); } while (finished < 0 && errno == EINTR);
    return finished == child && WIFEXITED(status) && WEXITSTATUS(status) == 0 && n >= 0;
}

static bool field(const char *text, const char *key, char *value, size_t capacity) {
    const size_t key_length = strlen(key);
    while (*text) {
        const size_t line = strcspn(text, "\n");
        if (line > key_length && text[key_length] == '=' && !strncmp(text, key, key_length)) {
            const size_t length = line - key_length - 1;
            if (!length || length >= capacity) return false;
            text += key_length + 1;
            for (size_t i = 0; i < length; ++i)
                if ((unsigned char)text[i] < 32 || text[i] == 127) return false;
            memcpy(value, text, length);
            value[length] = '\0';
            return true;
        }
        text += line;
        if (*text) ++text;
    }
    return false;
}

bool mac_parse(const char *text, uint8_t address[6]) {
    if (strlen(text) != 17) return false;
    for (size_t i = 2; i < 17; i += 3)
        if (text[i] != ':') return false;
    size_t bytes;
    return !sodium_hex2bin(address, 6, text, 17, ":", &bytes, NULL) &&
           bytes == 6 && !(address[0] & 1) && !sodium_is_zero(address, 6);
}

void mac_format(char text[18], const uint8_t address[6]) {
    (void)snprintf(text, 18, "%02X:%02X:%02X:%02X:%02X:%02X",
                   address[0], address[1], address[2], address[3], address[4], address[5]);
}

static bool read_status(struct hotspot *hotspot) {
    char output[8192], state[24], bssid[18], channel[12], *end;
    if (!hostapd_query("status", output, sizeof(output)) ||
        !field(output, "state", state, sizeof(state)) || strcmp(state, "ENABLED") ||
        !field(output, "ssid[0]", hotspot->ssid, sizeof(hotspot->ssid)) ||
        !field(output, "bssid[0]", bssid, sizeof(bssid)) || !mac_parse(bssid, hotspot->bssid) ||
        !field(output, "channel", channel, sizeof(channel))) return false;
    const unsigned long parsed = strtoul(channel, &end, 10);
    if (*end || !parsed || parsed > 196) return false;
    hotspot->channel = (unsigned)parsed;
    return true;
}

/* Both native launches and the component fallback place their absolute
 * hostapd .conf path at the end of argv. Read only the matching live BSS. */
static bool read_hostapd_file(const char *process, struct hotspot *hotspot) {
    char path[PATH_MAX], native[PATH_MAX], args[4096];
    (void)snprintf(path, sizeof(path), "%s/exe", process);
    const ssize_t link_size = readlink(path, native, sizeof(native) - 1);
    if (link_size < 0) return false;
    native[link_size] = '\0';
    if (strcmp(native, "/usr/bin/hostapd") && strcmp(native, "/usr/sbin/hostapd")) return false;
    struct stat st;
    if (stat(process, &st) || st.st_uid != 0) return false;
    (void)snprintf(path, sizeof(path), "%s/cmdline", process);
    int fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return false;
    const ssize_t n = collect(fd, args, sizeof(args));
    close(fd);
    if (n <= 1 || args[n - 1] || !args[0]) return false;
    const char *config = args;
    for (const char *arg = args; arg < args + n; arg += strlen(arg) + 1) config = arg;
    if (config == args || config[0] != '/') return false;

    fd = open(config, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
    if (fd < 0) return false;
    char data[8192], iface[16], ssid[33], passphrase[64] = {0};
    const bool ok = !fstat(fd, &st) && S_ISREG(st.st_mode) && st.st_uid == 0 &&
                    collect(fd, data, sizeof(data)) > 0 &&
                    field(data, "interface", iface, sizeof(iface)) && !strcmp(iface, interface) &&
                    field(data, "ssid", ssid, sizeof(ssid)) && !strcmp(ssid, hotspot->ssid) &&
                    field(data, "wpa_passphrase", passphrase, sizeof(passphrase)) && strlen(passphrase) >= 8;
    close(fd);
    if (ok) memcpy(hotspot->passphrase, passphrase, sizeof(passphrase));
    sodium_memzero(passphrase, sizeof(passphrase));
    sodium_memzero(data, sizeof(data));
    return ok;
}

static bool read_passphrase(struct hotspot *hotspot) {
    DIR *proc = opendir("/proc");
    if (!proc) return false;
    bool found = false;
    for (struct dirent *entry; (entry = readdir(proc));) {
        if (!entry->d_name[0] || entry->d_name[strspn(entry->d_name, "0123456789")]) continue;
        char process[sizeof(entry->d_name) + sizeof("/proc/")];
        (void)snprintf(process, sizeof(process), "/proc/%s", entry->d_name);
        if (read_hostapd_file(process, hotspot)) {
            found = true;
            break;
        }
    }
    closedir(proc);
    return found;
}

void hotspot_devices(unsigned *joined, unsigned *reached) {
    *joined = *reached = 0;
    char text[8192], line[256], device[16];
    uint8_t address[6];
    unsigned flags;
    if (hostapd_query("all_sta", text, sizeof(text)))
        for (char *at = text, *end; *at; at = end + (*end != 0)) {   /* an address, then its "key=value" lines */
            end = at + strcspn(at, "\n");
            (void)snprintf(line, sizeof(line), "%.*s", (int)(end - at), at);
            *joined += mac_parse(line, address);
        }
    FILE *arp = fopen("/proc/net/arp", "re");
    while (arp && fgets(line, sizeof(line), arp))
        *reached += sscanf(line, "%*s %*s %x %*s %*s %15s", &flags, device) == 2 && (flags & 2u) && !strcmp(device, interface);
    if (arp) fclose(arp);
}

const char *hotspot_read(struct hotspot *hotspot) {
    memset(hotspot, 0, sizeof(*hotspot));
    if (!read_status(hotspot)) return "HOTSPOT_OFF";
    return read_passphrase(hotspot) ? NULL : "HOTSPOT_PASSWORD";
}
