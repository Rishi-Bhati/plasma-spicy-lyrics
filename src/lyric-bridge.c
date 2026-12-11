#define _POSIX_C_SOURCE 200809L

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <netdb.h>
#include <netinet/in.h>
#include <openssl/evp.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static volatile sig_atomic_t g_stop = 0;

static void handle_sig(int sig) {
    (void)sig;
    g_stop = 1;
}

static uint64_t monotonic_ms(void) {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000ULL + (uint64_t)(ts.tv_nsec / 1000000L);
}

static uint64_t fnv1a_64(const char *data, size_t len) {
    uint64_t h = 14695981039346656037ULL;
    for (size_t i = 0; i < len; i++) {
        h ^= (uint8_t)data[i];
        h *= 1099511628211ULL;
    }
    return h;
}

static bool write_all(int fd, const void *buf, size_t len) {
    const uint8_t *p = (const uint8_t *)buf;
    size_t off = 0;
    while (off < len) {
        ssize_t n = write(fd, p + off, len - off);
        if (n < 0) {
            if (errno == EINTR) continue;
            if (errno == EAGAIN || errno == EWOULDBLOCK) {
                struct pollfd pfd = { .fd = fd, .events = POLLOUT };
                if (poll(&pfd, 1, 2000) <= 0) return false;
                continue;
            }
            return false;
        }
        off += (size_t)n;
    }
    return true;
}

static bool read_exact(int fd, void *buf, size_t len, int timeout_ms) {
    uint8_t *p = (uint8_t *)buf;
    size_t off = 0;
    while (off < len) {
        struct pollfd pfd = { .fd = fd, .events = POLLIN };
        int pr = poll(&pfd, 1, timeout_ms);
        if (pr <= 0) return false;
        ssize_t n = read(fd, p + off, len - off);
        if (n <= 0) {
            if (n < 0 && errno == EINTR) continue;
            return false;
        }
        off += (size_t)n;
    }
    return true;
}

static void random_bytes(uint8_t *out, size_t len) {
    int fd = open("/dev/urandom", O_RDONLY);
    if (fd >= 0) {
        size_t off = 0;
        while (off < len) {
            ssize_t n = read(fd, out + off, len - off);
            if (n <= 0) break;
            off += (size_t)n;
        }
        close(fd);
        if (off == len) return;
    }
    uint64_t s = monotonic_ms() ^ (uint64_t)getpid();
    for (size_t i = 0; i < len; i++) {
        s = s * 6364136223846793005ULL + 1442695040888963407ULL;
        out[i] = (uint8_t)(s >> 56);
    }
}

static int parse_ws_url(const char *url, char *host, size_t host_sz, char *port, size_t port_sz, char *path, size_t path_sz) {
    const char *p = url;
    if (strncmp(p, "ws://", 5) == 0) {
        p += 5;
    } else {
        return -1;
    }
    const char *slash = strchr(p, '/');
    const char *host_end = slash ? slash : p + strlen(p);
    const char *colon = memchr(p, ':', (size_t)(host_end - p));

    if (colon) {
        size_t hlen = (size_t)(colon - p);
        size_t plen = (size_t)(host_end - colon - 1);
        if (hlen == 0 || hlen >= host_sz || plen == 0 || plen >= port_sz) return -1;
        memcpy(host, p, hlen);
        host[hlen] = '\0';
        memcpy(port, colon + 1, plen);
        port[plen] = '\0';
    } else {
        size_t hlen = (size_t)(host_end - p);
        if (hlen == 0 || hlen >= host_sz) return -1;
        memcpy(host, p, hlen);
        host[hlen] = '\0';
        snprintf(port, port_sz, "80");
    }

    if (slash) {
        snprintf(path, path_sz, "%s", slash);
    } else {
        snprintf(path, path_sz, "/");
    }
    return 0;
}

static int connect_tcp(const char *host, const char *port, int timeout_ms) {
    struct addrinfo hints = {0}, *res = NULL;
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;

    if (getaddrinfo(host, port, &hints, &res) != 0 || !res) {
        return -1;
    }

    int sock = -1;
    for (struct addrinfo *it = res; it; it = it->ai_next) {
        int s = socket(it->ai_family, it->ai_socktype, it->ai_protocol);
        if (s < 0) continue;

        int flags = fcntl(s, F_GETFL, 0);
        if (flags >= 0) fcntl(s, F_SETFL, flags | O_NONBLOCK);

        int rc = connect(s, it->ai_addr, it->ai_addrlen);
        if (rc == 0 || (rc < 0 && errno == EINPROGRESS)) {
            struct pollfd pfd = { .fd = s, .events = POLLOUT };
            if (poll(&pfd, 1, timeout_ms) == 1) {
                int err = 0;
                socklen_t elen = sizeof(err);
                if (getsockopt(s, SOL_SOCKET, SO_ERROR, &err, &elen) == 0 && err == 0) {
                    if (flags >= 0) fcntl(s, F_SETFL, flags);
                    sock = s;
                    break;
                }
            }
        }
        close(s);
    }

    freeaddrinfo(res);
    return sock;
}

static bool ws_handshake(int sock, const char *host, const char *port, const char *path) {
    uint8_t nonce[16];
    random_bytes(nonce, sizeof(nonce));

    char ws_key[64];
    int klen = EVP_EncodeBlock((unsigned char *)ws_key, nonce, sizeof(nonce));
    if (klen <= 0) return false;
    ws_key[klen] = '\0';

    char req[1024];
    int n = snprintf(req, sizeof(req),
                     "GET %s HTTP/1.1\r\n"
                     "Host: %s:%s\r\n"
                     "Upgrade: websocket\r\n"
                     "Connection: Upgrade\r\n"
                     "Sec-WebSocket-Key: %s\r\n"
                     "Sec-WebSocket-Version: 13\r\n\r\n",
                     path, host, port, ws_key);
    if (n <= 0 || (size_t)n >= sizeof(req)) return false;
    if (!write_all(sock, req, (size_t)n)) return false;

    char resp[2048];
    size_t rlen = 0;
    while (rlen + 1 < sizeof(resp)) {
        struct pollfd pfd = { .fd = sock, .events = POLLIN };
        if (poll(&pfd, 1, 3000) <= 0) return false;
        ssize_t r = read(sock, resp + rlen, 1);
        if (r <= 0) return false;
        rlen += (size_t)r;
        resp[rlen] = '\0';
        if (rlen >= 4 && memcmp(resp + rlen - 4, "\r\n\r\n", 4) == 0) break;
    }

    return strstr(resp, " 101 ") != NULL;
}

static bool ws_send_frame(int sock, uint8_t opcode, const char *payload, size_t len) {
    uint8_t header[14];
    size_t hlen = 0;
    header[hlen++] = (uint8_t)(0x80 | (opcode & 0x0f));

    if (len < 126) {
        header[hlen++] = (uint8_t)(0x80 | len);
    } else if (len <= 0xffff) {
        header[hlen++] = 0x80 | 126;
        header[hlen++] = (uint8_t)((len >> 8) & 0xff);
        header[hlen++] = (uint8_t)(len & 0xff);
    } else {
        header[hlen++] = 0x80 | 127;
        uint64_t l64 = (uint64_t)len;
        for (int shift = 56; shift >= 0; shift -= 8) {
            header[hlen++] = (uint8_t)((l64 >> shift) & 0xff);
        }
    }

    uint8_t mask[4];
    random_bytes(mask, sizeof(mask));
    memcpy(header + hlen, mask, 4);
    hlen += 4;

    uint8_t *buf = malloc(hlen + len);
    if (!buf) return false;
    memcpy(buf, header, hlen);
    for (size_t i = 0; i < len; i++) {
        buf[hlen + i] = (uint8_t)payload[i] ^ mask[i & 3];
    }

    bool ok = write_all(sock, buf, hlen + len);
    free(buf);
    return ok;
}

static bool ws_send_text(int sock, const char *json, size_t len) {
    return ws_send_frame(sock, 0x1, json, len);
}

/* Returns: 1 if retry requested, 0 if ok/no retry, -1 on close/error */
static int ws_handle_incoming(int sock) {
    uint8_t hdr[2];
    if (!read_exact(sock, hdr, 2, 1000)) return -1;

    uint8_t opcode = hdr[0] & 0x0f;
    bool masked = (hdr[1] & 0x80) != 0;
    uint64_t plen = hdr[1] & 0x7f;

    if (plen == 126) {
        uint8_t ext[2];
        if (!read_exact(sock, ext, 2, 1000)) return -1;
        plen = ((uint64_t)ext[0] << 8) | ext[1];
    } else if (plen == 127) {
        uint8_t ext[8];
        if (!read_exact(sock, ext, 8, 1000)) return -1;
        plen = 0;
        for (int i = 0; i < 8; i++) plen = (plen << 8) | ext[i];
    }

    uint8_t mask[4] = {0};
    if (masked && !read_exact(sock, mask, 4, 1000)) return -1;

    if (plen > 65536) return -1;

    char *payload = malloc((size_t)plen + 1);
    if (!payload) return -1;
    if (plen > 0 && !read_exact(sock, payload, (size_t)plen, 1000)) {
        free(payload);
        return -1;
    }
    if (masked) {
        for (size_t i = 0; i < (size_t)plen; i++) payload[i] ^= mask[i & 3];
    }
    payload[plen] = '\0';

    int ret = 0;
    if (opcode == 0x8) {
        ret = -1;
    } else if (opcode == 0x9) {
        ws_send_frame(sock, 0xA, payload, (size_t)plen);
    } else if (opcode == 0x1) {
        if (strstr(payload, "\"retry\"") != NULL) ret = 1;
    }

    free(payload);
    return ret;
}

static bool check_online(void) {
    static const char *hosts[] = { "1.1.1.1", "lrclib.net" };
    for (size_t i = 0; i < 2; i++) {
        int s = connect_tcp(hosts[i], "443", 1200);
        if (s >= 0) {
            close(s);
            return true;
        }
    }
    return false;
}

/* Skip one JSON value starting at *p (points to first char of value). Returns pointer past value. */
static const char *skip_json_value(const char *p) {
    while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n') p++;
    if (*p == '"') {
        p++;
        while (*p) {
            if (*p == '\\' && p[1]) {
                p += 2;
            } else if (*p == '"') {
                return p + 1;
            } else {
                p++;
            }
        }
        return p;
    }
    if (*p == '{' || *p == '[') {
        char open_c = *p;
        char close_c = (open_c == '{') ? '}' : ']';
        int depth = 0;
        bool in_str = false;
        while (*p) {
            if (in_str) {
                if (*p == '\\' && p[1]) {
                    p += 2;
                    continue;
                }
                if (*p == '"') in_str = false;
            } else {
                if (*p == '"') in_str = true;
                else if (*p == open_c) depth++;
                else if (*p == close_c) {
                    depth--;
                    if (depth == 0) return p + 1;
                }
            }
            p++;
        }
        return p;
    }
    while (*p && *p != ',' && *p != '}' && *p != ']' && *p != ' ' && *p != '\n' && *p != '\r') p++;
    return p;
}

/* Extract a top-level string field value into out; returns true if found. */
static bool extract_top_string(const char *json, const char *key, char *out, size_t out_sz) {
    out[0] = '\0';
    size_t klen = strlen(key);
    const char *p = json;
    while (*p && *p != '{') p++;
    if (*p != '{') return false;
    p++;

    while (*p) {
        while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n' || *p == ',') p++;
        if (*p == '}' || *p == '\0') break;
        if (*p != '"') break;
        const char *kstart = p + 1;
        const char *kend = skip_json_value(p);
        size_t found_klen = (kend > kstart) ? (size_t)(kend - 1 - kstart) : 0;
        p = kend;
        while (*p == ' ' || *p == '\t') p++;
        if (*p != ':') break;
        p++;
        while (*p == ' ' || *p == '\t') p++;
        const char *vstart = p;
        const char *vend = skip_json_value(vstart);
        if (found_klen == klen && memcmp(kstart, key, klen) == 0 && *vstart == '"' && vend >= vstart + 2) {
            size_t vlen = (size_t)(vend - vstart - 2);
            if (vlen >= out_sz) vlen = out_sz - 1;
            memcpy(out, vstart + 1, vlen);
            out[vlen] = '\0';
            return true;
        }
        p = vend;
    }
    return false;
}

typedef struct {
    bool has_last_lines;
    char last_id[256];
    uint64_t last_lines_hash;
} DedupState;

/* Transform raw waybar-lyric JSON: strip "tooltip", deduplicate "lines", inject "type":"tick". */
static char *transform_tick(const char *json, size_t json_len, DedupState *dedup, const char *track_id, size_t *out_len) {
    const char *p = json;
    while (*p && *p != '{') p++;
    if (*p != '{') return NULL;
    p++;

    char *out = malloc(json_len + 32);
    if (!out) return NULL;
    size_t o = 0;
    memcpy(out, "{\"type\":\"tick\"", 14);
    o = 14;

    while (*p) {
        while (*p == ' ' || *p == '\t' || *p == '\r' || *p == '\n' || *p == ',') p++;
        if (*p == '}' || *p == '\0') break;
        if (*p != '"') {
            free(out);
            return NULL;
        }
        const char *entry_start = p;
        const char *kstart = p + 1;
        const char *kend = skip_json_value(p);
        size_t klen = (kend > kstart) ? (size_t)(kend - 1 - kstart) : 0;
        p = kend;
        while (*p == ' ' || *p == '\t') p++;
        if (*p != ':') {
            free(out);
            return NULL;
        }
        p++;
        while (*p == ' ' || *p == '\t') p++;
        const char *vstart = p;
        const char *vend = skip_json_value(vstart);

        bool skip = false;
        if (klen == 7 && memcmp(kstart, "tooltip", 7) == 0) {
            skip = true;
        } else if (klen == 5 && memcmp(kstart, "lines", 5) == 0 && *vstart == '[') {
            uint64_t h = fnv1a_64(vstart, (size_t)(vend - vstart));
            if (dedup->has_last_lines && strcmp(dedup->last_id, track_id) == 0 && dedup->last_lines_hash == h) {
                skip = true;
            } else {
                dedup->has_last_lines = true;
                snprintf(dedup->last_id, sizeof(dedup->last_id), "%s", track_id);
                dedup->last_lines_hash = h;
            }
        }

        if (!skip) {
            out[o++] = ',';
            size_t elen = (size_t)(vend - entry_start);
            memcpy(out + o, entry_start, elen);
            o += elen;
        }
        p = vend;
    }

    out[o++] = '}';
    out[o] = '\0';
    *out_len = o;
    return out;
}

static bool resolve_waybar_lyric(char *out, size_t out_sz) {
    const char *path_env = getenv("PATH");
    if (path_env) {
        char *dup = strdup(path_env);
        if (dup) {
            char *save = NULL;
            for (char *dir = strtok_r(dup, ":", &save); dir; dir = strtok_r(NULL, ":", &save)) {
                snprintf(out, out_sz, "%s/waybar-lyric", dir);
                if (access(out, X_OK) == 0) {
                    free(dup);
                    return true;
                }
            }
            free(dup);
        }
    }
    const char *home = getenv("HOME");
    if (home) {
        snprintf(out, out_sz, "%s/.local/bin/waybar-lyric", home);
        if (access(out, X_OK) == 0) return true;
    }
    /* Last resort: copy bundled alongside this bridge binary by install.sh. */
    char exe_path[2048];
    ssize_t elen = readlink("/proc/self/exe", exe_path, sizeof(exe_path) - 1);
    if (elen > 0) {
        exe_path[elen] = '\0';
        char *slash = strrchr(exe_path, '/');
        if (slash) {
            *slash = '\0';
            snprintf(out, out_sz, "%s/waybar-lyric", exe_path);
            if (access(out, X_OK) == 0) return true;
        }
    }
    return false;
}

static pid_t spawn_waybar_lyric(const char *bin_path, const char *players_csv, const char *profanity, int *out_fd) {
    int pipefd[2];
    if (pipe(pipefd) != 0) return -1;

    pid_t pid = fork();
    if (pid < 0) {
        close(pipefd[0]);
        close(pipefd[1]);
        return -1;
    }

    if (pid == 0) {
        setpgid(0, 0);
        close(pipefd[0]);
        dup2(pipefd[1], STDOUT_FILENO);
        close(pipefd[1]);
        int devnull = open("/dev/null", O_WRONLY);
        if (devnull >= 0) {
            dup2(devnull, STDERR_FILENO);
            close(devnull);
        }

        char *argv_buf[64];
        int argc = 0;
        argv_buf[argc++] = (char *)bin_path;
        argv_buf[argc++] = "-q";
        argv_buf[argc++] = "-d";
        argv_buf[argc++] = "-T";
        argv_buf[argc++] = "-u";
        argv_buf[argc++] = "100ms";

        char *pdup = players_csv && players_csv[0] ? strdup(players_csv) : NULL;
        if (pdup) {
            char *save = NULL;
            for (char *tok = strtok_r(pdup, ",", &save); tok && argc < 58; tok = strtok_r(NULL, ",", &save)) {
                while (*tok == ' ') tok++;
                size_t l = strlen(tok);
                while (l > 0 && tok[l - 1] == ' ') tok[--l] = '\0';
                if (l > 0) {
                    argv_buf[argc++] = "-p";
                    argv_buf[argc++] = tok;
                }
            }
        }

        if (profanity && (strcmp(profanity, "partial") == 0 || strcmp(profanity, "full") == 0)) {
            argv_buf[argc++] = "-f";
            argv_buf[argc++] = (char *)profanity;
        }
        argv_buf[argc] = NULL;

        execv(bin_path, argv_buf);
        _exit(127);
    }

    close(pipefd[1]);
    int flags = fcntl(pipefd[0], F_GETFL, 0);
    if (flags >= 0) fcntl(pipefd[0], F_SETFL, flags | O_NONBLOCK);
    *out_fd = pipefd[0];
    return pid;
}

static void kill_child(pid_t *pid, int *out_fd) {
    if (*out_fd >= 0) {
        close(*out_fd);
        *out_fd = -1;
    }
    if (*pid > 0) {
        kill(-(*pid), SIGKILL);
        kill(*pid, SIGKILL);
        waitpid(*pid, NULL, 0);
        *pid = -1;
    }
}

int main(int argc, char **argv) {
    if (argc < 2) {
        fprintf(stderr, "Usage: %s <ws-url> [players_csv] [profanity]\n", argv[0]);
        return 1;
    }

    signal(SIGINT, handle_sig);
    signal(SIGTERM, handle_sig);
    signal(SIGPIPE, SIG_IGN);

    char host[128], port[16], path[256];
    if (parse_ws_url(argv[1], host, sizeof(host), port, sizeof(port), path, sizeof(path)) != 0) {
        fprintf(stderr, "Invalid ws:// URL: %s\n", argv[1]);
        return 1;
    }

    const char *players_csv = argc > 2 ? argv[2] : "";
    const char *profanity = argc > 3 ? argv[3] : "none";

    char bin_path[PATH_MAX];
    if (!resolve_waybar_lyric(bin_path, sizeof(bin_path))) {
        fprintf(stderr, "waybar-lyric binary not found\n");
        return 1;
    }

    int sock = connect_tcp(host, port, 3000);
    if (sock < 0 || !ws_handshake(sock, host, port, path)) {
        if (sock >= 0) close(sock);
        return 1;
    }

    char pid_msg[64];
    int pn = snprintf(pid_msg, sizeof(pid_msg), "{\"type\":\"pid\",\"pid\":%d}", (int)getpid());
    if (!ws_send_text(sock, pid_msg, (size_t)pn)) {
        close(sock);
        return 1;
    }

    DedupState dedup = {0};
    char retry_track[256] = {0};
    int retry_attempts = 0;
    uint64_t next_retry_ms = 0;
    uint64_t getting_since_ms = 0;
    bool offline_notified = false;
    uint64_t next_online_check_ms = 0;

    size_t line_cap = 131072;
    char *line_buf = malloc(line_cap);
    if (!line_buf) {
        close(sock);
        return 1;
    }

    while (!g_stop) {
        dedup.has_last_lines = false;
        getting_since_ms = 0;
        size_t line_len = 0;
        bool trigger_restart = false;

        int pipe_fd = -1;
        pid_t child = spawn_waybar_lyric(bin_path, players_csv, profanity, &pipe_fd);
        if (child <= 0) {
            sleep(2);
            continue;
        }

        while (!g_stop && !trigger_restart) {
            struct pollfd pfds[2] = {
                { .fd = sock, .events = POLLIN },
                { .fd = pipe_fd, .events = POLLIN },
            };
            int pr = poll(pfds, 2, 1000);
            if (pr < 0) {
                if (errno == EINTR) continue;
                g_stop = 1;
                break;
            }

            if (pfds[0].revents & (POLLERR | POLLHUP | POLLNVAL)) {
                g_stop = 1;
                break;
            }
            if (pfds[0].revents & POLLIN) {
                int r = ws_handle_incoming(sock);
                if (r < 0) {
                    g_stop = 1;
                    break;
                }
                if (r > 0) {
                    trigger_restart = true;
                    break;
                }
            }

            if (pfds[1].revents & POLLIN) {
                for (;;) {
                    if (line_len + 8192 >= line_cap) {
                        if (line_cap >= 4 * 1024 * 1024) {
                            line_len = 0;
                            break;
                        }
                        line_cap *= 2;
                        char *nb = realloc(line_buf, line_cap);
                        if (!nb) {
                            g_stop = 1;
                            break;
                        }
                        line_buf = nb;
                    }
                    ssize_t r = read(pipe_fd, line_buf + line_len, line_cap - line_len - 1);
                    if (r < 0) {
                        if (errno == EAGAIN || errno == EWOULDBLOCK) break;
                        if (errno == EINTR) continue;
                        trigger_restart = true;
                        break;
                    }
                    if (r == 0) {
                        trigger_restart = true;
                        break;
                    }
                    line_len += (size_t)r;
                    line_buf[line_len] = '\0';

                    size_t start = 0;
                    for (size_t i = 0; i < line_len; i++) {
                        if (line_buf[i] == '\n') {
                            size_t slen = i - start;
                            while (slen > 0 && (line_buf[start + slen - 1] == '\r' || line_buf[start + slen - 1] == ' ')) {
                                slen--;
                            }
                            if (slen > 0 && line_buf[start] == '{') {
                                line_buf[start + slen] = '\0';
                                char track_id[256], alt[32];
                                extract_top_string(line_buf + start, "id", track_id, sizeof(track_id));
                                extract_top_string(line_buf + start, "alt", alt, sizeof(alt));

                                if (strcmp(track_id, retry_track) != 0) {
                                    snprintf(retry_track, sizeof(retry_track), "%s", track_id);
                                    retry_attempts = 0;
                                    next_retry_ms = 0;
                                }

                                uint64_t now = monotonic_ms();
                                if (strcmp(alt, "getting") == 0) {
                                    if (getting_since_ms == 0) getting_since_ms = now;
                                } else {
                                    getting_since_ms = 0;
                                }

                                if (strcmp(alt, "lyric") == 0 && offline_notified) {
                                    offline_notified = false;
                                    const char *net_ok = "{\"type\":\"net\",\"offline\":false}";
                                    ws_send_text(sock, net_ok, strlen(net_ok));
                                }

                                if (alt[0] == '\0') dedup.has_last_lines = false;

                                size_t out_len = 0;
                                char *out = transform_tick(line_buf + start, slen, &dedup, track_id, &out_len);
                                if (out) {
                                    if (!ws_send_text(sock, out, out_len)) g_stop = 1;
                                    free(out);
                                }

                                if (track_id[0] && strcmp(alt, "no_lyric") == 0 && !g_stop) {
                                    if (next_retry_ms == 0) {
                                        if (!check_online()) {
                                            /* Offline: keep forwarding ticks (position/status) so the
                                             * widget can keep saved lyrics in sync; re-check the
                                             * network periodically and restart once it is back. */
                                            if (!offline_notified) {
                                                offline_notified = true;
                                                const char *net_off = "{\"type\":\"net\",\"offline\":true}";
                                                if (!ws_send_text(sock, net_off, strlen(net_off))) g_stop = 1;
                                            }
                                            next_retry_ms = now + 4000ULL;
                                            next_online_check_ms = now + 4000ULL;
                                        } else if (retry_attempts < 2) {
                                            next_retry_ms = now + (retry_attempts == 0 ? 15000ULL : 45000ULL);
                                        }
                                    } else if (now >= next_retry_ms && !offline_notified) {
                                        retry_attempts++;
                                        next_retry_ms = 0;
                                        trigger_restart = true;
                                    }
                                }
                            }
                            start = i + 1;
                            if (g_stop || trigger_restart) break;
                        }
                    }
                    if (start > 0 && start < line_len) {
                        memmove(line_buf, line_buf + start, line_len - start);
                        line_len -= start;
                    } else if (start >= line_len) {
                        line_len = 0;
                    }
                    if (g_stop || trigger_restart) break;
                }
            } else if (pfds[1].revents & (POLLERR | POLLHUP | POLLNVAL)) {
                trigger_restart = true;
            }

            if (!g_stop && !trigger_restart && offline_notified && monotonic_ms() >= next_online_check_ms) {
                next_online_check_ms = monotonic_ms() + 4000ULL;
                if (check_online()) {
                    offline_notified = false;
                    next_retry_ms = 0;
                    const char *net_ok = "{\"type\":\"net\",\"offline\":false}";
                    ws_send_text(sock, net_ok, strlen(net_ok));
                    trigger_restart = true;
                }
            }

            if (!g_stop && !trigger_restart && getting_since_ms > 0) {
                if (monotonic_ms() - getting_since_ms > 25000ULL) {
                    trigger_restart = true;
                }
            }
        }

        kill_child(&child, &pipe_fd);
        if (!g_stop && !trigger_restart) sleep(2);
    }

    free(line_buf);
    close(sock);
    return 0;
}
