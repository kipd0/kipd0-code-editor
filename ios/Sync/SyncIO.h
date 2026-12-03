#ifndef WORKBENCH_SYNC_IO_H
#define WORKBENCH_SYNC_IO_H
#include "../Connections/SSH.h"

enum { WS_ABSENT, WS_REGULAR, WS_DIRECTORY, WS_SPECIAL };
enum { WS_PATH_CAP = 4096, WS_SYNC_LIMIT = 10000 };
typedef int (*WSSyncEntry)(void *, const char *name, int kind);
typedef void (*WSSyncProgress)(void *, size_t bytes);
void ws_sha256(const uint8_t *, size_t length, uint8_t digest[32]);

// The caller owns the root fd. All descendants are opened relative to directory
// descriptors with O_NOFOLLOW, including during a reread after preview.
int ws_local_open(int root, const char *relative, int directory);
const char *ws_local_list(int root, const char *relative, WSSyncEntry, void *);

typedef struct WSSync WSSync;
const char *ws_sync_open(WSClient *, const char *profile_root, const char *subfolder,
                         WSSync **out, char canonical[WS_PATH_CAP], uint8_t fingerprint[32]);
void ws_sync_close(WSSync *);
void ws_sync_payload(WSSync *, uint64_t *read_bytes, uint64_t *written_bytes);
const char *ws_sync_kind(WSSync *, const char *path, int *kind);
const char *ws_sync_list(WSSync *, const char *path, WSSyncEntry, void *);
const char *ws_sync_mkdir(WSSync *, const char *path);
const char *ws_sync_hash(WSSync *, const char *path, uint8_t digest[32]);
const char *ws_sync_stage(WSSync *, const char *temporary, const uint8_t *, size_t, WSSyncProgress, void *);
const char *ws_sync_stage_mode(WSSync *, const char *temporary, const char *previous, int executable);
const char *ws_sync_move(WSSync *, const char *source, const char *destination);
const char *ws_sync_cleanup(WSSync *, const char *temporary);
#endif
