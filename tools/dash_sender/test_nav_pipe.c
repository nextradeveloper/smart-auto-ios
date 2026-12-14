/* Linux integration check. Run against the built executable on an isolated test host.
 * All connections stay on 127.0.0.1. No SDK or dashboard is required. */
#define _POSIX_C_SOURCE 200809L
#include <arpa/inet.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define CHECK(x) do { if (!(x)) { fprintf(stderr, "failed line %d: %s\n", __LINE__, #x); exit(1); } } while (0)

static void delay(int ms) {
    struct timespec t = {0, ms * 1000000L};
    CHECK(nanosleep(&t, NULL) == 0);
}

static void expect(FILE *stream, const char *line) {
    char buf[96];
    CHECK(fgets(buf, sizeof buf, stream));
    buf[strcspn(buf, "\r\n")] = 0;
    if (strcmp(buf, line)) {
        fprintf(stderr, "Expected %s, received %s\n", line, buf);
        exit(1);
    }
    printf("WIRE %s\n", buf);
}

static int connect_local(void) {
    struct sockaddr_in addr = { .sin_family = AF_INET, .sin_port = htons(7790),
                                .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
    for (int i = 0; i < 80; i++) {
        int fd = socket(AF_INET, SOCK_STREAM, 0);
        CHECK(fd >= 0);
        if (!connect(fd, (struct sockaddr *)&addr, sizeof addr)) return fd;
        close(fd);
        delay(25);
    }
    return -1;
}

static void press(FILE *host, int edges, unsigned *seq, unsigned code, int hold) {
    if (edges) {
        fprintf(host, "EDGE %u %u DOWN\n", ++*seq, code);
        delay(hold ? 760 : 100);
        fprintf(host, "EDGE %u %u UP\n", ++*seq, code);
    } else {
        fprintf(host, "PRESS %u %u %s\n", ++*seq, code, hold ? "LONG" : "SHORT");
    }
}

static void exercise(const char *program, const char *model, int edges) {
    alarm(15);
    int joystick = !strcmp(model, "368G-ETC-2026");
    int in[2];
    CHECK(!pipe(in));
    pid_t child = fork();
    CHECK(child >= 0);
    if (!child) {
        CHECK(dup2(in[0], STDIN_FILENO) >= 0);
        close(in[0]); close(in[1]);
        if (joystick)
            execl(program, program, model, "127.0.0.1", "127.0.0.1", "--controls", "7",
                  "513", "12", "92", "31", "60000", (char *)NULL);
        else
            execl(program, program, model, "127.0.0.1", "127.0.0.1", "--controls", "7", "31", "92", (char *)NULL);
        _exit(127);
    }
    close(in[0]);
    FILE *host = fdopen(in[1], "w");
    CHECK(host);
    setbuf(host, NULL);
    int fd = connect_local();
    CHECK(fd >= 0);
    FILE *phone = fdopen(fd, "r");
    CHECK(phone);
    char line[64];
    snprintf(line, sizeof line, "CONTROLS 1 %s 7", model);
    expect(phone, line);
    expect(phone, "STATUS waiting");
    /* Opposite, deliberately arbitrary identifiers for the same two functions. */
    unsigned mod = !strcmp(model, "368D") ? 31 : 92, set = mod == 31 ? 92 : 31, seq = 0;
    fputs("READY\n", host);
    expect(phone, "STATUS ready");
    press(host, edges, &seq, 777, 0);
    unsigned order[] = {mod, set, 0, 0, 0};
    unsigned directions[] = {60000, 513, 31, 92, 12};
    if (joystick) memcpy(order, directions, sizeof order);
    int count = joystick ? 5 : 2;
    for (int step = 0; step < count * 3; step++) {
        unsigned code = order[step < count * 2 ? step / 2 : step - count * 2];
        press(host, edges, &seq, code, 0);
        snprintf(line, sizeof line, "CONTROL %u SHORT", code);
        expect(phone, line);
    }
    fputs("WAITING\n", host);
    expect(phone, "STATUS waiting");
    press(host, edges, &seq, mod, 0);
    fputs("UNSUPPORTED\n", host);
    expect(phone, "STATUS unsupported");
    fclose(phone);
    delay(80);
    fclose(host);
    int status;
    CHECK(waitpid(child, &status, 0) == child && WIFEXITED(status) && WEXITSTATUS(status) == 0);
    printf("PASS %s %s\n", model, edges ? "EDGE" : "PRESS");
    alarm(0);
}

int main(int argc, char **argv) {
    CHECK(argc == 2);
    setbuf(stdout, NULL);
    for (int edges = 0; edges < 2; edges++) {
        exercise(argv[1], "368D", edges);
        exercise(argv[1], "368K", edges);
        exercise(argv[1], "368G-ETC-2026", edges);
    }
    return 0;
}
