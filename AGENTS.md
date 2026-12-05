# Repository instructions

## Personal-server Git development

Implement the migration below in independently testable stages. Read the current code and any more local instructions before editing. Paths in this plan identify starting points. Update the implementation to fit the current tree. Keep changes scoped to this workflow.

### Product outcome

A developer edits and commits offline on iPad, pushes directly to a personal server over SSH, and builds, runs, or tests that revision there. Results come back to the editor. Support Termux, macOS, Linux, and native Windows. The standard workflow requires Git, SSH, and the project toolchain on the server. Preserve manual SFTP, optional GitHub integration, local repositories, existing build profiles, build history, and downloaded artifacts.

### Minimal interface

- Use the existing Git panel, saved servers, build controls, log view, and history. Add one **Connect Server** entry to project setup. Offer **Publish this project**, **Clone from server**, and **Use existing server project** as contextual setup choices. Show the selected server and repository path before creating anything. Remember the mapping per project.
- In a connected project, show the branch and one relevant status such as **2 changes**, **Ready to push**, or **Offline**. Keep staging and the commit message in the Git panel. Use **Commit & Push** there. Put **Push & Build**, **Push & Run**, and **Push & Test** in the existing build action menu. Keep ordinary Commit, Push, and Build available. Choose one primary action per surface. Put Fetch, Pull, branch management, history, remote settings, and checkout details one level down.
- Use one inline progress row that updates through push, checkout, and execution. Open the existing logs for details. Show errors at the failed step with an actionable recovery, for example **Pushed abc1234 · Build failed** with **Retry Build**. Ask for input when a decision affects user work, such as a merge conflict. Routine successful actions should complete without extra dialogs.
- Preserve unsaved buffers. Commit only staged content. Push actions operate on committed content. When local edits are excluded, show that beside the action. Label standalone Build/Run/Test with the server revision they will use. Keep tap targets, VoiceOver labels, Dynamic Type, and narrow split-view layouts usable.

### Implementation sequence

#### 1. Inventory and prove SSH Git on iPad

- Trace callers of `ios/Git/GitService.swift`, `ios/Git/WorkbenchGit.c`, `ios/Git/GitPanel.swift`, `ios/scripts/prepare-git.sh`, and `ios/Connections/SSHTransport.swift`. Inspect Sync call sites across build, analysis, project settings, tests, and build scripts. Identify which path validation, hashing, file transfer, and history functions have consumers outside batch Sync.
- The current Git build disables SSH, remote operations assume origin, and the login flow expects HTTPS. Extend the existing Git engine. Prove SSH clone, fetch, and push end to end with the iOS build before extending the UI. Reuse saved SSH profile identity, port, supported authentication methods, Keychain secrets, host-key pinning and cancellation. Check the host key before disclosing credentials. Exercise unknown and changed host keys and non-default ports.
- Persist the personal server remote name, repo path and workspace identity separately from HTTPS credentials and optional GitHub origin. Honor upstream branches with different local and remote names. Retain existing local and HTTPS behavior. Keep secrets out of URLs, logs, history, and Git configuration.

#### 2. Provision a safe remote repository and checkout

- From the iPad, initialize a bare repository on the selected server, clone an existing repository from that server onto the iPad, or provision a server-side clone from an accessible Git source. For an existing server project, inspect history, dirty files, and destination collisions. Present a non-destructive import into a dedicated location. Show uncommitted or untracked server files that a Git import would omit.
- Pair the bare repository with an editor-managed persistent working directory. Use a detached checkout for a specific commit and a stable path for each active build branch. Keep writes inside the configured project roots. Validate Git refs and paths, handle spaces and Unicode, and account for Windows drive paths, shell quoting, case collisions, and symlinks. Discover the SSH session's actual shell, Git, permissions, and toolchain paths.
- After an editor push is acknowledged, refresh the managed checkout over SSH. Check the expected branch tip and verify the checked-out commit. Preserve existing server edits, untracked files, and ignored files including caches. If a checkout would overwrite any of them, stop and report the paths. Avoid forced checkout, destructive clean, and changes to user-owned working directories. An update to the ref and a checkout can succeed or fail independently.
- Coordinate checkout and jobs with a lock shared by all clients on the server. A later push must never change the inputs of an active job. A delayed refresh must never roll the current branch workspace back. Queue, isolate, or explicitly stop a superseded job. Retrying a historical revision requires a suitably isolated checkout. Verify recovery from a network drop between push and checkout. Hooks for pushes from other tools are outside the initial scope.

#### 3. Deliver Push & Build through the existing runner

- Replace the `SyncPlan` / `SyncEngine` dependency at the entry to `ios/Build/RemoteBuild.swift` with a verified server checkout, full commit ID, branch context, and selected profile. Reuse the runner below this boundary. Retain POSIX and Windows invocation, configured subdirectories, environment references, diagnostics, live logs, cancellation, history, and artifact downloads. Keep incremental build products at stable paths. Audit generated directories before checkout instead of wiping the workspace on every push.
- Persist the commit ID and job identity with each new build record. Decode old records and preserve their available metadata without inventing a commit ID. Preserve existing artifact verification and keep a completed job's downloads tied to that job even after the next build.
- Keep direct SSH execution functional with only Git, SSH, and toolchains. Preserve optional persistent-job support in `ios/Build/PersistentJob.swift`, including log replay and verified downloads. Inspect and adapt the helper's current snapshot contract on both client and server. Do not silently require the helper for the basic workflow.
- Apply the same checkout and execution contract to Run and Test. Record each step separately. On reconnect inspect the ref, checkout, and known job ID before retrying. If a direct session cannot establish whether a command ran, report the uncertainty and let the developer choose whether to rerun. Never start a duplicate Run automatically.

#### 4. Finish normal Git and analysis workflows

- Support stage, unstage, diff, commit, named remotes, fetch, push, pull, branch creation and switching, upstream selection, and paginated history. Fetch must preserve the working tree. Use fast-forward pull when possible. For divergence, offer an explicit local merge with per-file resolution, support for additions/deletions and binary choices, stage resolved paths, finish the merge commit or abort safely. Protect unsaved buffers and pre-existing edits. A rejected push should offer fetch and reconciliation.
- In `ios/LanguageServices/AnalysisPanel.swift`, replace the Sync workspace resolver. Preserve nested Cargo roots and local-to-remote file mapping. In `RustAnalysis.swift`, retain approved open-buffer updates via LSP and reconnect on branch, checkout, or server changes. Show the server revision when unopened files or manifests lag behind local edits. Coordinate checkout changes with analysis so diagnostics never silently point at another revision. Validate native Windows process launch and URI mapping separately. Report actual capability when the analyzer or platform is unavailable.
- Ensure offline status, diffs, staging, commits, branches, and history always work. A failed remote action should leave local work available and report what reached the server.

#### 5. Migrate existing projects and retire batch Sync

- Offer per-project migration after the Git path works. Reuse the saved server and build profiles. Preview the first import, including local-only files, server-only files, independent histories, old Sync exclusions, credentials, and generated files. Keep selections explicit. Do not translate old exclusions blindly to repository-wide ignore rules or stage everything. Detect and recover an interrupted migration without creating duplicate repositories.
- Switch a project's build and analysis settings together only after verifying its new repository and checkout. Keep its former server workspace intact. Retain historical builds, artifact references, and existing HTTPS remotes. Existing SFTP users must still be able to browse and transfer individual files.
- Once the acceptance checks pass, remove the batch Sync panel, commands, preview/manifest pipeline, Sync-only history and settings, obsolete tests, and exclusive dependencies. Move still-used validation, hash, and artifact utilities to the component that owns them. Check Xcode targets, bridging headers, scripts, CI, and server helper references. Verify a clean build and a migrated install.

### Acceptance checks

| Scenario | Required result |
| --- | --- |
| Real iPad and each server family | Publish, clone, fetch, push, refresh and run a representative build over a saved SSH profile. Include non-default port, path with spaces, Windows drive path, and Termux's non-login environment. |
| Ordinary use | From a connected project, start Push & Build from the existing action menu. Read live logs, open a diagnostic, download the artifact and find the build by commit. A second build demonstrates actual toolchain cache reuse. |
| Exact revision | Two clients push A then B while A builds. A's logs, results, and artifacts belong to A. Checkout eventually reflects B. A delayed request cannot silently roll it back. |
| Offline and conflicts | Edit and commit offline, reconnect after another client has pushed, fetch, inspect divergence, resolve or abort a merge, and push normally. No local buffer or server edit is lost. |
| Recovery | Exercise a dirty checkout, ignored-file collision, rejected push, checkout failure after push, disconnect during a job, cancellation, failed build, and reconnect. Recovery targets the failed step and reports ambiguous execution honestly. |
| Compatibility | Open an existing install with Sync settings and build history. Migrate once, resume an interrupted migration, and reopen. Verify optional GitHub, manual SFTP, nested Cargo analysis, persistent jobs, and the basic helper-free path. |
| Minimal UI | Walk through setup, everyday use, conflict recovery, and offline use in split view and with VoiceOver. The editor stays uncluttered, status is legible, and advanced controls remain discoverable. |

Use focused unit and integration coverage for these regressions and the repository's existing build/test entry points. Record which checks actually ran, the platform and device, failures, and any unavailable hardware. Distinguish simulator coverage from a real iPad run. Leave the legacy removal stage pending if parity is unverified.
