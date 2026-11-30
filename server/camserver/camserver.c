/*
 * camserver - tiny on-demand H.264 TCP streaming daemon for Raspberry Pi.
 *
 * Spawns `rpicam-vid` when the first client connects, splits its Annex-B
 * output into NAL units and fans them out to every connected TCP client.
 * New (or lagging) clients are only fed from the next SPS onwards, so every
 * client starts decoding at SPS -> PPS -> IDR. The encoder is stopped a few
 * seconds after the last client disconnects.
 *
 * Wire format is identical to `rpicam-vid --inline -o - | nc -l 4444`:
 * a raw H.264 Annex-B byte stream.
 *
 * Build: cc -O2 -Wall -o camserver camserver.c
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define MAX_CLIENTS     8
#define MAX_OUT         (512 * 1024)   /* per-client backlog before skipping to next keyframe */
#define EBUF_SIZE       (1024 * 1024)  /* encoder NAL assembly buffer */
#define IDLE_GRACE_MS   3000           /* keep encoder running this long after last client leaves */
#define KILL_GRACE_MS   3000           /* SIGTERM -> SIGKILL */
#define MAX_ARGS        64
#define NPOS            ((size_t)-1)

struct client {
    int fd;
    int waiting;            /* 1 = wait for next SPS before sending */
    int rd_eof;             /* peer half-closed its sending side; keep streaming */
    unsigned char *out;
    size_t off, len, cap;
};

static struct client clients[MAX_CLIENTS];
static int nclients;

static unsigned char ebuf[EBUF_SIZE];
static size_t elen, escan;
static int epartial;        /* 1 = buffer currently holds the tail of an over-sized NAL */

static pid_t enc_pid;
static int enc_fd = -1;
static int64_t enc_started_ms, enc_term_ms, idle_since_ms, next_spawn_ms;
static int64_t backoff_ms = 1000;

static volatile sig_atomic_t quit;

static int port = 4444, width = 640, height = 480, fps = 15, bitrate = 1000000, rotation = 0;
static char *extra_args;

static void logmsg(const char *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    vfprintf(stderr, fmt, ap);
    va_end(ap);
    fputc('\n', stderr);
}

static int64_t now_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (int64_t)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

static void on_signal(int sig) { (void)sig; quit = 1; }

/* ---------- clients ---------- */

static void client_close(int i) {
    close(clients[i].fd);
    free(clients[i].out);
    clients[i] = clients[--nclients];
    memset(&clients[nclients], 0, sizeof(clients[nclients]));
    logmsg("client disconnected (%d connected)", nclients);
    if (nclients == 0) idle_since_ms = now_ms();
}

static void client_append(struct client *c, const unsigned char *p, size_t n) {
    if (c->len - c->off + n > MAX_OUT) {
        /* Too slow: drop backlog and resync at next keyframe. */
        c->off = c->len = 0;
        c->waiting = 1;
        return;
    }
    if (c->off > 0 && c->len + n > c->cap) {
        memmove(c->out, c->out + c->off, c->len - c->off);
        c->len -= c->off;
        c->off = 0;
    }
    if (c->len + n > c->cap) {
        size_t ncap = c->cap ? c->cap : 64 * 1024;
        while (ncap < c->len + n) ncap *= 2;
        unsigned char *nb = realloc(c->out, ncap);
        if (!nb) { c->off = c->len = 0; c->waiting = 1; return; }
        c->out = nb;
        c->cap = ncap;
    }
    memcpy(c->out + c->len, p, n);
    c->len += n;
}

/* Returns 0 on success, -1 if the client should be closed. */
static int client_flush(struct client *c) {
    while (c->off < c->len) {
        ssize_t w = send(c->fd, c->out + c->off, c->len - c->off, MSG_NOSIGNAL);
        if (w > 0) { c->off += (size_t)w; continue; }
        if (w < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) break;
        if (w < 0 && errno == EINTR) continue;
        return -1;
    }
    if (c->off == c->len) c->off = c->len = 0;
    return 0;
}

/* type: NAL unit type (0-31), or -1 for continuation bytes of an over-sized NAL. */
static void emit(const unsigned char *p, size_t n, int type) {
    for (int i = 0; i < nclients; i++) {
        struct client *c = &clients[i];
        if (c->waiting && type == 7) c->waiting = 0;   /* SPS: safe entry point */
        if (!c->waiting) client_append(c, p, n);
    }
}

/* ---------- Annex-B splitting ---------- */

static size_t find_sc(size_t from) {
    for (size_t i = from; i + 3 <= elen; i++)
        if (ebuf[i] == 0 && ebuf[i + 1] == 0 && ebuf[i + 2] == 1) return i;
    return NPOS;
}

static void consume(size_t n) {
    memmove(ebuf, ebuf + n, elen - n);
    elen -= n;
    escan = 0;
}

static void split_nals(void) {
    for (;;) {
        size_t j = find_sc(0);
        if (j == NPOS) {
            if (epartial && elen > 3) { emit(ebuf, elen - 3, -1); consume(elen - 3); }
            else if (!epartial && elen > 3) consume(elen - 3);    /* garbage before first start code */
            return;
        }
        size_t start = (j > 0 && ebuf[j - 1] == 0) ? j - 1 : j;
        if (start > 0) {
            if (epartial) emit(ebuf, start, -1);
            consume(start);
            epartial = 0;
            continue;
        }
        epartial = 0;
        size_t hdr = j + 3;
        if (hdr >= elen) return;
        size_t k = find_sc(escan > hdr ? escan : hdr);
        if (k == NPOS) {
            if (elen == EBUF_SIZE) {          /* NAL larger than buffer: stream it out in pieces */
                emit(ebuf, elen - 3, ebuf[hdr] & 0x1f);
                consume(elen - 3);
                epartial = 1;
            } else {
                escan = elen >= 3 ? elen - 2 : hdr;
            }
            return;
        }
        size_t next = (ebuf[k - 1] == 0) ? k - 1 : k;
        emit(ebuf, next, ebuf[hdr] & 0x1f);
        consume(next);
    }
}

/* ---------- encoder ---------- */

static void encoder_start(void) {
    char w[16], h[16], f[16], b[16], r[16];
    snprintf(w, sizeof w, "%d", width);
    snprintf(h, sizeof h, "%d", height);
    snprintf(f, sizeof f, "%d", fps);
    snprintf(b, sizeof b, "%d", bitrate);
    snprintf(r, sizeof r, "%d", rotation);

    char *argv[MAX_ARGS];
    int a = 0;
    argv[a++] = "rpicam-vid";
    argv[a++] = "-n";
    argv[a++] = "--inline";
    argv[a++] = "--flush";
    argv[a++] = "-t";          argv[a++] = "0";
    argv[a++] = "--codec";     argv[a++] = "h264";
    argv[a++] = "--width";     argv[a++] = w;
    argv[a++] = "--height";    argv[a++] = h;
    argv[a++] = "--framerate"; argv[a++] = f;
    argv[a++] = "--intra";     argv[a++] = f;   /* keyframe (with SPS/PPS) every second */
    argv[a++] = "-b";          argv[a++] = b;
    if (rotation) { argv[a++] = "--rotation"; argv[a++] = r; }
    char *extra = extra_args ? strdup(extra_args) : NULL;
    if (extra)
        for (char *tok = strtok(extra, " \t"); tok && a < MAX_ARGS - 3; tok = strtok(NULL, " \t"))
            argv[a++] = tok;
    argv[a++] = "-o";          argv[a++] = "-";
    argv[a] = NULL;

    int pfd[2];
    if (pipe2(pfd, O_CLOEXEC) < 0) { logmsg("pipe: %s", strerror(errno)); free(extra); return; }
    pid_t pid = fork();
    if (pid < 0) {
        logmsg("fork: %s", strerror(errno));
        close(pfd[0]); close(pfd[1]); free(extra);
        return;
    }
    if (pid == 0) {
        signal(SIGPIPE, SIG_DFL);
        signal(SIGTERM, SIG_DFL);
        signal(SIGINT, SIG_DFL);
        dup2(pfd[1], STDOUT_FILENO);
        int devnull = open("/dev/null", O_RDONLY);
        if (devnull >= 0) dup2(devnull, STDIN_FILENO);
        setenv("LIBCAMERA_LOG_LEVELS", "*:WARN", 0);
        execvp(argv[0], argv);
        fprintf(stderr, "exec rpicam-vid: %s\n", strerror(errno));
        _exit(127);
    }
    free(extra);
    close(pfd[1]);
    fcntl(pfd[0], F_SETFL, fcntl(pfd[0], F_GETFL) | O_NONBLOCK);
    enc_fd = pfd[0];
    enc_pid = pid;
    enc_started_ms = now_ms();
    enc_term_ms = 0;
    elen = escan = 0;
    epartial = 0;
    for (int i = 0; i < nclients; i++) clients[i].waiting = 1;
    logmsg("encoder started (pid %d, %dx%d@%d, %d bps)", (int)pid, width, height, fps, bitrate);
}

static void encoder_stop(void) {
    if (enc_pid > 0 && enc_term_ms == 0) {
        kill(enc_pid, SIGTERM);
        enc_term_ms = now_ms();
        logmsg("stopping encoder (no clients)");
    }
}

static void encoder_reap(void) {
    if (enc_pid <= 0) return;
    int status;
    pid_t r = waitpid(enc_pid, &status, WNOHANG);
    if (r == enc_pid) {
        int64_t t = now_ms();
        if (enc_term_ms == 0) {
            /* Unexpected exit. */
            if (WIFEXITED(status)) logmsg("encoder exited with status %d", WEXITSTATUS(status));
            else if (WIFSIGNALED(status)) logmsg("encoder killed by signal %d", WTERMSIG(status));
            if (t - enc_started_ms > 10000) backoff_ms = 1000;
            next_spawn_ms = t + backoff_ms;
            if (backoff_ms < 30000) backoff_ms *= 2;
        } else {
            logmsg("encoder stopped");
            next_spawn_ms = t;
        }
        enc_pid = 0;
        enc_term_ms = 0;
        if (enc_fd >= 0) { close(enc_fd); enc_fd = -1; }
    } else if (enc_term_ms && now_ms() - enc_term_ms > KILL_GRACE_MS) {
        kill(enc_pid, SIGKILL);
    }
}

/* ---------- main ---------- */

static int listen_socket(void) {
    int one = 1, zero = 0;
    int fd = socket(AF_INET6, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
    if (fd >= 0) {
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
        setsockopt(fd, IPPROTO_IPV6, IPV6_V6ONLY, &zero, sizeof zero);
        struct sockaddr_in6 a6 = { .sin6_family = AF_INET6, .sin6_port = htons(port), .sin6_addr = in6addr_any };
        if (bind(fd, (struct sockaddr *)&a6, sizeof a6) == 0 && listen(fd, 8) == 0) return fd;
        close(fd);
    }
    fd = socket(AF_INET, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
    if (fd < 0) return -1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    struct sockaddr_in a4 = { .sin_family = AF_INET, .sin_port = htons(port), .sin_addr.s_addr = htonl(INADDR_ANY) };
    if (bind(fd, (struct sockaddr *)&a4, sizeof a4) < 0 || listen(fd, 8) < 0) { close(fd); return -1; }
    return fd;
}

static void usage(const char *p) {
    fprintf(stderr,
        "usage: %s [-p port] [-w width] [-h height] [-f fps] [-b bitrate] [-r rotation] [-x \"extra rpicam-vid args\"]\n", p);
    exit(2);
}

int main(int argc, char **argv) {
    int opt;
    while ((opt = getopt(argc, argv, "p:w:h:f:b:r:x:")) != -1) {
        switch (opt) {
        case 'p': port = atoi(optarg); break;
        case 'w': width = atoi(optarg); break;
        case 'h': height = atoi(optarg); break;
        case 'f': fps = atoi(optarg); break;
        case 'b': bitrate = atoi(optarg); break;
        case 'r': rotation = atoi(optarg); break;
        case 'x': extra_args = *optarg ? optarg : NULL; break;
        default: usage(argv[0]);
        }
    }
    if (port <= 0 || width <= 0 || height <= 0 || fps <= 0 || bitrate <= 0) usage(argv[0]);

    setvbuf(stderr, NULL, _IOLBF, 0);
    signal(SIGPIPE, SIG_IGN);
    struct sigaction sa = { .sa_handler = on_signal };
    sigaction(SIGTERM, &sa, NULL);
    sigaction(SIGINT, &sa, NULL);

    int lfd = listen_socket();
    if (lfd < 0) { logmsg("cannot listen on port %d: %s", port, strerror(errno)); return 1; }
    logmsg("camserver listening on port %d", port);

    struct pollfd pfds[2 + MAX_CLIENTS];
    while (!quit) {
        int64_t t = now_ms();
        encoder_reap();
        if (nclients > 0 && enc_pid == 0 && t >= next_spawn_ms) encoder_start();
        if (nclients == 0 && enc_pid > 0 && t - idle_since_ms >= IDLE_GRACE_MS) encoder_stop();

        int n = 0;
        pfds[n++] = (struct pollfd){ .fd = lfd, .events = POLLIN };
        int efd_idx = -1;
        if (enc_fd >= 0) { efd_idx = n; pfds[n++] = (struct pollfd){ .fd = enc_fd, .events = POLLIN }; }
        int cbase = n;
        for (int i = 0; i < nclients; i++)
            pfds[n++] = (struct pollfd){ .fd = clients[i].fd,
                                         .events = (clients[i].rd_eof ? 0 : POLLIN) | (clients[i].len > clients[i].off ? POLLOUT : 0) };

        if (poll(pfds, n, 250) < 0) {
            if (errno == EINTR) continue;
            logmsg("poll: %s", strerror(errno));
            break;
        }

        /* Client socket events (inbound data is discarded; EOF/error closes). */
        for (int i = nclients - 1; i >= 0; i--) {
            short re = pfds[cbase + i].revents;
            if (!re) continue;
            int drop = 0;
            if (re & (POLLERR | POLLHUP | POLLNVAL)) drop = 1;
            if (!drop && (re & POLLIN)) {
                char tmp[256];
                ssize_t r = recv(clients[i].fd, tmp, sizeof tmp, 0);
                if (r == 0) clients[i].rd_eof = 1;
                else if (r < 0 && errno != EAGAIN && errno != EINTR) drop = 1;
            }
            if (!drop && (re & POLLOUT) && client_flush(&clients[i]) < 0) drop = 1;
            if (drop) client_close(i);
        }

        /* Encoder output. */
        if (efd_idx >= 0 && pfds[efd_idx].revents) {
            for (;;) {
                ssize_t r = read(enc_fd, ebuf + elen, EBUF_SIZE - elen);
                if (r > 0) {
                    elen += (size_t)r;
                    split_nals();
                    if (elen < EBUF_SIZE) continue;
                    break;
                }
                if (r == 0) { close(enc_fd); enc_fd = -1; break; }   /* EOF; reaped in encoder_reap */
                if (errno == EINTR) continue;
                break;  /* EAGAIN */
            }
            for (int i = nclients - 1; i >= 0; i--)
                if (client_flush(&clients[i]) < 0) client_close(i);
        }

        /* New connections. */
        if (pfds[0].revents & POLLIN) {
            for (;;) {
                int cfd = accept4(lfd, NULL, NULL, SOCK_NONBLOCK | SOCK_CLOEXEC);
                if (cfd < 0) break;
                if (nclients >= MAX_CLIENTS) { close(cfd); logmsg("rejecting client: too many"); continue; }
                int one = 1;
                setsockopt(cfd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
                setsockopt(cfd, SOL_SOCKET, SO_KEEPALIVE, &one, sizeof one);
                clients[nclients++] = (struct client){ .fd = cfd, .waiting = 1 };
                logmsg("client connected (%d connected)", nclients);
            }
        }
    }

    logmsg("shutting down");
    for (int i = nclients - 1; i >= 0; i--) client_close(i);
    if (enc_pid > 0) {
        kill(enc_pid, SIGTERM);
        for (int i = 0; i < 30 && waitpid(enc_pid, NULL, WNOHANG) == 0; i++) usleep(100000);
        if (waitpid(enc_pid, NULL, WNOHANG) == 0) { kill(enc_pid, SIGKILL); waitpid(enc_pid, NULL, 0); }
    }
    close(lfd);
    return 0;
}
