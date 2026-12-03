# kipd0 Code Editor · Milestone status

- [x] Build 01 implementation on `milestone-1-foundation`
- [x] Physical iPad acceptance, including Apple Files visibility (owner-reported)
- [x] Foundation 1 accepted by owner; approved to prepare the Build 02 branch
- [x] Build 02 — Professional Editor implementation, macOS CI and downloadable unsigned IPA
- [x] Physical iPad acceptance of Build 02 — all 29 submitted device checks passed (owner-reported).
- [x] Build 03 — core Git integration and physical iPad acceptance (44/44 owner-reported checks; simulator CI tracked separately)
- [ ] Build 04 — owner-approved checkpoint merge; 21/22 latest iPad checks passed; external Files upload deferred, full CI failures unresolved (see Build 04 handoff below).
- [ ] Build 05 — synchronization engine tested on Linux. App integration and acceptance are tracked below.
- [ ] Builds 06–10 deferred

## Implemented

The workspace library lists real projects from Documents/Projects and keeps a short recent list. Create, rename and delete projects, expand or collapse individual folders, and create, rename or delete files and folders. The Files sharing and opening-in-place keys expose local documents. Metadata stays in UserDefaults.

Regular width shows the explorer beside the editor. Compact width toggles between them. A path header, dirty indicator, Save button and Command-S support explicit editing. Navigation that replaces an open buffer saves changes first. Relaunch restores the last open project and saved file. Settings persist system/light/dark appearance and editor font size. Local work uses no network or account.

## Architecture and dependencies

SwiftUI renders the workbench and settings. The main-actor Workspace owns selection, document state and serialized UI operations. The ProjectDisk actor enumerates expanded directories on demand, validates path components, rejects symlink traversal and compares on-disk bytes with the original content inside a coordinated atomic save. SourceEditor bridges UITextView for plain-text editing. Future services can consume project paths independently of this view. No third-party runtime packages, embedded tools or remote credentials.

The provisional engine and alternatives are described in [the editor evaluation](docs/Editor.md). Hardware comparison is outstanding. CI uses GitHub-hosted macOS, Xcode, checkout v4 and upload-artifact v4. The app targets iOS/iPadOS 16 or newer. No runtime dependency resolution is required.

## Build and test

Open `ios/Workbench.xcodeproj` in Xcode 16 or later, select the shared Workbench scheme and an iPad simulator, then Run. Use Product → Test for the acceptance test. From the repository root, substitute an installed simulator UUID from `xcrun simctl list devices available`:

```sh
cd ios
xcrun swiftc Workbench/FileSystem/ProjectDisk.swift StorageTests.swift -o /tmp/kipd0-storage-tests
/tmp/kipd0-storage-tests
xcodebuild test -project Workbench.xcodeproj -scheme Workbench -destination "platform=iOS Simulator,id=$SIMULATOR_ID" -parallel-testing-enabled NO
xcodebuild archive -project Workbench.xcodeproj -scheme Workbench -destination generic/platform=iOS -archivePath Build01 CODE_SIGNING_ALLOWED=NO
```

CI runs these checks for app or workflow changes. The UI test covers launch, project and nested file creation, typing, save, close, reopen and restoration. The storage checks exercise Unicode/CRLF persistence, duplicate creation, rename, deletion, stale writes, invalid paths, symlinks and binary input. Successful CI publishes an unsigned device IPA and simulator test results keyed by commit. See [signing and sideloading](docs/Signing.md).

## Verification record

Last working Build 01 is commit `4bf36dc19f9fb82cd2adc0e239865c4729941904`. GitHub Actions completed successfully with Xcode 16.4 on macos-15-intel. The iPad Pro 13-inch (M5) simulator ran the persistence test with zero failures. The standalone storage checks and unsigned device archive also passed. Inspection of the downloaded IPA confirmed a device executable, both device families, minimum OS 16.0 and both Files settings. [CI run](https://github.com/kipd0/kipd0-code-editor/actions/runs/46899354935) · [Unsigned IPA artifact](https://github.com/kipd0/kipd0-code-editor/actions/runs/46899354935/artifacts/15614929318) · [Simulator results](https://github.com/kipd0/kipd0-code-editor/actions/runs/46899354935/artifacts/15617265286)

The initial simulator runs compiled and launched the app. XCTest found that a nested accessibility element on the explorer's ellipsis menu could not be activated. The explorer now exposes plain buttons for creating children of the selected folder and managing the selected entry. Physical iPad acceptance was subsequently confirmed by the owner. iPhone simulator and physical iPhone testing remain outstanding.

**2026-12-02 — Owner acceptance:** The owner downloaded and installed the Build 01 IPA, confirmed that it works on their iPad, and reported that everything works after reviewing the physical-device checklist (offline project/file creation, editing and saved-file persistence across relaunch, Apple Files visibility, rename/delete, and appearance/font-size settings). This is owner-reported acceptance, not an independently observed device test; no per-case logs or device benchmarks were supplied. The owner authorized closing Foundation 1, merging it into `main`, and creating `milestone-2-editor` from the merged branch.

## Manual acceptance

1. In airplane mode, create a project. Use the explorer folder-plus button to create a folder. Select the folder, then tap file-plus to create a source file inside it. The house button selects the project root.
2. Enter a few lines including Unicode. Tap Save or press Command-S. Close via Projects, reopen via Recent projects and confirm the exact text. Quit and relaunch with the saved file open.
3. On iPad collapse the sidebar. On iPhone switch between editor and explorer. Change the appearance and font size in Settings, then relaunch.
4. Inspect the saved file in Files → On My iPad/iPhone → kipd0 → Projects. Modify it externally while the app has dirty edits. Saving should report a conflict and retain the buffer. Copy wanted edits before reloading.
5. Rename a folder and verify its children, cancel a deletion, then confirm deletion of a disposable item. In All projects, use the project menu to rename or delete a disposable project.

## Limitations and next handoff

The editor supports one UTF-8 text buffer up to 2 MiB. Hidden items and symlinks are excluded. Directory listings refresh on reopen or collapse/expand. A force quit loses unsaved edits. There is no background recovery, file history or live external-change notification. The sidebar has fixed width. External folder bookmarks, tabs, syntax and search belong to Build 02. Detailed physical iPad/iPhone behavior beyond the accepted basic workflow, VoiceOver, IME, keyboard accessories and sustained typing latency still need hardware testing.

Read AGENTS.md and this file first. Foundation 1 is accepted. Start Build 02 from `milestone-2-editor` when tasked by the owner. Before choosing a permanent editor engine, complete the comparative hardware spike described in docs/Editor.md; preserve the working Foundation baseline and repeat its regression tests.

## Build 02 — Editor checkpoint (2026-12-02)

Branch milestone-2-editor; base 46d5d31acc920402d89889877c7138e9b9a76570. AGENTS.md unchanged. UIKit remains provisional pending comparative hardware testing. No new dependencies.

Implemented: bounded lexical syntax colors for source extensions (plain text fallback above 150,000 UTF-16 units), separate system/light/dark editor theme, keyword suggestions, up to 20 in-memory tabs with active-tab restoration at relaunch, independent two-file split on regular width, save-all preserving the existing baseline conflict check, in-memory cursor selection, literal find/replace next, quick open and cancellable bounded saved-file project search. Cmd-S/P/F/Shift-F/W/B exposed; native undo remains UIKit. Search skips hidden/symlink/binary/oversize source and is capped at 10,000 paths and 200 hits. Find/replace targets the primary pane. Programmatic replacement/completion undo and keyboard shortcut delivery unverified. Lexical coloring is not a grammar-complete engine. No remote services.

Changed: ios/Workbench/Editor/SourceEditor.swift, Workspace/Workspace.swift, WorkbenchView.swift, FileSystem/ProjectDisk.swift, Settings/Preferences.swift, ios/WorkbenchUITests/PersistenceTests.swift, .github/workflows/ios.yml, STATUS.md. Extended Foundation persistence UI test to exercise a second tab. Existing CI storage checks, simulator tests and unsigned IPA export retained; commands above apply.

Actual verification before push: complete AGENTS.md and STATUS.md read, source and history inspected, baseline Actions run 46899354935 confirmed successful. Linux lacks UIKit/Xcode/simulator and direct git network; no Build 02 Xcode or device test completed locally. Push should trigger CI; verify actual run and artifact before installing. Build 01 remains last known good. Do not mark Build 02 complete.

Manual acceptance: repeat Foundation tests, edit Rust/HTML/Java with Unicode and IME, save and undo; create two tabs, split, edit both and save, inspect both in Files and relaunch; search nested saved source, quick-open a file and find/replace literal text; test theme, shortcuts, iPhone and rotation; externally modify a dirty file and ensure saving rejects stale content; open a 1 MiB file and verify plain-text fallback and measure typing/scrolling. No device metrics claimed.

Remaining: recovery/autosave, external security-scoped folders, line numbers, folding, bracket/quote matching and pairing, auto-indent, multi-cursor, snippets beyond keywords, go-to-line, comment shortcut, command palette, touch accessory customization, persisted cursor positions, richer themes, live external edit notification and large-file syntax. Engine comparison, accessibility, Unicode/IME/undo behavior, device and performance gates unverified. Do not proceed to Build 03. Continue Build 02 after verifying this checkpoint.

### Build 02 verification update

Code checkpoint: bb33648ac4826b3fccd75e2bab86f416ce2b0e25. [Actions run 46927494858](https://github.com/kipd0/kipd0-code-editor/actions/runs/46927494858) started on this commit. At inspection, storage tests completed successfully; iPad simulator tests were still in progress; device archive and IPA were pending. Do not report these as passed or use the artifact until the run succeeds. Main's Foundation merge also passed [run 46924012804](https://github.com/kipd0/kipd0-code-editor/actions/runs/46924012804).

Correction: the earlier isolated Linux Swift smoke-test claim was not backed by an observed tool execution record and is not counted as verified. CI results below are independently verified through GitHub Actions.

### Build 02 CI and owner testing update

GitHub Actions [run 46927494858](https://github.com/kipd0/kipd0-code-editor/actions/runs/46927494858) completed successfully for code commit bb33648ac4826b3fccd75e2bab86f416ce2b0e25. The [unsigned IPA artifact](https://github.com/kipd0/kipd0-code-editor/actions/runs/46927494858/artifacts/15633952257) and [simulator results](https://github.com/kipd0/kipd0-code-editor/actions/runs/46927494858/artifacts/15632982469) exist and are not expired at inspection. The owner reports testing everything in the preceding manual iPad checklist except the 1 MiB source file. Record this as owner-reported physical iPad testing, not independently measured or per-case logged; no physical iPhone result or performance measurement supplied. Large-file test was initially NOT TESTED; see subsequent performance report below. A synthetic 1,048,576-byte Rust source file was generated for the owner to open, scroll, edit, save and reopen. Remaining unimplemented Build 02 requirements above are unchanged. No merge or next milestone authorized.

### Large-file performance regression and mitigation

Owner physical iPad report for the 1 MiB synthetic Rust source on Build 02: scrolling smooth, typing very laggy. Typing performance gate FAIL (qualitative, no timing measurements). This is a blocking editor performance issue, not a pass. Save/reopen behavior for that particular file was not explicitly reported.

Mitigation: SourceEditor uses explicit programmatic text revisions instead of comparing whole document bytes on every SwiftUI update; large plain-text editing no longer schedules repeated full-document attribute resets; Workspace keeps a conservative cached dirty flag and updates the latest native snapshot synchronously without publishing every large-buffer keystroke or cursor move. Large-file keyword suggestions are disabled in this fallback. Save still uses the original coordinated baseline conflict protection and exact UTF-8 comparison after save. Small-file autocomplete and syntax remain enabled. Full text snapshot bridging still occurs on native edits; this is not a fully incremental engine and performance must be measured again on iPad.

Changed SourceEditor.swift, Workspace.swift, WorkbenchView.swift and STATUS.md only. Existing CI will run on push; no new Xcode or device result claimed before verification. Retest the same 1 MiB file: type at start/middle/end, backspace, undo/redo, find/select text, save immediately after typing, reopen and verify exact edits; check smooth scrolling, small-file highlighting/autocomplete, tabs/split, dirty flag and stale external save protection. Do not close Milestone 02 or merge until the remaining gates are addressed.

### Optimized Build 02 retest — 2026-12-02

[Commit 30a63c2](https://github.com/kipd0/kipd0-code-editor/commit/30a63c2caadd1d28375658be20f39043b08ec48c) passed [CI run 46933112954](https://github.com/kipd0/kipd0-code-editor/actions/runs/46933112954), including storage checks, iPad simulator workflow and unsigned device archive. [Unsigned IPA](https://github.com/kipd0/kipd0-code-editor/actions/runs/46933112954/artifacts/15636772819) and [simulator results](https://github.com/kipd0/kipd0-code-editor/actions/runs/46933112954/artifacts/15637116996) are present and not expired at inspection. Following the prior 1 MiB typing lag report and mitigation, the owner reports that it works now. Record qualitative owner-reported resolution of the typing regression; no quantified latency or independently observed hardware result, and no explicit per-case confirmation of large-file save/reopen, IME, undo or other regressions on this build. Required recovery, external folder access and editing essentials remain open. Keep this working checkpoint and finish Milestone 02 before advancing; no scope deferral or merge authorized.

## Build 02 — Professional Editor device handoff

The editor still uses UIKit. Opening a file above 150,000 UTF-16 units takes the existing plain-text path. That path skips gutter layout, folding, multi-cursor editing, completion and syntax coloring. The normal character-input path does not scan for matches or rebuild a line index for a large file. On smaller files the gutter uses TextKit line fragments for wrapped lines and updates logical line starts around each edit.

### Verified build · 2026-12-03

Code commit `decaa67945d7223e620823a809593367cdb6c533` on `milestone-2-editor` passed GitHub Actions with Xcode 16.4. The macOS storage executable passed the original file safety checks, journal round trip and removal, restart recovery against an external edit, and previous-version retrieval. The iPad Pro 11-inch (M4) simulator ran the persistence UI test with zero failures. It covered project and file creation, explicit save, tabs, relaunch, commenting from the palette, autosave across another relaunch and Go to Line by keyboard. [Actions run](https://github.com/kipd0/kipd0-code-editor/actions/runs/47013628671) · [Simulator results](https://github.com/kipd0/kipd0-code-editor/actions/runs/47013628671/artifacts/15676805062)

The unsigned device archive passed. The downloaded artifact matched GitHub’s SHA-256 digest. Inspection of the inner IPA verified the arm64 device executable, iPhone and iPad support, minimum OS 16.0, Files sharing and opening in place. The inner IPA is 260,826 bytes with SHA-256 `82829cea4c0d8622282a02355a163f3acfa33d2e75dd5bfee87a745adeb15bb9`. Unzip the GitHub artifact and sign the IPA for your device. [Unsigned IPA artifact](https://github.com/kipd0/kipd0-code-editor/actions/runs/47013628671/artifacts/15675974916) · [Signing instructions](docs/Signing.md)

Earlier simulator runs exposed failures opening an empty file, presenting editor actions and waiting for the line sheet to dismiss. The shipped revision owns its TextKit stack, defers the accessory toolbar until focus, provides a direct palette button and accepts Return for line navigation. CI prefers the installed iPad runtime matching the SDK. The physical folder picker, third-party provider behavior, IME, hardware shortcuts, fold rendering, multi-cursor behavior and sustained 1 MiB typing/scrolling on this revision await device testing. The device checklist below is the next acceptance step.

### Saving and reopening

Edits schedule an atomic recovery snapshot under Application Support and autosave after two seconds of inactivity. Moving the app out of the foreground requests a journal flush. A recovered buffer retains its original disk baseline. If Files or a provider changed the source, Save reports a conflict and leaves the edits available to copy. A sudden termination before a snapshot completes can lose the latest input. The editor checks clean tabs for external changes on returning to the foreground. A coordinated save checks every dirty tab it writes.

Restore Earlier Version lists up to four prior disk revisions per file. History holds up to 128 revisions across all files with a shared 32 MiB cap and stays outside project directories. Restoring enters the ordinary edit/autosave flow. Cursor and selection offsets are stored per project and path. Local history and cursor identity follow paths, so a rename starts a new history at the destination.

Open External Folder grants access through Files and stores a bookmark. Reopen the folder from External folders or Recent projects. The app holds the security scope while the project is open and refreshes stale bookmarks when the provider permits. External roots have independent identifiers even when their display names match. Provider availability, write permission and offline file availability depend on the selected folder.

### Editor behavior and limitations

The Command Palette button and Command-Shift-P open the searchable command list. File options include literal find/replace, go to line, comment toggling, delimiter navigation, folding, cursor controls, reload and local history. Format JSON preserves the spelling and order of JSON tokens. Other languages use the existing lexical syntax colors. Matching Delimiter counts nested brackets and handles escaped quotes on a line. It can match punctuation inside comments or string literals.

Add Cursor supports up to 32 secondary positions on ordinary-sized buffers. Folding acts on a selection or the indented body below a header. Navigation and palette commands address the primary pane. The coding keyboard accepts up to six space-separated keys in Settings and includes editable text templates. Drag the explorer divider on iPad to resize it. File loading still has the 2 MiB UTF-8 limit. Full grammar parsing, a minimap, Vim mode and language-aware formatting beyond JSON are outside this build.

### Physical iPad checklist

Use a disposable project for the conflict and recovery exercises. The earlier physical iPad report applies to the optimized checkpoint above. Hardware results for this build are pending.

1. Open Rust, HTML and Java files with Unicode, CRLF, wrapped lines and a trailing empty line. In File options, use Go to Line on the first, last and an invalid line. Check glyph alignment while scrolling, changing font size, rotating and splitting the editor.
2. In a source file type an opening bracket or quote, enter text, then type the closing delimiter. Press Return after an indented block header. Try Matching Delimiter, native undo/redo, emoji deletion, selection replacement and an IME composition. Toggle Comment twice across several lines with Command-/ and verify the original line endings.
3. Fold an indented block from its header, then unfold it. Select multiple lines to fold a chosen body. Save while folded and check the complete source in Files. The fold is a presentation change and is cleared when editing resumes. One fold per pane is supported.
4. Choose Add Cursor at a selection or insertion point, move the active cursor elsewhere and type. Confirm both edits, then undo. Clear Extra Cursors to resume ordinary typing. Open the command palette with Command-Shift-P, filter by command name and use Go to Line. Change the coding keys in Settings and insert a snippet using the software keyboard.
5. Type in both panes, stop for three seconds, and inspect both saved files. Select a range, wait a second and relaunch. Check the reopened tabs and selection. Restore an earlier saved version, inspect the text, then check Files after autosave.
6. Open an external folder and edit a file in place. Relaunch and open another file through its saved bookmark. With the editor backgrounded, change a clean file in Files and return. Try an unavailable provider and verify the reported error.
7. To exercise recovery without racing autosave, open a file, change its disk contents independently while the editor stays active in Split View, then type into the original buffer. Wait for the conflict, force quit and relaunch. Check that the recovered buffer contains your typing and Files still contains the independent version. Copy the recovered text before confirming Reload from Disk.
8. Repeat the accepted 1 MiB test at the beginning, middle and end. Type continuously, scroll, undo/redo, pause for autosave, type again and explicitly save. Reopen and compare the edits. Record iPad model, OS, keyboard and any visible stalls. Repeat the Foundation create/rename/delete, split, search and appearance checks.


### Build 02 physical iPad acceptance — 2026-12-03

The owner submitted all 29 physical iPad checklist results as PASS for the final Build 02 IPA associated with code commit `decaa67945d7223e620823a809593367cdb6c533` and successful Actions run [47013628671](https://github.com/kipd0/kipd0-code-editor/actions/runs/47013628671). These are owner-reported device results, not independently observed measurements. All five checklist groups passed:

- Editing essentials (8/8): line-number alignment while scrolling, Go to Line, bracket/quote pairing, Return indentation, undo/redo, commenting, folding without source loss, multi-cursor editing.
- Editor interface (5/5): command palette, coding accessory symbols, custom keys/snippets, resizable explorer, restored tabs and cursor positions.
- Autosave and recovery (4/4): autosave after 2–3 seconds, split-pane saving, recovery after force close, earlier saved version retrieval.
- External folders (5/5): opening external folders, in-place create/edit, bookmark reopening after restart, external change detection, conflict protection.
- Performance and regressions (7/7): smooth 1 MiB typing and scrolling, large-file undo/autosave/explicit save, small-file syntax/completion, search/find/replace, file/project CRUD, airplane-mode operation.

The owner's earlier screenshot showed working lexical Rust highlighting and visible line numbers; minor cosmetic observations were the narrow EXPLORER label wrapping and possible slight gutter baseline offset. Owner subsequently reported line-number alignment test PASS. No quantitative latency, memory, exhaustive language/IME/provider matrix, or physical iPhone acceptance is claimed. Existing limitations remain: large-file plain-text fallback over 150,000 UTF-16 units, 2 MiB UTF-8 loading limit, bounded recovery/history, possible loss of newest input before recovery snapshot completion, provisional UIKit engine and lexical rather than full grammar highlighting. The device checklist is accepted at the reported level; the previous pending hardware status is superseded by this entry only for the submitted tests.

Build 02 is an accepted working checkpoint. Preserve the verified [IPA](https://github.com/kipd0/kipd0-code-editor/actions/runs/47013628671/artifacts/15675974916). Next proposed step: owner authorizes merging `milestone-2-editor` into `main`, then create `milestone-3-git` from the merged main for Milestone 03. No merge, branch creation, or Milestone 03 implementation is performed by this documentation update.

## Build 03 · Git integration

Branch `milestone-3-git` starts at the accepted editor merge `fa1f9dc`. Its [merge CI](https://github.com/kipd0/kipd0-code-editor/actions/runs/47020134921) passed storage and timed out querying the source text view after the second relaunch. The app sources matched the accepted Build 02 revision. Commit `b83e645` scopes the query to the first matching editor in the current process and allows 30 seconds for restoration. All existing content assertions remain.

The Projects library now offers Clone Git Repository and a Git Repository action under each local project's menu. Git operates on ordinary repositories with a real index, commits and refs. The Git panel works on closed projects so a checkout cannot invalidate a dirty editor buffer. Operations coordinate access to the selected directory. Clones publish from a private temporary sibling only after success. Init, status with ignore rules, per-file stage/unstage, staged and working unified diffs, author/message, local branch creation/switching, origin configuration, same-name branch push and fast-forward pull use upstream libgit2 1.9.7. Branch switching and pulling require a clean worktree. Push uses an explicit non-force refspec. The viewer limits text previews to 256 KiB and treats files over 2 MiB as binary.

HTTPS credentials come from the connection form or an explicitly saved, device-only Keychain item keyed by full URL and username. The remote URL cannot contain userinfo, queries or fragments. Redirects and rewritten transfer destinations are refused. Server response text is excluded from transfer errors. Forget Saved Credential removes the local item. Revoke a token with its issuer to invalidate it there. SSH transport, external provider folders for Git, remote branch discovery, merge resolution, stash and hunk staging are deferred. Cancellation is cooperative during transfer callbacks. Interrupted network pushes can require checking the remote branch.

Build prerequisites are Xcode 16+, CMake and network access to download the SHA-256-verified libgit2 source. From `ios/`, run `scripts/prepare-git.sh macosx iphonesimulator iphoneos` before the Xcode commands above. The simulator library includes both arm64 and x86_64 slices; the build script verifies both architectures. The device slice targets arm64/iOS 16. The static library uses Apple's Secure Transport and Security frameworks. License and linking exception are in `ios/Git/libgit2-COPYING.txt`. Build output stays under ignored `ios/.git-build/`.

Changed files include the Xcode project, workflow, storage and workspace path accessors, workbench library, persistence test, Git C bridge, service, panel and license, preparation script, host integration driver and test script, .gitignore and this record.

**Observed before CI** — Linux compiled the production C bridge against the pinned source and passed `ios/GitTests/test.sh` with two worktrees and a disposable bare remote. Checks cover Unicode content, literal bracket filenames, ignore rules, unstaged/staged diffs, unstage before and after the first commit, offline commit, branch content, dirty-switch refusal, clone, push, pull, untracked preservation, rejected non-fast-forward push, divergent pull, deletion and unsafe URL rejection. This host check uses the same Git operations and enables file transport only in its test executable.

**Manual acceptance**

1. In airplane mode create a local project and file, save and return to Projects. In All projects open its menu → Git Repository → Initialize Repository. Inspect Working diff, stage, inspect Staged diff, unstage, stage again, enter identity and commit. Check for a clean tree.
2. Create a branch, switch to it, close Git, edit/save a file and return to Git. Verify switching branches is refused until you commit. Switch back after committing and reopen the editor to check the original contents.
3. Use a disposable empty HTTPS bare remote. Set Origin URL, supply a scoped credential, push the current branch. From Projects clone the same URL under a fresh name. Commit and push an edit there. Pull into the first checkout and verify the file in Files. Test a wrong token, embedded credential URL, Keychain save/forget and a disconnected transfer. Verify the remote config and displayed errors omit the secret.
4. Make independent commits on both copies and push one. Confirm the other push and pull refuse divergence and preserve files. Test a dirty and an untracked file during pull. Repeat the Build 02 persistence, external-folder and large-file checks after installing the signed IPA.

Device acceptance is recorded below; simulator CI is tracked separately. Do not start Build 04 without owner authorization.

Additional Linux verification used the production transport configuration and the pinned OpenSSL build. The full round trip passed against an authenticated loopback HTTPS Git server with a generated credential and temporary trust root. A wrong credential and an untrusted certificate were both rejected. Credential checks found no test password in either repository's metadata or captured rejection messages. Repeat with `python3 ios/GitTests/https.py /absolute/path/to/driver` using the host driver compiled without `WG_DISPOSABLE_REMOTE`. This exercises libgit2's HTTPS callback, independently of the pending Apple Keychain and device checks. The file-remote suite also passed with AddressSanitizer and UndefinedBehaviorSanitizer on the bridge and driver; it now checks a locked HEAD during checkout and a deleted remote branch during pull. CI builds the pinned source for all three Apple SDK targets and adds a simulator exercise for working and staged diff presentation. The IPA includes the upstream license notices.

### Build 03 physical iPad acceptance — 2026-12-03

The owner reported all 44 submitted physical iPad checks as PASS, with no failed or untested items in that checklist. The successful IPA-only run [47051108606](https://github.com/kipd0/kipd0-code-editor/actions/runs/47051108606) at commit `9e6fa63816071960125779f961d9a0819ca20268` is the build linked for the owner's test session ([unsigned IPA](https://github.com/kipd0/kipd0-code-editor/actions/runs/47051108606/artifacts/15691988981)); the installed binary hash was not independently confirmed. These are owner-reported hardware results.

- Local Git (10/10): airplane-mode project/file creation and save, initialization, untracked status, working and staged diffs, stage/unstage, commit identity and clean working tree.
- Branch management (8/8): create/switch, edit/save, refuse dirty checkout, commit, switch back and verify branch contents.
- GitHub (11/11): connectivity, disposable empty remote, origin setup, scoped token authentication, push/verify, clone into second project, verify contents, edit/commit/push and pull/verify in original checkout.
- Conflict/security (9/9): independent commits, reject non-fast-forward push and divergent pull, preserve dirty/untracked files, reject wrong token, save Keychain credential, reuse after relaunch, forget credential, no token in observed errors or URLs.
- Editor regression (6/6): file CRUD, syntax/completion, autosave/recovery, tabs/split, external folders, smooth typing and scrolling on 1 MiB Rust fixture.

The submitted checklist does not independently establish transfer cancellation/disconnect recovery, exhaustive TLS/credential handling, embedded-credential URL rejection on hardware, quantitative performance or physical iPhone compatibility. Retain earlier host test evidence separately. Advanced Git (SSH Git transport, standalone fetch/remote branch discovery, log UI, stash, merge/conflict resolution, hunk staging and external-folder Git) remains deferred.

**CI and retained commits:** Universal simulator library and corrected lipo verification fixed the architecture/linking error. Earlier full run [47041980335](https://github.com/kipd0/kipd0-code-editor/actions/runs/47041980335) timed out loading simulator Accessibility; its rerun passed editor persistence but failed Git UI navigation. At checkpoint `808333226b003227fab915ed9923ed0f3260e13e`, the two subsequent Codex commits changed only the CI runner to macos-15 and XCTest diff dismissal/navigation assertions. No application source changed relative to the tested IPA. Retain both commits. [Latest independent IPA run](https://github.com/kipd0/kipd0-code-editor/actions/runs/47055839107) passed ([artifact](https://github.com/kipd0/kipd0-code-editor/actions/runs/47055839107/artifacts/15695357669)); [full CI](https://github.com/kipd0/kipd0-code-editor/actions/runs/47055839111) passed libgit2 preparation, host Git tests and storage tests, and subsequently completed successfully, including iPad simulator UI tests and unsigned device archive, as verified on 2026-12-03. The owner stopped Codex after physical acceptance.

**Owner-approved testing approach for subsequent milestones:** prioritize physical iPad acceptance and an independently downloadable unsigned IPA. Keep compilation and relevant deterministic host/integration tests for functionality, networking, security and data safety mandatory; document actual results and blockers. Simulator UI automation is supplemental when failures are triaged as automation-only and corresponding device behavior passes. Never hide a failing test, mark unrun tests passed, or waive real regression/security/data-loss failures. Maintain full CI separately from the device-only workflow; the latter does not run host or simulator tests and its success is only build evidence. Avoid repeated simulator-only debugging and unnecessary duplicate CI runs. Provide a device checklist per milestone and record tested revision, results and outstanding coverage. Adapt the IPA workflow branch filter for the next milestone when authorized.

Build 03 is an accepted checkpoint: all 44 owner-reported physical checks and the final full CI run passed. On 2026-12-03 the owner authorized merging into main and starting Build 04 (Connections + terminal). The next milestone must preserve this working baseline.

## Build 04 · Servers and terminal

Branch `milestone-4-connections` started at `c5cae12`. Its baseline device build passed and the accepted Build 03 source passed full CI. Build 04 adds project-specific server profiles, password and imported-key SSH login, host fingerprint verification and replacement, device-only Keychain storage, explicit SFTP browsing/upload/export, remote exec, interactive SSH terminals, platform probes and local commands. The entry points are in the magnifying-glass menu of an open project. [Baseline IPA run](https://github.com/kipd0/kipd0-code-editor/actions/runs/47057712223) · [Build 03 full CI](https://github.com/kipd0/kipd0-code-editor/actions/runs/47055839111)

**Architecture.** The app verifies the negotiated SSH host key before reading a saved credential or authenticating. Pins identify the hostname and port. Saved credentials also bind the profile, username and auth mode. Each explicit operation owns a worker and socket; cancel shuts down that socket. SFTP paths stay out of shell commands. Uploads stage an exclusive temporary file and publish with SFTP v3 no-replace rename. Downloads reach the system exporter only after the entire bounded read succeeds. The independent PTY sessions use bundled xterm.js, bounded input, output backpressure and real SSH resize requests. The local dispatcher uses ProjectDisk validation and GitService status. No automatic upload or workspace sync was added.

**Observed checks.**

- Linux production C bridge against disposable OpenSSH passed Ed25519 authentication, invalid-key rejection, host fingerprints, separate exec stdout/stderr and exit 7, interactive PTY input, resize and Ctrl+C, binary transfer, create-only publication, unsafe path and symlink refusal, size limits, cancellation and interrupted upload. A second real SSH protocol endpoint accepted the generated password, rejected a wrong password, observed zero password attempts on pin mismatch and closed a channel without exit-status. The client reported that outcome as unconfirmed. CI runs these cases against SHA-verified patched libssh2. No persistent test credentials are used.
- Chromium exercised the bundled terminal page over loopback with a test message handler. Readiness, ANSI color, typed input, resize and acknowledgement after rendering passed. WKWebView integration and touch input require device testing.
- The earlier full run on `3d7f9e7` exposed an app launch failure. The retrieved xcresult contained a dyld report for a missing required Swift WebKit overlay. The device archive also contained a strong load command and an imported symbol from that overlay. The next pre-fix run failed at launch as well. The fix uses the Objective-C WebKit entry point, removes unreferenced dynamic libraries at link time and checks the device binary's load commands during IPA packaging. Use the corrected artifact listed below. [First failing run](https://github.com/kipd0/kipd0-code-editor/actions/runs/47059805230) · [Second pre-fix run](https://github.com/kipd0/kipd0-code-editor/actions/runs/47061534959)

**Physical acceptance and compatibility (initial archive, historical).** At this initial checkpoint, NOT TESTED on a physical iPad or iPhone for Build 04. See the later owner-reported device results below. Linux SSH protocol coverage was observed on loopback. macOS as a remote server, native Windows, WSL, Termux, Raspberry Pi, VPN routing, Keychain persistence on iPad, Files providers and device suspend/reconnect remain unverified. The setup guide identifies each target separately. The owner chooses acceptance after the device checklist. Build 05 remains deferred.

**Boundaries.** Each SFTP transfer is limited to 8 MiB, a listing to 4096 entries and exec output to 64 KiB. Login supports passwords and unencrypted private keys. Closed sessions start fresh on reconnect; shell history depends on the server. Exec displays stdout/stderr after completion. The server controls its shell working directory. SFTP root is a browsing setting and server account permissions govern access. After interruptions a hidden temporary can require manual cleanup. DNS resolution can outlast a cancellation request. Local commands are read-only and operate on saved files. See the device guide for profile identity, transfer and platform limitations.

**Changed files.** Both workflows in `.github/workflows/`; `ios/scripts/prepare-ssh.sh` and `ssh-exit-status.patch`; `ios/Workbench.xcodeproj/project.pbxproj`, `ios/Info.plist` and `ios/Workbench-Bridging-Header.h`; `ios/Workbench/WorkbenchView.swift`, `Workspace/Workspace.swift` and `FileSystem/ProjectDisk.swift` under Workbench; `ios/StorageTests.swift` and `ios/ConnectionTests/openssh.py`. Under `ios/Connections/` the additions are `LocalConsole.swift`, `Server.swift`, `ServerManager.swift`, `RemoteTerminal.swift`, `SSH.h/.c`, `TerminalRenderer.h/.m`, the terminal HTML/JS/CSS in `TerminalAssets/`, and bundled xterm.js, addon-fit, libssh2 and OpenSSL licenses. The handoff updates this file and adds [server setup and the physical iPad acceptance checklist](docs/Servers.md).

**Manual procedure.** Sign the linked IPA, open a disposable project, and follow the nine groups in the device guide. Verify first-use and changed keys independently before permitting authentication, compare transfer hashes at the server, exercise cancellation and missing connectivity, and rerun the Build 03 editor/Git checks on this specific binary. Record PASS/FAIL/NOT TESTED with the exact SHA, device and server for each group. [Device checklist and build commands](docs/Servers.md#physical-ipad-acceptance) · [Signing guide](docs/Signing.md)

### Build 04 verified device archive

Use code revision `67be248909f3bef96be962b9a5e8cde29d99be66`. The intermediate attempt at `3da2c75` requested an explicit weak link to a library absent from the SDK and failed to link. The corrected revision removes that option. Its independent device workflow passed the archive, loader check and artifact upload. Download the ZIP, extract `kipd0-unsigned.ipa` and sign for the device. [Corrected unsigned IPA](https://github.com/kipd0/kipd0-code-editor/actions/runs/47064126689/artifacts/15698916883) · [IPA-only build](https://github.com/kipd0/kipd0-code-editor/actions/runs/47064126689)

The downloaded artifact ZIP matched GitHub's SHA-256 `092c809f8c1671328e6e8da271120721124a0c7f78156054eac96e69f3f23551`. The inner IPA is 2,803,663 bytes; SHA-256 `dccf9da540c07248ef76aa09b09f67e70e93fa1079f73ae14b1fb48c2db5ea19`. Independent inspection verified an arm64 iOS executable, minimum OS 16.0, iPhone/iPad device families, Files and local network usage keys, byte-identical bundled renderer assets and license notices. The device binary has no strong load command or undefined symbol import from the optional Swift WebKit overlay.

**Final full CI passed on the same code revision.** The Linux SSH integration job passed, including password withholding and interrupted publication. The macOS job passed Git round trips, storage and local-command safety tests, simulator/device dependency builds, and the unsigned archive. The iPad simulator launched the corrected app and passed both editor save/restore and Git working/staged diff tests, with two tests and zero failures. The independent device archive and this full workflow provide separate results. [Final full CI](https://github.com/kipd0/kipd0-code-editor/actions/runs/47064126450)

An additional local Linux run compiled the production C bridge with UndefinedBehaviorSanitizer and non-recovering checks. The SSH suite and an empty-file upload/download under a Unicode filename passed. The remaining acceptance step is owner testing of the corrected IPA on a physical iPad, including real LAN/VPN, touch input and Files/Keychain behavior.

### Build 04 follow-up · 2026-12-03

Owner's latest physical iPad report on the preceding build supersedes the earlier pending-device note for the submitted checks. **11/15 passed, 2 failed, 2 untested.** Both upload methods, nested project browsing, remote Rust compilation, terminal resizing and all tested regressions passed. The installed SHA and device details were not independently verified. Failed: app switching and touch arrow availability. Untested: duplicate upload and Up-arrow history. Branch head before these fixes was `0bb9b46ff9af3ebdf8b545a0a09cc9ee2ba6e706`.

Implemented on the milestone branch: retain live PTYs through app switches, keep recent terminal screens for scrollback, reconnect through normal host verification, and add touch arrows, ESC, TAB, one-shot CTRL/ALT, HOME and END. Terminal input and resize wake the socket poll via a nonblocking pipe. PTYs request TCP_NODELAY. The 64 KiB input limit, partial writes, 16 KiB output chunks and one outstanding renderer acknowledgement remain in force. Settings persists autosave enablement and the 1–30 second debounce (default enabled, two seconds). Manual mode prompts on dirty navigation and keeps the separate recovery journal active.

Local verification used the pinned, patched libssh2 with disposable SSH endpoints. Authentication, withholding credentials on a pin mismatch, exec, PTY input/resize/interrupt, cancellation, unsafe paths, duplicate upload preserving the original bytes, binary round trip and interrupted publication passed. Ten loopback input samples per mode gave median enqueue-to-echo times of 12.07 ms with timed polling and 0.41 ms with wakeups, both with TCP_NODELAY. Headless Chromium exercised the bundled page through a mock native bridge and passed accessory byte sequences and modifier release. For twenty serial five-byte writes its median call-to-xterm-ack time was 4.1 ms. These measure separate host-side stages. Content-free Instruments signposts cover native WebKit submission through acknowledgement for device profiling. Physical tap-to-echo latency, native WebKit acknowledgement timing and iPadOS suspension remain unmeasured.

At this follow-up checkpoint, full macOS CI, the independent device archive and owner acceptance of this revision were pending; see the subsequent results below. The push triggers both workflows. The owner will sign the IPA and repeat the [device checks for these fixes](docs/Servers.md#build-04-retest-on-ipad), recording the artifact SHA, device, server and individual outcomes. Linux did not run Xcode, the new manual-save simulator assertions or a physical device.

## Build 04 handoff — owner-approved checkpoint merge (2026-12-03)

The owner requested merging `milestone-4-connections` into `main` and updating the documentation after testing the latest IPA. This is a working checkpoint, not a clean-CI or release acceptance claim. The owner explicitly deferred the external Files picker repair. Do not mark Build 04 fully complete while the documented CI failures and regression remain unresolved.

**Build evidence:** latest code revision `5efa9de527d8da53f90ad2b93e7a7129efa2181b` (before documentation-only commits). [IPA-only workflow](https://github.com/kipd0/kipd0-code-editor/actions/runs/47111466106) succeeded; [device IPA artifact](https://github.com/kipd0/kipd0-code-editor/actions/runs/47111466106/artifacts/15722951682). Artifact ZIP digest reported by GitHub: `sha256:34fd424b82377442007ef83b4a63c02343744ace4d41954ebca6149e18174b8a`. The owner's installed IPA hash was not independently verified. Test environment: physical iPad running via LiveContainer, Android Termux SSH server, touchscreen input. Exact hardware, network RTT, OS versions and server versions were not recorded for this test.

**Latest physical-device report: 21/22 PASS, 1 FAIL, 0 NOT TESTED within the submitted checklist.**

- Terminal (9/9 PASS): app switching without disconnect, smoother typing (qualitative), immediate Ctrl+C interruption of sleep, touchscreen arrows, Up-arrow history, Tab completion, multiline paste, rotation resize, disconnect/reconnect.
- Autosave (6/6 PASS): disable autosave, configurable delay, Save, Discard Changes, Cancel, re-enable autosave.
- Regression and safety (6/7 PASS): Upload from Project, duplicate upload rejection, remote Rust compilation/execution, SFTP download, saved SSH login and local Git. **FAIL: Upload from Files opens the system picker but files cannot be selected.** This worked on the preceding IPA; cause not established. Owner defers repair. Use Upload from Project as a temporary alternative. Do not claim native-install behavior or private-key import compatibility from this report.

Earlier Termux device tests also passed saved-login persistence, invalid-password rejection, project-profile isolation, folder browsing, local command safety and airplane-mode local commands. Physical compatibility of native Windows, WSL, macOS, other Linux targets, VPN routing and iPhone remains unverified. The reported successful short app switches do not guarantee indefinite background SSH survival under iPadOS.

**Full CI is RED on the same code revision:** [run 47111466119](https://github.com/kipd0/kipd0-code-editor/actions/runs/47111466119).

- [OpenSSH job](https://github.com/kipd0/kipd0-code-editor/actions/runs/47111466119/job/144271040928) failed at `ios/ConnectionTests/openssh.py:174`: the PTY test displayed the requested 35 x 90 size, interrupt marker and exit command but violated the combined assertion (approximately 30 seconds elapsed rather than under 10). Password acceptance/rejection and pin-before-login checks passed. A race between the marker and sleep startup is plausible from the test ordering, but not verified; a transport regression is not ruled out. Physical Ctrl+C passed. Investigate and rerun the pinned integration suite; do not weaken its assertions or label the failure resolved.
- [Foundation job](https://github.com/kipd0/kipd0-code-editor/actions/runs/47111466119/job/144271040488) failed in `PersistenceTests.testEditSaveAndRestore` at line 78 (unsaved-changes prompt wait); the Git working/staged diff UI test passed. Owner-reported manual Save/Discard/Cancel tests passed, but the simulator failure is not yet classified as automation-only. Inspect and resolve before full acceptance. The independent device archive is separate from full CI.

**Next handoff:** retain the above issues as open follow-ups. Preserve current working terminal, autosave, SSH security and file-transfer behavior. Whole-project upload, incremental sync and conflict detection are Build 05 scope; dedicated remote build profiles are Build 06. No Build 05 branch or implementation is authorized by this merge request alone. To conserve Codex usage, implementation agents should run available local checks, push the scoped changes and report workflow links without repeatedly polling CI; the owner/ChatGPT can verify actual CI results separately. This is a handoff workflow preference, not a waiver of testing requirements in AGENTS.md.

## Build 05 · Synchronization

### Engine and transport checkpoint

The recovered milestone branch started at `766f5e6` and includes the owner's documentation update at `0810e46`. The new Swift engine and C SFTP operations preview saved project files, detect changes with SHA-256, protect conflicts and remote-only files, and apply a reviewed batch over one authenticated SFTP session. App-private baseline records and an interrupted-transfer journal support retry. The Linux CI job now builds and exercises the production synchronization code against disposable OpenSSH.

Local Linux checks with Swift 6.1.2 and the pinned, patched libssh2 passed. A first batch uploaded 40 files and adopted an identical server file. The unchanged repeat read and wrote zero SFTP file-content bytes. Two equal-length edits with restored timestamps uploaded 16 bytes total. Checks passed for exclusions, mode preservation, separate profiles and roots, stale previews, reviewed renames and deletions, conflicting edits, corrupt stages, socket interruption, restart recovery, concurrent publication, traversal, symlinks and a paced 192 KiB upload. The existing SSH authentication, PTY, exec and single-file SFTP checks passed. The original foreground-interrupt timeout reproduced locally. Its test now emits readiness from the foreground job and retains the original exit, resize and elapsed-time assertions.

Checkpoint files are the engine, manifest, filesystem adapter and C operations under `ios/Sync/`, the SSH bridge and private SFTP header under `ios/Connections/`, `ios/SyncTests/`, `ios/ConnectionTests/openssh.py` and the Linux job in `.github/workflows/ios.yml`. The host command is `ios/SyncTests/test.sh` with the dependency paths set as in that job. The app entry point, device workflow and device checklist are in the subsequent handoff. Xcode and physical-device acceptance require separate verification.
