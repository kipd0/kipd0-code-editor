#ifndef WORKBENCH_GIT_H
#define WORKBENCH_GIT_H
#include "../Connections/SSH.h"
#include <stddef.h>
typedef struct git_repository git_repository;
typedef int (*WGRow)(void *context, const char *value, int flags);
enum { WG_STAGED = 1, WG_WORKTREE = 2, WG_CONFLICT = 4 };
void wg_start(void);
const char *wg_error(void);
int wg_init(const char *path);
int wg_open(git_repository **repo, const char *path);
void wg_close(git_repository *repo);
int wg_status(git_repository *repo, WGRow row, void *ctx);
int wg_branches(git_repository *repo, WGRow row, void *ctx);
int wg_diff(git_repository *repo, const char *path, int staged, WGRow chunk, void *ctx);
int wg_stage(git_repository *repo, const char *path, int stage);
int wg_commit(git_repository *repo, const char *name, const char *email, const char *message);
int wg_branch(git_repository *repo, const char *name, int create);
int wg_set_origin(git_repository *repo, const char *url);
int wg_origin(git_repository *repo, WGRow row, void *ctx);
typedef struct {
    const char *url, *user, *password;
    int used, rejected;
    int (*cancelled)(void *);
    void *context;
} WGConnection;
int wg_clone(const char *path, WGConnection *connection);
int wg_sync(git_repository *repo, int push, WGConnection *connection);
#endif
