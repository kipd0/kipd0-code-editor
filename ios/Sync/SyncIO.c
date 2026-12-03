#include "SyncIO.h"
#include "../Connections/SFTPPrivate.h"
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#ifdef __APPLE__
#include <CommonCrypto/CommonDigest.h>
#else
#include <openssl/evp.h>
#endif

static const char *unsafe = "Path is unsafe, unavailable or changed type. Preview again.";
static const char *listing = "Directory listing incomplete or over the 10,000-entry limit.";
static const char *transfer = "SFTP transfer failed or was interrupted. Reconnect and review.";
static const char *changed = "Destination changed or server refused no-replace publication.";

void ws_sha256(const uint8_t *data, size_t n, uint8_t digest[32]) {
#ifdef __APPLE__
    CC_SHA256(data, (CC_LONG)n, digest);
#else
    EVP_Digest(data, n, digest, NULL, EVP_sha256(), NULL);
#endif
}

static int relative_ok(const char *path) {
    char buffer[WS_PATH_CAP];
    if(strlen(path) >= sizeof(buffer)) return 0;
    if(!*path) return 1;
    strcpy(buffer, path);
    char *rest = buffer, *part;
    while((part = strsep(&rest, "/")) != NULL)
        if(!ws_valid_component(part)) return 0;
    return 1;
}

int ws_local_open(int root, const char *path, int directory) {
    if(!relative_ok(path) || (!*path && !directory)) { errno = EINVAL; return -1; }
    // A fresh open file description also gets an independent readdir offset.
    int fd = openat(root, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if(fd < 0 || !*path) return fd;
    char buffer[WS_PATH_CAP];
    strcpy(buffer, path);
    char *rest = buffer, *part;
    while((part = strsep(&rest, "/")) != NULL) {
        int flags = O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC;
        if(rest || directory) flags |= O_DIRECTORY;
        int next = openat(fd, part, flags);
        int saved = errno;
        close(fd);
        if(next < 0) { errno = saved; return -1; }
        fd = next;
    }
    struct stat info;
    if(fstat(fd, &info) || (directory ? !S_ISDIR(info.st_mode) : !S_ISREG(info.st_mode))) {
        close(fd);
        errno = EINVAL;
        return -1;
    }
    return fd;
}

const char *ws_local_list(int root, const char *path, WSSyncEntry entry, void *ctx) {
    int fd = ws_local_open(root, path, 1);
    if(fd < 0) return unsafe;
    DIR *dir = fdopendir(fd);
    if(!dir) { close(fd); return listing; }
    const char *error = NULL;
    size_t count = 0;
    for(;;) {
        errno = 0;
        struct dirent *item = readdir(dir);
        if(!item) { if(errno) error = listing; break; }
        const char *name = item->d_name;
        if(!strcmp(name, ".") || !strcmp(name, "..")) continue;
        struct stat info;
        if(++count > WS_SYNC_LIMIT || fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW)) { error = listing; break; }
        int kind = S_ISDIR(info.st_mode) ? WS_DIRECTORY : S_ISREG(info.st_mode) ? WS_REGULAR : WS_SPECIAL;
        if(entry(ctx, name, kind)) { error = listing; break; }
    }
    closedir(dir);
    return error;
}

struct WSSync {
    LIBSSH2_SFTP *fs;
    uint64_t read_bytes, written_bytes;
    char parent[WS_PATH_CAP], root[WS_PATH_CAP];
};

static int append(char dst[WS_PATH_CAP], const char *part) {
    size_t n = strlen(dst), len = strlen(part);
    if(!n || n + len + 2 > WS_PATH_CAP) return 0;
    if(dst[n-1] != '/') dst[n++] = '/';
    memcpy(dst + n, part, len + 1);
    return 1;
}

const char *ws_sync_open(WSClient *client, const char *profile, const char *subfolder,
                         WSSync **out, char canonical[WS_PATH_CAP], uint8_t fingerprint[32]) {
    *out = NULL;
    if(!ws_valid_component(subfolder) || subfolder[0] == '.') return unsafe;
    WSSync *s = calloc(1, sizeof(*s));
    if(!s) return "Out of memory.";
    s->fs = ws_open_sftp(client, fingerprint);
    if(!s->fs) { free(s); return "Authenticated SFTP connection required."; }
    int n = libssh2_sftp_realpath(s->fs, profile, s->parent, sizeof(s->parent)-1);
    if(n <= 0 || n >= (int)sizeof(s->parent)-1 || memchr(s->parent, 0, n)) {
        ws_sync_close(s);
        return unsafe;
    }
    s->parent[n] = 0;
    LIBSSH2_SFTP_ATTRIBUTES a;
    if(libssh2_sftp_lstat(s->fs, s->parent, &a) || !(a.flags & LIBSSH2_SFTP_ATTR_PERMISSIONS) ||
       !LIBSSH2_SFTP_S_ISDIR(a.permissions)) {
        ws_sync_close(s);
        return "The configured SFTP root must be an accessible directory.";
    }
    strcpy(s->root, s->parent);
    if(!append(s->root, subfolder)) { ws_sync_close(s); return unsafe; }
    strcpy(canonical, s->root);
    *out = s;
    return NULL;
}

void ws_sync_payload(WSSync *s, uint64_t *read_bytes, uint64_t *written_bytes) {
    *read_bytes = s->read_bytes;
    *written_bytes = s->written_bytes;
}

void ws_sync_close(WSSync *s) {
    libssh2_sftp_shutdown(s->fs);
    free(s);
}

static const char *kind_at(WSSync *s, const char *path, int *kind) {
    LIBSSH2_SFTP_ATTRIBUTES a;
    int rc = libssh2_sftp_lstat(s->fs, path, &a);
    if(rc) {
        unsigned long code = libssh2_sftp_last_error(s->fs);
        if(rc != LIBSSH2_ERROR_SFTP_PROTOCOL ||
           (code != LIBSSH2_FX_NO_SUCH_FILE && code != LIBSSH2_FX_NO_SUCH_PATH)) return unsafe;
        *kind = WS_ABSENT;
    } else if(!(a.flags & LIBSSH2_SFTP_ATTR_PERMISSIONS)) return unsafe;
    else if(LIBSSH2_SFTP_S_ISDIR(a.permissions)) *kind = WS_DIRECTORY;
    else if(LIBSSH2_SFTP_S_ISREG(a.permissions)) *kind = WS_REGULAR;
    else *kind = WS_SPECIAL;
    return NULL;
}

// SFTP v3 has no directory handles for relative opens. Recheck the canonical
// parent and lstat every component for each operation in the dedicated tree.
static const char *resolve(WSSync *s, const char *relative, char path[WS_PATH_CAP], int *kind) {
    if(!relative_ok(relative)) return unsafe;
    char buffer[WS_PATH_CAP];
    int n = libssh2_sftp_realpath(s->fs, s->parent, buffer, sizeof(buffer)-1);
    if(n <= 0 || (size_t)n != strlen(s->parent) || memcmp(buffer, s->parent, n)) return unsafe;
    strcpy(path, s->root);
    const char *err = kind_at(s, path, kind);
    if(err || !*relative) return err;
    strcpy(buffer, relative);
    char *rest = buffer, *part;
    while((part = strsep(&rest, "/")) != NULL) {
        if(*kind != WS_DIRECTORY && *kind != WS_ABSENT) return unsafe;
        if(!append(path, part)) return unsafe;
        if(*kind == WS_ABSENT) continue;
        if((err = kind_at(s, path, kind))) return err;
    }
    return NULL;
}

const char *ws_sync_kind(WSSync *s, const char *relative, int *kind) {
    char path[WS_PATH_CAP];
    return resolve(s, relative, path, kind);
}

const char *ws_sync_list(WSSync *s, const char *relative, WSSyncEntry entry, void *ctx) {
    char path[WS_PATH_CAP], name[WS_PATH_CAP];
    int kind;
    if(resolve(s, relative, path, &kind) || kind != WS_DIRECTORY) return unsafe;
    LIBSSH2_SFTP_HANDLE *dir = libssh2_sftp_opendir(s->fs, path);
    if(!dir) return listing;
    size_t count = 0;
    int n;
    const char *err = NULL;
    LIBSSH2_SFTP_ATTRIBUTES a;
    while((n = libssh2_sftp_readdir(dir, name, sizeof(name)-1, &a)) > 0) {
        if(n >= (int)sizeof(name)-1 || memchr(name, 0, n)) { err = listing; break; }
        name[n] = 0;
        if(!strcmp(name, ".") || !strcmp(name, "..")) continue;
        if(++count > WS_SYNC_LIMIT || !(a.flags & LIBSSH2_SFTP_ATTR_PERMISSIONS)) { err = listing; break; }
        kind = LIBSSH2_SFTP_S_ISDIR(a.permissions) ? WS_DIRECTORY :
               LIBSSH2_SFTP_S_ISREG(a.permissions) ? WS_REGULAR : WS_SPECIAL;
        if(entry(ctx, name, kind)) { err = listing; break; }
    }
    if(libssh2_sftp_closedir(dir) || n < 0) err = listing;
    return err;
}

const char *ws_sync_mkdir(WSSync *s, const char *relative) {
    char path[WS_PATH_CAP];
    int kind;
    if(resolve(s, relative, path, &kind)) return unsafe;
    if(kind == WS_DIRECTORY) return NULL;
    if(kind != WS_ABSENT || libssh2_sftp_mkdir(s->fs, path, 0700)) return unsafe;
    return NULL;
}

const char *ws_sync_hash(WSSync *s, const char *relative, uint8_t digest[32]) {
    char path[WS_PATH_CAP], buf[32768];
    int kind;
    if(resolve(s, relative, path, &kind) || kind != WS_REGULAR) return unsafe;
    LIBSSH2_SFTP_HANDLE *file = libssh2_sftp_open(s->fs, path, LIBSSH2_FXF_READ, 0);
    if(!file) return transfer;
    const char *err = NULL;
#ifdef __APPLE__
    CC_SHA256_CTX ctx;
    CC_SHA256_Init(&ctx);
#else
    EVP_MD_CTX *ctx = EVP_MD_CTX_new();
    if(!ctx || EVP_DigestInit_ex(ctx, EVP_sha256(), NULL) != 1) err = transfer;
#endif
    ssize_t n;
    size_t total = 0;
    while(!err && (n = libssh2_sftp_read(file, buf, sizeof(buf))) != 0) {
        if(n < 0) { err = transfer; break; }
        s->read_bytes += n;
        if((total += n) > WS_MAX_FILE) { err = "Remote file exceeds 8 MiB. Exclude it and preview again."; break; }
#ifdef __APPLE__
        CC_SHA256_Update(&ctx, buf, (CC_LONG)n);
#else
        if(EVP_DigestUpdate(ctx, buf, n) != 1) err = transfer;
#endif
    }
#ifdef __APPLE__
    if(!err) CC_SHA256_Final(digest, &ctx);
#else
    if(!err && EVP_DigestFinal_ex(ctx, digest, NULL) != 1) err = transfer;
    EVP_MD_CTX_free(ctx);
#endif
    if(libssh2_sftp_close(file)) err = transfer;
    return err;
}

// Only random transaction siblings can be staged or unlinked. User paths are
// published or captured with no-replace rename, never opened for truncation.
static int temporary(const char *path, const char *suffix) {
    const char *name = strrchr(path, '/');
    name = name ? name+1 : path;
    const char prefix[] = ".kipd0-sync-";
    if(strncmp(name, prefix, sizeof(prefix)-1)) return 0;
    name += sizeof(prefix)-1;
    size_t n = strspn(name, "0123456789abcdef");
    return n == 32 && !strcmp(name+n, suffix);
}

const char *ws_sync_stage(WSSync *s, const char *relative, const uint8_t *bytes, size_t n,
                          WSSyncProgress progress, void *ctx) {
    char path[WS_PATH_CAP];
    int kind;
    if(n > WS_MAX_FILE || !temporary(relative, ".part") || resolve(s, relative, path, &kind) || kind != WS_ABSENT)
        return unsafe;
    LIBSSH2_SFTP_HANDLE *file = libssh2_sftp_open(s->fs, path,
        LIBSSH2_FXF_CREAT | LIBSSH2_FXF_EXCL | LIBSSH2_FXF_WRITE, 0600);
    if(!file) return transfer;
    size_t sent = 0;
    while(sent < n) {
        size_t block = n - sent < 32768 ? n - sent : 32768;
        ssize_t wrote = libssh2_sftp_write(file, (const char *)bytes + sent, block);
        if(wrote <= 0) break;
        sent += wrote;
        s->written_bytes += wrote;
        if(progress) progress(ctx, sent);
    }
    return (libssh2_sftp_close(file) || sent != n) ? transfer : NULL;
}

const char *ws_sync_stage_mode(WSSync *s, const char *stage, const char *previous, int executable) {
    char path[WS_PATH_CAP];
    int kind;
    unsigned long mode = executable ? 0700 : 0600;
    LIBSSH2_SFTP_ATTRIBUTES a = {0};
    if(previous) {
        if(resolve(s, previous, path, &kind) || kind != WS_REGULAR ||
           libssh2_sftp_lstat(s->fs, path, &a) || !(a.flags & LIBSSH2_SFTP_ATTR_PERMISSIONS)) return unsafe;
        mode = a.permissions & 0777;
    }
    if(!temporary(stage, ".part") || resolve(s, stage, path, &kind) || kind != WS_REGULAR) return unsafe;
    if(libssh2_sftp_lstat(s->fs, path, &a) || !(a.flags & LIBSSH2_SFTP_ATTR_PERMISSIONS)) return unsafe;
    if((a.permissions & 0777) == mode) return NULL;
    a.flags = LIBSSH2_SFTP_ATTR_PERMISSIONS;
    a.permissions = mode;
    return libssh2_sftp_setstat(s->fs, path, &a) ? "Could not preserve file permissions." : NULL;
}

const char *ws_sync_move(WSSync *s, const char *from, const char *to) {
    char source[WS_PATH_CAP], destination[WS_PATH_CAP];
    int kind;
    if(!*from || !*to || resolve(s, from, source, &kind) || kind != WS_REGULAR ||
       resolve(s, to, destination, &kind) || kind != WS_ABSENT) return changed;
    return libssh2_sftp_rename_ex(s->fs, source, strlen(source), destination, strlen(destination), 0)
        ? changed : NULL;
}

const char *ws_sync_cleanup(WSSync *s, const char *relative) {
    char path[WS_PATH_CAP];
    int kind;
    if(!(temporary(relative, ".part") || temporary(relative, ".previous")) || resolve(s, relative, path, &kind)) return unsafe;
    if(kind == WS_ABSENT) return NULL;
    return kind != WS_REGULAR || libssh2_sftp_unlink(s->fs, path) ? transfer : NULL;
}
