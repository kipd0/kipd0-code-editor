#ifndef WORKBENCH_GIT_H
#define WORKBENCH_GIT_H
#include <stddef.h>
#include <stdint.h>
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
int wg_tracking_branches(git_repository *repo, WGRow row, void *ctx);
enum { WG_HISTORY_PAGE = 40, WG_HISTORY_LIMIT = 1000, WG_HISTORY_AUTHOR = 256, WG_HISTORY_MESSAGE = 4096 };
typedef int (*WGCommitRow)(void *context, const char *oid, const char *author, int64_t time,
                           const char *message);
// NULL branch selects HEAD. Subsequent pages use the first page's tip OID.
int wg_history(git_repository *repo, const char *branch, int tracking, const char *tip, size_t offset,
               size_t limit, WGCommitRow row, void *ctx, int *more);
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
enum { WG_PULL, WG_PUSH, WG_FETCH };
int wg_sync(git_repository *repo, int action, WGConnection *connection);
#endif
