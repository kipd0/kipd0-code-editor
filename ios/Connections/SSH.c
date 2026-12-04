#include "SSH.h"
#include <libssh2.h>
#include "SFTPPrivate.h"
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <pthread.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <strings.h>
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>

struct WSClient {
    LIBSSH2_SESSION *session;
    pthread_mutex_t lock;
    int fd, cancelled, authenticated;
    const uint8_t *hash;
};
static pthread_once_t once = PTHREAD_ONCE_INIT;
static int init_result;
static void start(void) { init_result = libssh2_init(0); }

WSClient *ws_new(void) {
    pthread_once(&once, start);
    if(init_result) return NULL;
    WSClient *c = calloc(1, sizeof(*c));
    if(!c) return NULL;
    pthread_mutex_init(&c->lock, NULL);
    c->fd = -1;
    c->session = libssh2_session_init();
    if(!c->session) { ws_free(c); return NULL; }
    libssh2_session_set_timeout(c->session, 12000);
    return c;
}
void ws_cancel(WSClient *c) {
    pthread_mutex_lock(&c->lock);
    c->cancelled = 1;
    if(c->fd >= 0) shutdown(c->fd, SHUT_RDWR);
    pthread_mutex_unlock(&c->lock);
}
void ws_free(WSClient *c) {
    if(!c) return;
    ws_cancel(c);
    if(c->session) {
        libssh2_session_set_blocking(c->session, 1);
        libssh2_session_free(c->session);
    }
    if(c->fd >= 0) close(c->fd);
    pthread_mutex_destroy(&c->lock);
    free(c);
}
const char *ws_connect(WSClient *c, const char *host, int port, uint8_t hash[32]) {
    if(port < 1 || port > 65535 || c->fd >= 0) return "Invalid endpoint.";
    char service[6];
    snprintf(service, sizeof(service), "%d", port);
    struct addrinfo hints = {0}, *addresses = NULL;
    hints.ai_socktype = SOCK_STREAM;
    if(getaddrinfo(host, service, &hints, &addresses)) return "Host lookup failed.";
    int connected = 0;
    for(struct addrinfo *a = addresses; a && !connected; a = a->ai_next) {
        pthread_mutex_lock(&c->lock);
        if(c->cancelled) { pthread_mutex_unlock(&c->lock); break; }
        c->fd = socket(a->ai_family, a->ai_socktype, a->ai_protocol);
        int fd = c->fd;
        pthread_mutex_unlock(&c->lock);
        if(fd < 0) continue;
#ifdef SO_NOSIGPIPE
        int yes = 1;
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &yes, sizeof(yes));
#endif
        int flags = fcntl(fd, F_GETFL);
        if(flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0) {
            int rc = connect(fd, a->ai_addr, a->ai_addrlen);
            if(rc && errno == EINPROGRESS) {
                struct pollfd p = {fd, POLLOUT, 0};
                int error = 1;
                socklen_t n = sizeof(error);
                if(poll(&p, 1, 8000) > 0 && !getsockopt(fd, SOL_SOCKET, SO_ERROR, &error, &n)) rc = error;
            }
            connected = !rc && !fcntl(fd, F_SETFL, flags);
        }
        if(!connected) {
            pthread_mutex_lock(&c->lock);
            close(fd);
            c->fd = -1;
            pthread_mutex_unlock(&c->lock);
        }
    }
    freeaddrinfo(addresses);
    if(!connected) return "Server unreachable or connection cancelled.";
    if(libssh2_session_handshake(c->session, c->fd)) return "SSH negotiation failed.";
    c->hash = (const uint8_t *)libssh2_hostkey_hash(c->session, LIBSSH2_HOSTKEY_HASH_SHA256);
    if(!c->hash) return "Server fingerprint unavailable.";
    memcpy(hash, c->hash, 32);
    return NULL;
}
const char *ws_auth(WSClient *c, const uint8_t pin[32], const char *user, const char *secret, int key) {
    if(!pin || !c->hash || memcmp(pin, c->hash, 32)) return "Server host key does not match the trusted fingerprint.";
    int rc = key ? libssh2_userauth_publickey_frommemory(c->session, user, strlen(user), NULL, 0, secret, strlen(secret), NULL)
                 : libssh2_userauth_password(c->session, user, secret);
    if(rc) return "SSH authentication failed.";
    c->authenticated = 1;
    return NULL;
}
const char *ws_command(WSClient *c, const char *command, int pty, int *status,
                       WSOutput output, WSInput input, void *context) {
    return ws_command_wake(c, command, pty, status, output, input, context, -1);
}
const char *ws_command_wake(WSClient *c, const char *command, int pty, int *status,
                            WSOutput output, WSInput input, void *context, int wake_fd) {
    return ws_command_flow(c, command, pty, status, output, input, context, wake_fd, NULL);
}

const char *ws_command_flow(WSClient *c, const char *command, int pty, int *status,
                            WSOutput output, WSInput input, void *context, int wake_fd, WSReadReady read_ready) {
    int terminal = pty == WS_PTY_SHELL || pty == WS_PTY_EXEC;
    if(terminal) {
        int enabled = 1;
        setsockopt(c->fd, IPPROTO_TCP, TCP_NODELAY, &enabled, sizeof(enabled));
    }
    if(!c->authenticated) return "Authentication required.";
    LIBSSH2_CHANNEL *ch = libssh2_channel_open_session(c->session);
    if(!ch) return "Server refused a session.";
    const char *err = "Remote channel failed or disconnected.";
    if(terminal && libssh2_channel_request_pty(ch, "xterm-256color")) goto done;
    if(pty == WS_PTY_SHELL ? libssh2_channel_shell(ch) : libssh2_channel_exec(ch, command)) goto done;
    if(!pty && libssh2_channel_send_eof(ch)) goto done;
    libssh2_session_set_blocking(c->session, 0);
    uint8_t incoming[16384], outgoing[4096];
    size_t pending = 0, offset = 0;
    int cols = 0, rows = 0;
    for(;;) {
        int progress = 0;
        int can_read = !read_ready || read_ready(context);
        for(int stream = 0; can_read && stream <= 1; ++stream) {
            ssize_t n = libssh2_channel_read_ex(ch, stream, (char *)incoming, sizeof(incoming));
            if(n > 0) {
                output(context, incoming, n, stream);
                can_read = !read_ready || read_ready(context);
                progress = 1;
            } else if(n < 0 && n != LIBSSH2_ERROR_EAGAIN) goto done;
        }
        // Acknowledge the last rendered bytes before reporting a normal exit.
        if(!progress && can_read && libssh2_channel_eof(ch)) break;
        if(pty && !pending && !cols) {
            pending = input(context, outgoing, sizeof(outgoing), &cols, &rows);
            if(pending > sizeof(outgoing)) goto done;
            offset = 0;
        }
        if(cols > 0) {
            int rc = libssh2_channel_request_pty_size(ch, cols, rows);
            if(!rc) { cols = 0; progress = 1; }
            else if(rc != LIBSSH2_ERROR_EAGAIN) goto done;
        }
        if(pending && !cols) {
            ssize_t n = libssh2_channel_write(ch, (char *)outgoing + offset, pending);
            if(n > 0) { offset += n; pending -= n; progress = 1; }
            else if(n < 0 && n != LIBSSH2_ERROR_EAGAIN) goto done;
        }
        if(!progress) {
            // While the renderer holds a chunk, ignore unread output in the
            // socket unless an outstanding send needs to read protocol traffic.
            short events = can_read ? POLLIN : 0;
            if(pending || cols) {
                int blocked = libssh2_session_block_directions(c->session);
                if(!blocked || (blocked & LIBSSH2_SESSION_BLOCK_INBOUND)) events |= POLLIN;
                if(blocked & LIBSSH2_SESSION_BLOCK_OUTBOUND) events |= POLLOUT;
            }
            struct pollfd fds[] = {{c->fd, events, 0}, {wake_fd, POLLIN, 0}};
            if(poll(fds, 2, wake_fd >= 0 ? -1 : 25) < 0 && errno != EINTR) goto done;
            if(fds[1].revents & POLLIN) {
                char signals[256];
                ssize_t n = read(wake_fd, signals, sizeof(signals));
                if(n == 0 || (n < 0 && errno != EINTR && errno != EAGAIN && errno != EWOULDBLOCK)) goto done;
            }
            if(fds[1].revents & (POLLERR | POLLNVAL | POLLHUP)) goto done;
            if(fds[0].revents & (POLLERR | POLLNVAL | POLLHUP)) goto done;
        }
    }
    libssh2_session_set_blocking(c->session, 1);
    if(!libssh2_channel_close(ch)) {
        *status = libssh2_channel_get_exit_status(ch);
        err = *status < 0 ? "Channel closed without a confirmed exit status." : NULL;
    }
done:
    libssh2_session_set_blocking(c->session, 1);
    libssh2_channel_free(ch);
    return err;
}

// One framed request per authenticated, non-PTY channel. Drop remote stderr:
// shell diagnostics and banners are not protocol data.
const char *ws_helper(WSClient *c, const uint8_t *frame, size_t length,
                      uint8_t *reply, size_t capacity, size_t *received) {
    if(!c->authenticated || length < 5 || length > 1048581 || capacity > 65536)
        return "Invalid helper request.";
    LIBSSH2_CHANNEL *ch = libssh2_channel_open_session(c->session);
    if(!ch) return "Could not open helper channel.";
    const char *err = "Helper unavailable or incompatible. Check installation or turn off persistent jobs.";
    if(libssh2_channel_handle_extended_data2(ch, LIBSSH2_CHANNEL_EXTENDED_DATA_IGNORE) ||
       libssh2_channel_exec(ch, "exec \"$HOME/.local/bin/kipd0-helper\" stdio")) goto done;
    for(size_t offset = 0; offset < length;) {
        ssize_t n = libssh2_channel_write(ch, (const char *)frame + offset, length - offset);
        if(n <= 0) goto done;
        offset += (size_t)n;
    }
    if(libssh2_channel_send_eof(ch)) goto done;
    *received = 0;
    while(*received < capacity) {
        ssize_t n = libssh2_channel_read(ch, (char *)reply + *received, capacity - *received);
        if(n < 0) goto done;
        if(!n) break;
        *received += (size_t)n;
    }
    if(*received < capacity && libssh2_channel_eof(ch) && !libssh2_channel_close(ch)
       && libssh2_channel_get_exit_status(ch) == 0) err = NULL;
done:
    libssh2_channel_free(ch);
    return err;
}

LIBSSH2_SFTP *ws_open_sftp(WSClient *c, uint8_t *fingerprint) {
    if(!c->authenticated) return NULL;
    if(fingerprint) memcpy(fingerprint, c->hash, 32);
    return libssh2_sftp_init(c->session);
}

int ws_valid_component(const char *s) {
    size_t n = strlen(s);
    if(!n || n > 255 || s[n-1] == '.' || s[n-1] == ' ' || strpbrk(s, "/\\:*?\"<>|")) return 0;
    for(size_t i = 0; i < n; ++i) if((unsigned char)s[i] < 32 || s[i] == 127) return 0;
    const char *devices[] = {"CON", "PRN", "AUX", "NUL", "CONIN$", "CONOUT$"};
    size_t base = strcspn(s, ".");
    while(base && s[base-1] == ' ') --base;
    if(base == 5 && (!strncasecmp(s, "COM", 3) || !strncasecmp(s, "LPT", 3)) &&
       (unsigned char)s[3] == 0xc2 && ((unsigned char)s[4] == 0xb9 ||
       (unsigned char)s[4] == 0xb2 || (unsigned char)s[4] == 0xb3)) return 0;
    for(size_t i = 0; i < sizeof(devices)/sizeof(*devices); ++i)
        if(base == strlen(devices[i]) && !strncasecmp(s, devices[i], base)) return 0;
    if(base == 4 && (!strncasecmp(s, "COM", 3) || !strncasecmp(s, "LPT", 3)) && s[3] >= '0' && s[3] <= '9') return 0;
    return 1;
}
const char *ws_files(WSClient *c, const char *root, const char *relative, int op,
                     const uint8_t *upload, size_t length, WSEntry entry, WSOutput output, void *ctx) {
    if(!c->authenticated) return "Authentication required.";
    if(length > WS_MAX_FILE || strlen(relative) >= 4096 || (*relative && relative[strlen(relative)-1] == '/')
       || (op != WS_LIST && !*relative)) return "Invalid path or transfer exceeds 8 MiB.";
    LIBSSH2_SFTP *fs = ws_open_sftp(c, NULL);
    if(!fs) return "SFTP subsystem unavailable.";
    LIBSSH2_SFTP_HANDLE *file = NULL;
    char path[4096], parts[4096], temp[4096] = "";
    const char *err = "Remote path unavailable, unsafe or unsupported.";
    int n = libssh2_sftp_realpath(fs, root, path, sizeof(path)-1);
    if(n <= 0 || n >= (int)sizeof(path)-1 || memchr(path, 0, n)) goto done;
    path[n] = 0;
    strcpy(parts, relative);
    char *rest = parts;
    while(*rest) {
        char *part = strsep(&rest, "/");
        if(!ws_valid_component(part)) goto done;
        size_t used = strlen(path);
        if(used + strlen(part) + 2 >= sizeof(path)) goto done;
        if(path[used-1] != '/') strcat(path, "/");
        strcat(path, part);
        if(!rest && op == WS_PUT) break;
        LIBSSH2_SFTP_ATTRIBUTES a;
        if(libssh2_sftp_lstat(fs, path, &a) || !(a.flags & LIBSSH2_SFTP_ATTR_PERMISSIONS)) goto done;
        if(rest || op == WS_LIST) {
            if(!LIBSSH2_SFTP_S_ISDIR(a.permissions)) goto done;
        } else if(!LIBSSH2_SFTP_S_ISREG(a.permissions)) goto done;
        if(!rest) break;
    }
    if(op == WS_LIST) {
        file = libssh2_sftp_opendir(fs, path);
        if(!file) goto done;
        char name[1024];
        LIBSSH2_SFTP_ATTRIBUTES a;
        int count = 0;
        while((n = libssh2_sftp_readdir(file, name, sizeof(name)-1, &a)) > 0) {
            if(++count > 4096) { err = "Directory exceeds the 4096 entry limit."; goto done; }
            name[n] = 0;
            if(memchr(name, 0, n) || !ws_valid_component(name) || !(a.flags & LIBSSH2_SFTP_ATTR_PERMISSIONS)) continue;
            if(LIBSSH2_SFTP_S_ISREG(a.permissions) || LIBSSH2_SFTP_S_ISDIR(a.permissions))
                entry(ctx, name, LIBSSH2_SFTP_S_ISDIR(a.permissions));
        }
        if(n < 0) goto done;
    } else if(op == WS_GET) {
        file = libssh2_sftp_open(fs, path, LIBSSH2_FXF_READ, 0);
        if(!file) goto done;
        char buf[32768];
        size_t total = 0;
        ssize_t got;
        while((got = libssh2_sftp_read(file, buf, sizeof(buf))) > 0) {
            if((total += got) > WS_MAX_FILE) { err = "Download exceeds 8 MiB."; goto done; }
            output(ctx, (uint8_t *)buf, got, 0);
        }
        if(got < 0) goto done;
    } else if(op == WS_PUT) {
        // Publish a complete new file using SFTP v3 no-replace rename.
        const char *slash = strrchr(path, '/');
        if(!slash) goto done;
        unsigned char random[16];
        arc4random_buf(random, sizeof(random));
        size_t base = slash - path + 1;
        if(base + 48 >= sizeof(temp)) goto done;
        memcpy(temp, path, base);
        strcpy(temp+base, ".kipd0-");
        for(size_t i = 0; i < sizeof(random); ++i) snprintf(temp+base+7+i*2, 3, "%02x", random[i]);
        file = libssh2_sftp_open(fs, temp, LIBSSH2_FXF_WRITE|LIBSSH2_FXF_CREAT|LIBSSH2_FXF_EXCL, 0600);
        if(!file) { temp[0] = 0; goto done; }
        size_t sent = 0;
        while(sent < length) {
            size_t chunk = length-sent;
            if(chunk > 32768) chunk = 32768;
            ssize_t wrote = libssh2_sftp_write(file, (const char *)upload+sent, chunk);
            if(wrote <= 0) goto done;
            sent += wrote;
        }
        int rc = libssh2_sftp_close(file);
        file = NULL;
        if(rc || libssh2_sftp_rename_ex(fs, temp, strlen(temp), path, strlen(path), 0)) {
            err = "Upload could not publish a new file. Check for an existing name or lost connection.";
            goto done;
        }
        temp[0] = 0;
    } else goto done;
    err = NULL;
done:
    if(file && libssh2_sftp_close_handle(file)) err = "Remote file close failed.";
    if(*temp) libssh2_sftp_unlink(fs, temp);
    libssh2_sftp_shutdown(fs);
    return err;
}

// A single authenticated worker owns the listener and all direct-tcpip channels.
// Limit concurrent browser connections and buffer only one downstream chunk each.
typedef struct {
    int fd, input_eof, output_eof;
    LIBSSH2_CHANNEL *channel;
    char data[16384];
    size_t offset, length;
} ForwardPeer;

static void forward_close(ForwardPeer *p) {
    close(p->fd);
    libssh2_channel_free(p->channel);
    p->channel = NULL;
}

static int forward_step(WSClient *c, ForwardPeer *p) {
    char upload[8192];
    if(!p->input_eof) {
        ssize_t n = recv(p->fd, upload, sizeof(upload), 0);
        if(n == 0) {
            p->input_eof = 1;
            if(libssh2_channel_send_eof(p->channel)) return -1;
        } else if(n > 0) {
            for(ssize_t i = 0; i < n;) {
                ssize_t written = libssh2_channel_write(p->channel, upload + i, (size_t)(n-i));
                if(written <= 0) return -1;
                i += written;
            }
        } else if(errno != EINTR && errno != EAGAIN && errno != EWOULDBLOCK) return -1;
    }
    if(p->output_eof) return p->input_eof ? -1 : 0;
    if(!p->length) {
        libssh2_session_set_blocking(c->session, 0);
        ssize_t n = libssh2_channel_read(p->channel, p->data, sizeof(p->data));
        libssh2_session_set_blocking(c->session, 1);
        if(n == LIBSSH2_ERROR_EAGAIN) return 0;
        if(n < 0) return -1;
        if(n == 0) {
            if(libssh2_channel_eof(p->channel)) {
                p->output_eof = 1;
                shutdown(p->fd, SHUT_WR);
            }
            return p->output_eof && p->input_eof ? -1 : 0;
        }
        p->length = (size_t)n;
        p->offset = 0;
    }
    ssize_t sent = send(p->fd, p->data + p->offset, p->length, MSG_NOSIGNAL);
    if(sent > 0) { p->offset += (size_t)sent; p->length -= (size_t)sent; }
    else if(sent == 0 || (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR)) return -1;
    return 0;
}

const char *ws_forward(WSClient *c, int port, WSPortReady ready, void *ctx) {
    if(!c->authenticated || port < 1 || port > 65535 || !ready) return "Invalid forwarding session.";
    int listener = socket(AF_INET, SOCK_STREAM, 0);
    if(listener < 0) return "Cannot create preview listener.";
    struct sockaddr_in local = { .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK) };
    socklen_t size = sizeof(local);
    const char *error = "Cannot bind local preview port.";
    enum { slots = 8 };
    ForwardPeer peers[slots] = {0};
    if(bind(listener, (struct sockaddr *)&local, size) || listen(listener, slots) ||
       getsockname(listener, (struct sockaddr *)&local, &size) || fcntl(listener, F_SETFL, O_NONBLOCK)) goto done;
    libssh2_keepalive_config(c->session, 0, 5);
    ready(ctx, ntohs(local.sin_port));
    error = "Preview SSH session disconnected.";
    for(;;) {
        struct pollfd fds[2 + slots] = {{listener, POLLIN, 0}, {c->fd, POLLIN, 0}};
        int active = 0;
        for(int i = 0; i < slots; ++i) {
            ForwardPeer *p = &peers[i];
            fds[i+2].fd = p->channel ? p->fd : -1;
            if(p->channel) {
                ++active;
                fds[i+2].events = (p->input_eof ? 0 : POLLIN) | (p->length ? POLLOUT : 0);
            }
        }
        if(!active) fds[1].fd = -1;
        if(poll(fds, slots+2, active ? 20 : 1000) < 0) { if(errno == EINTR) continue; break; }
        pthread_mutex_lock(&c->lock);
        int cancelled = c->cancelled;
        pthread_mutex_unlock(&c->lock);
        if(cancelled || (fds[1].revents & (POLLHUP | POLLERR | POLLNVAL))) break;
        if(!active || (fds[1].revents & POLLIN)) {
            char byte;
            ssize_t peek = recv(c->fd, &byte, 1, MSG_PEEK | MSG_DONTWAIT);
            if(peek == 0 || (peek < 0 && errno != EINTR && errno != EAGAIN && errno != EWOULDBLOCK)) break;
        }
        if(libssh2_keepalive_send(c->session, NULL)) break;
        if(fds[0].revents & POLLIN) {
            int fd = accept(listener, NULL, NULL);
            if(fd >= 0) {
                int i = 0;
                while(i < slots && peers[i].channel) ++i;
                if(i < slots && !fcntl(fd, F_SETFL, O_NONBLOCK)) {
                    LIBSSH2_CHANNEL *ch = libssh2_channel_direct_tcpip_ex(c->session, "127.0.0.1", port, "127.0.0.1", 0);
                    if(!ch) { close(fd); error = "SSH server refused the loopback destination."; break; }
                    peers[i] = (ForwardPeer){ .fd = fd, .channel = ch };
                } else close(fd);
            }
        }
        for(int i = 0; i < slots; ++i)
            if(peers[i].channel && forward_step(c, &peers[i]) < 0) forward_close(&peers[i]);
    }
done:
    close(listener);
    for(int i = 0; i < slots; ++i) if(peers[i].channel) forward_close(&peers[i]);
    return error;
}
