/*
 * bkclient - tiny native front door for the resident bkd.py daemon.
 *
 * Connects to /tmp/bkd-<uid>-<fnv1a32(cwd)>.sock (well under Darwin's 104
 * byte sun_path limit), auto-spawns scripts/bkd.py on ENOENT/ECONNREFUSED,
 * frames {cwd, argv, env} as length-prefixed JSON, and streams stdout,
 * stderr and the exit code back to the caller.
 *
 * Floors around 2-3 ms end to end, vs 50+ ms for bash + python + git.
 */
#define _DARWIN_C_SOURCE 1
#include <errno.h>
#include <fcntl.h>
#include <libgen.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

extern char **environ;

static uint32_t fnv1a32(const char *s) {
    uint32_t h = 2166136261u;
    for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
        h ^= *p;
        h *= 16777619u;
    }
    return h;
}

static void sock_path(char *out, size_t cap, const char *cwd) {
    const char *override = getenv("BKD_SOCK");
    if (override && *override) {
        snprintf(out, cap, "%s", override);
        return;
    }
    snprintf(out, cap, "/tmp/bkd-%u-%08x.sock", (unsigned)getuid(), fnv1a32(cwd));
}

/* Growable byte buffer for JSON framing. */
typedef struct { char *p; size_t n, cap; } Buf;

static void buf_init(Buf *b) { b->cap = 1024; b->n = 0; b->p = malloc(b->cap); if (!b->p) exit(1); }
static void buf_reserve(Buf *b, size_t add) {
    if (b->n + add + 1 <= b->cap) return;
    while (b->cap < b->n + add + 1) b->cap *= 2;
    b->p = realloc(b->p, b->cap);
    if (!b->p) exit(1);
}
static void buf_bytes(Buf *b, const void *p, size_t n) { buf_reserve(b, n); memcpy(b->p + b->n, p, n); b->n += n; }
static void buf_putc(Buf *b, char c) { buf_reserve(b, 1); b->p[b->n++] = c; }
static void buf_str(Buf *b, const char *s) { buf_bytes(b, s, strlen(s)); }

/* JSON string with UTF-8 bytes passed through; control chars and quotes escaped. */
static void buf_json_str(Buf *b, const char *s) {
    buf_putc(b, '"');
    for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
        switch (*p) {
            case '"': buf_str(b, "\\\""); break;
            case '\\': buf_str(b, "\\\\"); break;
            case '\n': buf_str(b, "\\n"); break;
            case '\r': buf_str(b, "\\r"); break;
            case '\t': buf_str(b, "\\t"); break;
            case '\b': buf_str(b, "\\b"); break;
            case '\f': buf_str(b, "\\f"); break;
            default:
                if (*p < 0x20) {
                    char tmp[8];
                    snprintf(tmp, sizeof tmp, "\\u%04x", *p);
                    buf_str(b, tmp);
                } else {
                    buf_putc(b, (char)*p);
                }
        }
    }
    buf_putc(b, '"');
}

static int write_all(int fd, const void *buf, size_t n) {
    const char *p = buf;
    while (n) {
        ssize_t w = write(fd, p, n);
        if (w < 0) { if (errno == EINTR) continue; return -1; }
        p += w; n -= (size_t)w;
    }
    return 0;
}

static int read_all(int fd, void *buf, size_t n) {
    char *p = buf;
    while (n) {
        struct pollfd pfd = { .fd = fd, .events = POLLIN };
        const char *setting = getenv("BK_CLIENT_TIMEOUT_MS");
        long ms = setting ? strtol(setting, NULL, 10) : 0;
        int ready = poll(&pfd, 1, ms > 0 && ms <= INT_MAX ? (int)ms : 120000);
        if (ready == 0) {
            fprintf(stderr, "bkclient: timed out waiting for bkd\n");
            exit(124);
        }
        if (ready < 0) { if (errno == EINTR) continue; return -1; }
        ssize_t r = read(fd, p, n);
        if (r == 0) return -1;
        if (r < 0) { if (errno == EINTR) continue; return -1; }
        p += r; n -= (size_t)r;
    }
    return 0;
}

static int try_connect(const char *path) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    struct sockaddr_un a;
    memset(&a, 0, sizeof a);
    a.sun_family = AF_UNIX;
    if (strlen(path) >= sizeof(a.sun_path)) { close(fd); return -1; }
    strncpy(a.sun_path, path, sizeof(a.sun_path) - 1);
    if (connect(fd, (struct sockaddr *)&a, sizeof a) != 0) {
        int e = errno;
        close(fd);
        errno = e;
        return -1;
    }
    return fd;
}

static int file_exists(const char *p) { struct stat st; return stat(p, &st) == 0; }

static void spawn_daemon(const char *sock, const char *cwd, const char *argv0) {
    const char *script = getenv("BK_BKD_SCRIPT");
    char cand[PATH_MAX];
    char resolved[PATH_MAX];
    if (!script || !*script) {
        char self[PATH_MAX];
        if (argv0 && realpath(argv0, self)) {
            char *dir = dirname(self);
            snprintf(cand, sizeof cand, "%s/../scripts/bkd.py", dir);
            if (file_exists(cand)) script = cand;
            if (!script) {
                snprintf(cand, sizeof cand, "%s/scripts/bkd.py", dir);
                if (file_exists(cand)) script = cand;
            }
            if (!script) {
                snprintf(cand, sizeof cand, "%s/../bkd.py", dir);
                if (file_exists(cand)) script = cand;
            }
        }
        if (!script) {
            snprintf(cand, sizeof cand, "%s/scripts/bkd.py", cwd);
            if (file_exists(cand)) script = cand;
        }
    }
    if (!script || !*script || !realpath(script, resolved) || access(resolved, R_OK)) {
        fprintf(stderr, "bkclient: missing scripts/bkd.py\n");
        exit(125);
    }
    const char *python = "/usr/bin/python3";
    if (!file_exists(python)) python = "/usr/bin/env";
    pid_t pid = fork();
    if (pid == 0) {
        setsid();
        int devnull = open("/dev/null", O_RDWR);
        if (devnull >= 0) {
            dup2(devnull, 0); dup2(devnull, 1); dup2(devnull, 2);
            if (devnull > 2) close(devnull);
        }
        if (strcmp(python, "/usr/bin/python3") == 0) {
            execl(python, "python3", "-B", resolved, "--sock", sock, "--cwd", cwd, (char *)NULL);
        } else {
            execl(python, "env", "python3", "-B", resolved, "--sock", sock, "--cwd", cwd, (char *)NULL);
        }
        _exit(127);
    }
    if (pid < 0) return;
    /* Give the daemon a short window to bind; connect loop below handles the rest. */
    struct timespec ts = { 0, 2000000 }; /* 2 ms */
    for (int i = 0; i < 40; i++) {
        if (file_exists(sock)) break;
        nanosleep(&ts, NULL);
    }
}

static int hexval(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}

/* Decode one JSON string starting at *pp (which points at the opening quote). */
static char *json_string(const char **pp) {
    const char *p = *pp;
    if (*p != '"') return NULL;
    p++;
    Buf b;
    buf_init(&b);
    while (*p && *p != '"') {
        if (*p == '\\' && p[1]) {
            p++;
            switch (*p) {
                case '"': buf_putc(&b, '"'); break;
                case '\\': buf_putc(&b, '\\'); break;
                case '/': buf_putc(&b, '/'); break;
                case 'b': buf_putc(&b, '\b'); break;
                case 'f': buf_putc(&b, '\f'); break;
                case 'n': buf_putc(&b, '\n'); break;
                case 'r': buf_putc(&b, '\r'); break;
                case 't': buf_putc(&b, '\t'); break;
                case 'u': {
                    unsigned cp = 0;
                    for (int i = 0; i < 4 && p[1 + i]; i++) cp = (cp << 4) | (unsigned)hexval(p[1 + i]);
                    p += 4;
                    if (cp < 0x80) buf_putc(&b, (char)cp);
                    else if (cp < 0x800) {
                        buf_putc(&b, (char)(0xC0 | (cp >> 6)));
                        buf_putc(&b, (char)(0x80 | (cp & 0x3F)));
                    } else {
                        buf_putc(&b, (char)(0xE0 | (cp >> 12)));
                        buf_putc(&b, (char)(0x80 | ((cp >> 6) & 0x3F)));
                        buf_putc(&b, (char)(0x80 | (cp & 0x3F)));
                    }
                    break;
                }
                default: buf_putc(&b, *p); break;
            }
            p++;
        } else {
            buf_putc(&b, *p++);
        }
    }
    if (*p == '"') p++;
    buf_putc(&b, 0);
    *pp = p;
    return b.p;
}

/* Minimal frame decoder: reads a length-prefixed JSON object with fixed keys. */
static int handle_frame(const char *json, size_t len) {
    const char *p = json;
    const char *end = json + len;
    char type = 0;
    char *data = NULL;
    long code = 0;
    while (p < end) {
        while (p < end && (*p == ' ' || *p == ',' || *p == '{' || *p == '\n')) p++;
        if (p + 4 >= end || *p != '"') break;
        p++;
        const char *ks = p;
        while (p < end && *p != '"') p++;
        size_t klen = (size_t)(p - ks);
        if (p < end) p++;
        while (p < end && (*p == ' ' || *p == ':')) p++;
        if (klen == 1 && ks[0] == 't' && p < end && *p == '"') {
            char *v = json_string(&p);
            if (v) { type = v[0]; free(v); }
        } else if (klen == 1 && ks[0] == 'd' && p < end && *p == '"') {
            data = json_string(&p);
        } else if (klen == 1 && ks[0] == 'c') {
            code = strtol(p, (char **)&p, 10);
        } else {
            /* skip unknown value */
            while (p < end && *p != ',' && *p != '}') p++;
        }
    }
    int rc = 0;
    if (type == 'o' && data) {
        write_all(1, data, strlen(data));
    } else if (type == 'e' && data) {
        write_all(2, data, strlen(data));
    } else if (type == 'x') {
        rc = (int)code;
    }
    free(data);
    return rc;
}

int main(int argc, char **argv) {
    signal(SIGPIPE, SIG_IGN);
    char cwd[PATH_MAX];
    if (!getcwd(cwd, sizeof cwd)) strcpy(cwd, "/");
    char sock[108];
    sock_path(sock, sizeof sock, cwd);

    int fd = try_connect(sock);
    if (fd < 0) {
        spawn_daemon(sock, cwd, argv[0]);
        struct timespec ts = { 0, 3000000 }; /* 3 ms */
        for (int i = 0; i < 400; i++) {
            fd = try_connect(sock);
            if (fd >= 0) break;
            nanosleep(&ts, NULL);
        }
    }
    if (fd < 0) {
        fprintf(stderr, "bkclient: cannot reach daemon at %s: %s\n", sock, strerror(errno));
        return 125;
    }

    Buf req;
    buf_init(&req);
    buf_str(&req, "{\"cwd\":");
    buf_json_str(&req, cwd);
    buf_str(&req, ",\"argv\":[");
    for (int i = 1; i < argc; i++) {
        if (i > 1) buf_putc(&req, ',');
        buf_json_str(&req, argv[i]);
    }
    buf_str(&req, "],\"env\":{");
    int first = 1;
    for (char **e = environ; e && *e; e++) {
        const char *eq = strchr(*e, '=');
        if (!eq) continue;
        if (!first) buf_putc(&req, ',');
        first = 0;
        char *k = strndup(*e, (size_t)(eq - *e));
        buf_json_str(&req, k);
        free(k);
        buf_putc(&req, ':');
        buf_json_str(&req, eq + 1);
    }
    buf_str(&req, "}}");

    uint32_t n = (uint32_t)req.n;
    unsigned char hdr[4] = { (unsigned char)(n >> 24), (unsigned char)(n >> 16), (unsigned char)(n >> 8), (unsigned char)n };
    if (write_all(fd, hdr, 4) != 0 || write_all(fd, req.p, req.n) != 0) {
        fprintf(stderr, "bkclient: send failed: %s\n", strerror(errno));
        close(fd);
        return 125;
    }
    free(req.p);

    int rc = 125;
    for (;;) {
        unsigned char fh[4];
        if (read_all(fd, fh, 4) != 0) break;
        uint32_t flen = ((uint32_t)fh[0] << 24) | ((uint32_t)fh[1] << 16) | ((uint32_t)fh[2] << 8) | fh[3];
        if (flen > 16u * 1024u * 1024u) break;
        char *frame = malloc(flen + 1);
        if (!frame) break;
        if (flen && read_all(fd, frame, flen) != 0) { free(frame); break; }
        frame[flen] = 0;
        int got = handle_frame(frame, flen);
        int has_exit = strstr(frame, "\"t\":\"x\"") != NULL || strstr(frame, "\"t\": \"x\"") != NULL;
        free(frame);
        if (has_exit) { rc = got; break; }
    }
    close(fd);
    return rc;
}
