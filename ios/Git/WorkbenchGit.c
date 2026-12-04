#include "WorkbenchGit.h"
#include <git2.h>
#include <git2/sys/errors.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <limits.h>

#define TRY(expr) do { if ((rc = (expr)) < 0) goto done; } while (0)

static int fail(const char *reason) {
    git_error_set_str(GIT_ERROR_INVALID, reason);
    return -1;
}

void wg_start(void) {
    git_libgit2_init();
    git_libgit2_opts(GIT_OPT_SET_SERVER_CONNECT_TIMEOUT, 15000);
    git_libgit2_opts(GIT_OPT_SET_SERVER_TIMEOUT, 30000);
}
const char *wg_error(void) {
    const git_error *error = git_error_last();
    return error ? error->message : "Git operation failed.";
}
void wg_close(git_repository *repo) { git_repository_free(repo); }

int wg_open(git_repository **repo, const char *path) {
    char dotgit[PATH_MAX], real_root[PATH_MAX], real_workdir[PATH_MAX];
    struct stat st;
    if (snprintf(dotgit, sizeof(dotgit), "%s/.git", path) >= (int)sizeof(dotgit) ||
        lstat(dotgit, &st) || !S_ISDIR(st.st_mode))
        return fail("Select a repository with its own .git directory.");
    int rc = git_repository_open_ext(repo, path, GIT_REPOSITORY_OPEN_NO_SEARCH, NULL);
    if (rc < 0) return rc;
    if (!git_repository_workdir(*repo) || !realpath(path, real_root) ||
        !realpath(git_repository_workdir(*repo), real_workdir) || strcmp(real_root, real_workdir)) {
        git_repository_free(*repo);
        *repo = NULL;
        return fail("The repository worktree must be the selected project.");
    }
    return 0;
}

int wg_init(const char *path) {
    git_repository_init_options options = GIT_REPOSITORY_INIT_OPTIONS_INIT;
    options.flags = GIT_REPOSITORY_INIT_NO_REINIT;
    options.initial_head = "main";
    git_repository *repo = NULL;
    int rc = git_repository_init_ext(&repo, path, &options);
    git_repository_free(repo);
    return rc;
}

static int head_tree(git_tree **tree, git_repository *repo) {
    if (git_repository_head_unborn(repo) == 1) return 0;
    return git_revparse_single((git_object **)tree, repo, "HEAD^{tree}");
}

int wg_status(git_repository *repo, WGRow row, void *ctx) {
    git_status_list *list = NULL;
    git_status_options opts = GIT_STATUS_OPTIONS_INIT;
    opts.flags = GIT_STATUS_OPT_INCLUDE_UNTRACKED | GIT_STATUS_OPT_RECURSE_UNTRACKED_DIRS;
    int rc = git_status_list_new(&list, repo, &opts);
    if (rc < 0) return rc;
    for (size_t i = 0; i < git_status_list_entrycount(list); ++i) {
        const git_status_entry *e = git_status_byindex(list, i);
        const git_diff_delta *delta = e->index_to_workdir ? e->index_to_workdir : e->head_to_index;
        if (!delta) continue;
        int flags = (e->head_to_index ? WG_STAGED : 0) | (e->index_to_workdir ? WG_WORKTREE : 0);
        if (e->status & GIT_STATUS_CONFLICTED) flags |= WG_CONFLICT;
        if (row(ctx, delta->new_file.path, flags)) break;
    }
    git_status_list_free(list);
    return 0;
}

int wg_branches(git_repository *repo, WGRow row, void *ctx) {
    git_reference *ref = NULL;
    git_branch_iterator *it = NULL;
    git_branch_t kind;
    int rc = git_branch_iterator_new(&it, repo, GIT_BRANCH_LOCAL);
    if (rc < 0) return rc;
    while ((rc = git_branch_next(&ref, &kind, it)) == 0) {
        row(ctx, git_reference_shorthand(ref), git_branch_is_head(ref));
        git_reference_free(ref);
    }
    git_branch_iterator_free(it);
    return rc == GIT_ITEROVER ? 0 : rc;
}

int wg_tracking_branches(git_repository *repo, WGRow row, void *ctx) {
    git_reference *ref = NULL;
    git_reference_iterator *it = NULL;
    int rc = git_reference_iterator_glob_new(&it, repo, "refs/remotes/origin/*");
    if (rc < 0) return rc;
    while ((rc = git_reference_next(&ref, it)) == 0) {
        if (git_reference_type(ref) == GIT_REFERENCE_DIRECT) row(ctx, git_reference_shorthand(ref), 0);
        git_reference_free(ref);
    }
    git_reference_iterator_free(it);
    return rc == GIT_ITEROVER ? 0 : rc;
}

int wg_history(git_repository *repo, const char *branch, int tracking, const char *tip, size_t offset,
               size_t limit, WGCommitRow row, void *ctx, int *more) {
    if (!limit || limit > WG_HISTORY_PAGE || offset >= WG_HISTORY_LIMIT ||
        limit > WG_HISTORY_LIMIT - offset || (offset && !tip))
        return fail("Invalid history page.");

    git_reference *ref = NULL;
    git_revwalk *walk = NULL;
    git_commit *commit = NULL;
    git_oid start, next;
    int rc = 0;
    *more = 0;
    if (tip) {
        TRY(git_oid_fromstr(&start, tip));
    } else {
        if (branch) {
            TRY(git_branch_lookup(&ref, repo, branch, tracking ? GIT_BRANCH_REMOTE : GIT_BRANCH_LOCAL));
        } else {
            rc = git_repository_head(&ref, repo);
            if (rc == GIT_EUNBORNBRANCH) return 0;
            if (rc < 0) goto done;
        }
        const git_oid *target = git_reference_target(ref);
        if (!target) { rc = fail("Cannot resolve the history reference."); goto done; }
        start = *target;
    }
    TRY(git_revwalk_new(&walk, repo));
    // Time order walks lazily. Topological sorting would traverse the whole graph first.
    TRY(git_revwalk_sorting(walk, GIT_SORT_TIME));
    TRY(git_revwalk_push(walk, &start));
    for (size_t i = 0; (rc = git_revwalk_next(&next, walk)) == 0; ++i) {
        if (i >= offset + limit) { *more = 1; break; }
        if (i < offset) continue;
        TRY(git_commit_lookup(&commit, repo, &next));
        const git_signature *author = git_commit_author(commit);
        char oid[GIT_OID_HEXSZ + 1];
        git_oid_tostr(oid, sizeof(oid), &next);
        if (row(ctx, oid, author->name, author->when.time, git_commit_message(commit))) {
            rc = fail("History request cancelled.");
            goto done;
        }
        git_commit_free(commit);
        commit = NULL;
    }
done:
    git_commit_free(commit);
    git_revwalk_free(walk);
    git_reference_free(ref);
    return rc == GIT_ITEROVER ? 0 : rc;
}

static int idle(git_repository *repo) {
    return git_repository_state(repo) == GIT_REPOSITORY_STATE_NONE ? 0 :
        fail("Finish the pending repository operation before changing Git state.");
}

int wg_stage(git_repository *repo, const char *path, int stage) {
    git_index *idx = NULL;
    git_tree *tree = NULL;
    git_tree_entry *entry = NULL;
    unsigned status = 0;
    int rc;
    TRY(idle(repo));
    TRY(git_status_file(&status, repo, path));
    if (status & (GIT_STATUS_CONFLICTED | GIT_STATUS_IGNORED))
        return fail("Conflicted or ignored files cannot be staged here.");
    TRY(git_repository_index(&idx, repo));
    if (stage && !(status & GIT_STATUS_WT_DELETED)) {
        TRY(git_index_add_bypath(idx, path));
    } else if (stage) {
        TRY(git_index_remove_bypath(idx, path));
    } else {
        TRY(head_tree(&tree, repo));
        rc = tree ? git_tree_entry_bypath(&entry, tree, path) : GIT_ENOTFOUND;
        if (rc == GIT_ENOTFOUND) { TRY(git_index_remove_bypath(idx, path)); }
        else {
            if (rc < 0) goto done;
            git_index_entry restored = {0};
            restored.path = path;
            restored.id = *git_tree_entry_id(entry);
            restored.mode = git_tree_entry_filemode(entry);
            TRY(git_index_add(idx, &restored));
        }
    }
    TRY(git_index_write(idx));
done:
    git_tree_entry_free(entry);
    git_tree_free(tree);
    git_index_free(idx);
    return rc;
}

typedef struct { WGRow chunk; void *ctx; size_t bytes; } Patch;
static int print_line(const git_diff_delta *delta, const git_diff_hunk *hunk,
                      const git_diff_line *line, void *payload) {
    (void)delta; (void)hunk;
    Patch *patch = payload;
    if (line->content_len > 256 * 1024 - patch->bytes) {
        patch->chunk(patch->ctx, "\n[Diff preview truncated]\n", 0);
        return GIT_EUSER;
    }
    patch->bytes += line->content_len;
    char *content = strndup(line->content, line->content_len);
    if (!content) return fail("Insufficient memory for diff.");
    patch->chunk(patch->ctx, content, line->origin);
    free(content);
    return 0;
}

int wg_diff(git_repository *repo, const char *path, int staged, WGRow chunk, void *ctx) {
    git_diff_options opts = GIT_DIFF_OPTIONS_INIT;
    opts.flags = GIT_DIFF_DISABLE_PATHSPEC_MATCH | GIT_DIFF_INCLUDE_UNTRACKED |
        GIT_DIFF_SHOW_UNTRACKED_CONTENT | GIT_DIFF_RECURSE_UNTRACKED_DIRS;
    opts.pathspec.strings = (char **)&path;
    opts.pathspec.count = 1;
    opts.max_size = 2 * 1024 * 1024;
    git_tree *tree = NULL;
    git_diff *diff = NULL;
    Patch patch = {chunk, ctx, 0};
    int rc;
    if (staged) {
        TRY(head_tree(&tree, repo));
        TRY(git_diff_tree_to_index(&diff, repo, tree, NULL, &opts));
    } else { TRY(git_diff_index_to_workdir(&diff, repo, NULL, &opts)); }
    rc = git_diff_print(diff, GIT_DIFF_FORMAT_PATCH, print_line, &patch);
    if (rc == GIT_EUSER) rc = 0;
done:
    git_diff_free(diff);
    git_tree_free(tree);
    return rc;
}

int wg_commit(git_repository *repo, const char *name, const char *email, const char *message) {
    git_index *idx = NULL;
    git_signature *author = NULL;
    git_commit *parent = NULL;
    git_tree *tree = NULL;
    git_oid oid;
    int rc;
    if (!*message || !*name || !*email) return fail("Enter a name, email and commit message.");
    TRY(idle(repo));
    if (git_repository_head_detached(repo) == 1) return fail("Switch to a local branch first.");
    TRY(git_repository_index(&idx, repo));
    TRY(git_index_write_tree(&oid, idx));
    TRY(git_tree_lookup(&tree, repo, &oid));
    if (git_repository_head_unborn(repo) != 1) {
        TRY(git_revparse_single((git_object **)&parent, repo, "HEAD^{commit}"));
        if (git_oid_equal(&oid, git_commit_tree_id(parent))) { rc = fail("No staged changes."); goto done; }
    } else if (!git_index_entrycount(idx)) { rc = fail("Stage a file first."); goto done; }
    TRY(git_signature_now(&author, name, email));
    TRY(git_commit_create(&oid, repo, "HEAD", author, author, NULL, message, tree,
                          parent ? 1 : 0, parent ? (const git_commit **)&parent : NULL));
done:
    git_tree_free(tree);
    git_commit_free(parent);
    git_signature_free(author);
    git_index_free(idx);
    return rc;
}

static int clean(git_repository *repo) {
    git_status_list *list = NULL;
    git_status_options opts = GIT_STATUS_OPTIONS_INIT;
    // Refuse to switch over staged, unstaged or untracked work.
    opts.flags = GIT_STATUS_OPT_INCLUDE_UNTRACKED;
    int rc = git_status_list_new(&list, repo, &opts);
    if (rc == 0 && git_status_list_entrycount(list)) rc = fail("Commit or move local changes before switching or pulling.");
    git_status_list_free(list);
    return rc;
}

static int checkout(git_repository *repo, git_object *target) {
    git_checkout_options opts = GIT_CHECKOUT_OPTIONS_INIT;
    opts.checkout_strategy = GIT_CHECKOUT_SAFE | GIT_CHECKOUT_DONT_OVERWRITE_IGNORED;
    return git_checkout_tree(repo, target, &opts);
}

int wg_branch(git_repository *repo, const char *name, int create) {
    git_commit *head = NULL;
    git_reference *ref = NULL;
    git_transaction *tx = NULL;
    int rc;
    TRY(idle(repo));
    if (create) {
        TRY(git_revparse_single((git_object **)&head, repo, "HEAD^{commit}"));
        TRY(git_branch_create(&ref, repo, name, head, 0));
    } else {
        TRY(git_branch_lookup(&ref, repo, name, GIT_BRANCH_LOCAL));
        if (git_branch_is_head(ref) == 1) goto done;
        TRY(git_transaction_new(&tx, repo));
        TRY(git_transaction_lock_ref(tx, "HEAD"));
        TRY(git_transaction_lock_ref(tx, git_reference_name(ref)));
        if (git_branch_is_checked_out(ref)) {
            rc = fail("That branch is checked out in another worktree.");
            goto done;
        }
        TRY(clean(repo));
        TRY(git_transaction_set_symbolic_target(tx, "HEAD", git_reference_name(ref), NULL, "switch branch"));
        TRY(git_revparse_single((git_object **)&head, repo, git_reference_name(ref)));
        TRY(checkout(repo, (git_object *)head));
        TRY(git_transaction_commit(tx));
    }
done:
    git_transaction_free(tx);
    git_reference_free(ref);
    git_commit_free(head);
    return rc;
}

static int endpoint(const char *url) {
#ifdef WG_DISPOSABLE_REMOTE
    if (!strncmp(url, "file:///", 8)) return 0;
#endif
    if (strncmp(url, "https://", 8) || url[8] == '/' || !url[8] ||
        strpbrk(url, "@?#\\\r\n\t ")) return fail("Use an HTTPS repository URL without credentials, query or fragment.");
    return 0;
}

int wg_set_origin(git_repository *repo, const char *url) {
    int rc = endpoint(url);
    if (rc < 0) return rc;
    git_remote *remote = NULL;
    rc = git_remote_create(&remote, repo, "origin", url);
    git_remote_free(remote);
    if (rc == GIT_EEXISTS) rc = git_remote_set_url(repo, "origin", url);
    return rc;
}

int wg_origin(git_repository *repo, WGRow row, void *ctx) {
    git_config *cfg = NULL;
    git_buf url = GIT_BUF_INIT;
    int rc = git_repository_config(&cfg, repo);
    if (rc == 0) rc = git_config_get_string_buf(&url, cfg, "remote.origin.url");
    if (rc == GIT_ENOTFOUND) rc = 0;
    else if (!rc && !endpoint(url.ptr)) row(ctx, url.ptr, 0);
    git_buf_dispose(&url);
    git_config_free(cfg);
    return rc;
}

static int credentials(git_credential **out, const char *url, const char *username,
                       unsigned allowed, void *payload) {
    (void)username;
    WGConnection *c = payload;
    if (strcmp(url, c->url) || c->used || !*c->user || !*c->password ||
        !(allowed & GIT_CREDENTIAL_USERPASS_PLAINTEXT))
        return fail("HTTPS credentials required or rejected.");
    c->used = 1;
    return git_credential_userpass_plaintext_new(out, c->user, c->password);
}

static int remote_ready(git_remote *remote, int direction, void *payload) {
    WGConnection *c = payload;
    const char *url = direction == GIT_DIRECTION_PUSH ? git_remote_pushurl(remote) : NULL;
    if (!url) url = git_remote_url(remote);
    return url && !strcmp(url, c->url) ? 0 : fail("Remote URL rewrite refused.");
}

static int progress(const git_indexer_progress *stats, void *payload) {
    (void)stats;
    WGConnection *c = payload;
    return c->cancelled && c->cancelled(c->context) ? GIT_EUSER : 0;
}
static int push_progress(unsigned current, unsigned total, size_t bytes, void *payload) {
    (void)current; (void)total; (void)bytes;
    return progress(NULL, payload);
}
static int push_result(const char *ref, const char *status, void *payload) {
    (void)ref;
    if (status) ((WGConnection *)payload)->rejected = 1;
    return 0;
}
static git_remote_callbacks callbacks(WGConnection *c) {
    git_remote_callbacks cb = GIT_REMOTE_CALLBACKS_INIT;
    cb.payload = c;
    cb.remote_ready = remote_ready;
    cb.credentials = credentials;
    cb.transfer_progress = progress;
    cb.push_transfer_progress = push_progress;
    cb.push_update_reference = push_result;
    return cb;
}

// Map network failures to fixed messages. Server text can echo sensitive input.
static int network_result(int rc, WGConnection *c) {
    if (c->rejected) return fail("Server rejected the branch update. Check permissions and remote history.");
    if (rc >= 0) return rc;
    if (rc == GIT_ENONFASTFORWARD) return fail("Push rejected. Fetch and reconcile the remote history first.");
    if (rc == GIT_EAUTH || c->used) return fail("Transfer failed. Check credentials, repository permissions and connectivity.");
    if (rc == GIT_ECERTIFICATE) return fail("TLS certificate verification failed.");
    if (rc == GIT_EUSER) return fail("Transfer cancelled.");
    return fail("Transfer failed. Check the HTTPS address, credentials, connection and remote branch.");
}

int wg_clone(const char *path, WGConnection *c) {
    if (endpoint(c->url) < 0) return -1;
    git_clone_options opts = GIT_CLONE_OPTIONS_INIT;
    opts.local = GIT_CLONE_NO_LOCAL;
    opts.fetch_opts.callbacks = callbacks(c);
    opts.fetch_opts.follow_redirects = GIT_REMOTE_REDIRECT_NONE;
    git_repository *repo = NULL;
    int rc = git_clone(&repo, c->url, path, &opts);
    git_repository_free(repo);
    return network_result(rc, c);
}

int wg_sync(git_repository *repo, int action, WGConnection *c) {
    git_remote *remote = NULL;
    git_reference *head = NULL, *tip = NULL;
    git_object *target = NULL;
    git_transaction *tx = NULL;
    char *spec = NULL, *tracking = NULL;
    git_oid local;
    int rc;
    if (action != WG_PULL && action != WG_PUSH && action != WG_FETCH) return fail("Invalid Git transfer.");
    int push = action == WG_PUSH;
    TRY(endpoint(c->url));
    TRY(idle(repo));
    TRY(git_repository_head(&head, repo));
    if (!git_reference_is_branch(head)) { rc = fail("Switch to a local branch first."); goto done; }
    const char *branch = git_reference_shorthand(head), *ref = git_reference_name(head);
    size_t size = strlen(branch) * 2 + 64;
    spec = malloc(size);
    tracking = malloc(size);
    if (!spec || !tracking) { rc = fail("Insufficient memory."); goto done; }
    snprintf(tracking, size, "refs/remotes/origin/%s", branch);
    snprintf(spec, size, "%s%s:%s", push ? "" : "+", ref, push ? ref : tracking);
    git_strarray specs = { &spec, 1 };
    TRY(git_remote_create_anonymous(&remote, repo, c->url));
    if (push) {
        git_push_options opts = GIT_PUSH_OPTIONS_INIT;
        opts.callbacks = callbacks(c);
        opts.follow_redirects = GIT_REMOTE_REDIRECT_NONE;
        rc = network_result(git_remote_push(remote, &specs, &opts), c);
        goto done;
    }
    if (action == WG_PULL) TRY(clean(repo));
    rc = git_reference_lookup(&tip, repo, tracking);
    if (rc == 0 && git_reference_type(tip) != GIT_REFERENCE_DIRECT) {
        rc = fail("Symbolic remote-tracking reference refused.");
        goto done;
    }
    if (rc < 0 && rc != GIT_ENOTFOUND) goto done;
    git_reference_free(tip);
    tip = NULL;
    git_fetch_options opts = GIT_FETCH_OPTIONS_INIT;
    opts.callbacks = callbacks(c);
    opts.follow_redirects = GIT_REMOTE_REDIRECT_NONE;
    opts.download_tags = GIT_REMOTE_DOWNLOAD_TAGS_NONE;
    TRY(network_result(git_remote_fetch(remote, &specs, &opts, NULL), c));
    const git_remote_head **heads;
    size_t count;
    TRY(git_remote_ls(&heads, &count, remote));
    size_t i = 0;
    while (i < count && strcmp(heads[i]->name, ref)) ++i;
    if (i == count) { rc = fail("The remote branch no longer exists."); goto done; }
    TRY(git_reference_lookup(&tip, repo, tracking));
    if (git_reference_type(tip) != GIT_REFERENCE_DIRECT || !git_oid_equal(git_reference_target(tip), &heads[i]->oid)) {
        rc = fail("Remote-tracking branch changed. Retry the transfer.");
        goto done;
    }
    if (action == WG_FETCH) goto done;
    TRY(git_reference_peel(&target, tip, GIT_OBJECT_COMMIT));
    TRY(git_transaction_new(&tx, repo));
    TRY(git_transaction_lock_ref(tx, "HEAD"));
    TRY(git_transaction_lock_ref(tx, ref));
    git_reference *current = NULL;
    TRY(git_repository_head(&current, repo));
    int same = !strcmp(git_reference_name(current), ref) &&
        git_oid_equal(git_reference_target(current), git_reference_target(head));
    git_reference_free(current);
    if (!same) { rc = fail("Branch changed during fetch. Retry pull."); goto done; }
    TRY(git_reference_name_to_id(&local, repo, ref));
    const git_oid *incoming = git_object_id(target);
    if (git_oid_equal(&local, incoming)) goto done;
    rc = git_graph_descendant_of(repo, &local, incoming);
    if (rc < 0) goto done;
    if (rc == 1) { rc = 0; goto done; }
    rc = git_graph_descendant_of(repo, incoming, &local);
    if (rc != 1) { rc = fail("Histories diverged. Resolve the branches before pulling."); goto done; }
    TRY(clean(repo));
    TRY(git_transaction_set_target(tx, ref, incoming, NULL, "pull: fast-forward"));
    TRY(checkout(repo, target));
    TRY(git_transaction_commit(tx));
done:
    git_transaction_free(tx);
    git_object_free(target);
    git_reference_free(tip);
    git_reference_free(head);
    git_remote_free(remote);
    free(spec);
    free(tracking);
    return rc;
}
