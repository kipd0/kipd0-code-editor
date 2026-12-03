// Command adapter for the app backend. Only the test executable accepts a file remote.
#include "../Git/WorkbenchGit.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static int print(void *ctx, const char *value, int flags) {
    (void)ctx;
    printf("%d %s\n", flags, value);
    return 0;
}

int main(int argc, char **argv) {
    if (argc < 3) return 2;
    wg_start();
    git_repository *repo = NULL;
    const char *path = argv[1], *cmd = argv[2];
    const char *arg = argc > 3 ? argv[3] : "";
    WGConnection connection = { .url = arg, .user = "tester",
        .password = getenv("TEST_PASSWORD") ? getenv("TEST_PASSWORD") : "" };
    int rc;
    if (!strcmp(cmd, "init")) rc = wg_init(path);
    else if (!strcmp(cmd, "clone")) rc = wg_clone(path, &connection);
    else if ((rc = wg_open(&repo, path)) == 0) {
        if (!strcmp(cmd, "stage")) rc = wg_stage(repo, arg, 1);
        else if (!strcmp(cmd, "unstage")) rc = wg_stage(repo, arg, 0);
        else if (!strcmp(cmd, "commit")) rc = wg_commit(repo, "Test", "test@example.invalid", arg);
        else if (!strcmp(cmd, "status")) rc = wg_status(repo, print, NULL);
        else if (!strcmp(cmd, "branches")) rc = wg_branches(repo, print, NULL);
        else if (!strcmp(cmd, "origin")) rc = wg_set_origin(repo, arg);
        else if (!strcmp(cmd, "diff") || !strcmp(cmd, "cached")) rc = wg_diff(repo, arg, !strcmp(cmd, "cached"), print, NULL);
        else if (!strcmp(cmd, "create") || !strcmp(cmd, "switch")) rc = wg_branch(repo, arg, !strcmp(cmd, "create"));
        else if (!strcmp(cmd, "push") || !strcmp(cmd, "pull")) rc = wg_sync(repo, !strcmp(cmd, "push"), &connection);
        else return 2;
    }
    if (rc < 0) fprintf(stderr, "%s\n", wg_error());
    wg_close(repo);
    return rc < 0;
}
