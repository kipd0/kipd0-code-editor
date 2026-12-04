# Batch Sync on iPad and iPhone

Batch Sync publishes saved project files to a dedicated folder on one of the project's SSH servers. Editing, autosave, Git commits and opening a server profile work independently of sync. An upload requires a preview and confirmation.

## Use Batch Sync

1. Save the files you want to publish. Open **Servers** and use **Test Connection & Detect Platform** for your server to verify its fingerprint and authenticate. Select that server using the workbench toolbar server control. Save its login in Keychain to use it directly from the workbench. A password or key entered for one session is usable from its standalone profile screen. [Server setup](Servers.md)
2. Open the dock’s **Sync** tab or **Servers → server → Batch Sync…**. Check the server, its SFTP root and the dedicated subfolder. The app suggests a name based on the project. Use a private folder controlled by the server account. An existing folder can contain files you want to keep. **Preview Sync** reads the manifests and reports the canonical destination without creating anything there.
3. Review the uploads, exclusions, conflicts and deletions. A first-sync file with identical contents can establish its baseline without an upload. A differing pre-existing file needs an explicit choice. For each conflict, leave the switch off to keep both versions in place, or select **Use saved local version**. For a removed source, select **Delete reviewed remote file** only if you want that specific server copy removed.
4. Choose **Apply Reviewed Sync…**, check the counts and destination, then **Apply**. The app checks the preview again, uploads saved versions and reports verified transfers. If something changed, make a fresh preview. Changing dock tabs or collapsing the dock keeps the operation running. Use **Cancel Operation** to stop it. Leaving the project, closing the standalone sheet or sending the app to the background also requests cancellation.

### Reading the preview

| Entry | What happens on Apply |
| --- | --- |
| Upload | A new or changed source is staged, read back and verified with SHA-256, then published. |
| Already identical | The matching content hash can become the baseline. |
| Local unchanged | The local SHA-256 matches the baseline and the remote path is still a regular file. Its remote contents are left alone. Enable **Also hash locally unchanged remote files** to inspect remote-only edits at these paths. |
| Remote only | The server copy is preserved. Sync leaves the local tree alone. Use the existing SFTP download/export action to retrieve a separate copy. |
| Conflict | The displayed baseline, local and remote hash prefixes identify the versions under review. Selecting a switch authorizes that version only. Keeping both leaves the earlier baseline in place. |
| Review deletion | A tracked local file disappeared. A unique content match at a new path is labeled as a possible rename. The new path is verified before an approved removal of the old one. |
| Excluded or protected | The item and any skipped subtree stay outside the transfer. A file/directory type change needs attention on disk. |

Normal repeat syncs still exchange SSH and directory metadata. When local contents match their baselines and the remote paths still exist, the repeat exchanges zero file-content bytes. Verification of changed candidates and optional full verification read remote contents over SFTP.

### Exclusions and limits

Under **Exclusions and verification**, enter one shell-style pattern per line. A pattern such as `*.cache` matches names at any depth. A pattern with a slash such as `vendor/generated` matches a project-relative path. Matching is case-insensitive. Directory matches prune the subtree. To include a hidden or generated source folder, include the skipped parent name or path. Additional excludes take precedence. The preview shows the applied exclusions.

Defaults skip `target`, `node_modules`, `.gradle`, `build`, `DerivedData`, `.build`, `__pycache__`, `dist` and most hidden items. Common source-control configuration files such as `.gitignore` can sync. The sync policy is independent of Git ignore rules. Protected names cover `.git`, credential directories, environment files, common private-key and signing formats. Recognizable PEM/OpenSSH private-key headers also exclude renamed files. Add project-specific patterns for secrets stored under ordinary source names.

Each side is limited to 10,000 visited entries and 64 path components. Each transferred file is limited to 8 MiB. One SFTP session processes the batch one file at a time, with writes of up to 32 KiB. Empty files sync. Parent directories are created for files and directories are retained after deletions. Standalone empty directories, ACL/xattr replication and block-level resume are outside this version. New files use owner-only permissions with an executable bit when appropriate. Updates preserve the remote Unix permission bits where the server supports them.

### Reset sync history

In **Sync** or **Build Output**, select the dedicated remote subfolder and choose **Reset Sync History…**, then confirm. The same control is available in the standalone Batch Sync and Remote Builds sheets. The app authenticates the server and clears only the saved baseline for the current project, server identity and canonical destination. It does not change local or remote project files, credentials, exclusions, build profiles or build history. This action is available even when preview fails, including a collision with an obsolete filename in the baseline. It refuses to reset while an interrupted transfer needs recovery. After a reset, preview again to adopt identical files, review conflicts and preserve remote-only files. Real filename collisions still need to be resolved on disk.

### Recovery

After a disconnect, reopen the same server and subfolder and choose **Preview Sync**. If an operation was interrupted, choose **Recover Interrupted Transfer**, then preview again. Completed files have individual verified checkpoints. A partial file is retried from its beginning.

SFTP v3 provides no atomic operation that replaces only a specified content hash. Sync moves the existing file to a random sibling, verifies the captured version, and publishes the stage with a no-replace rename. An interruption between the two moves can briefly leave the original name absent. Recovery can restore the original or recognize a verified publication. If another writer created a different destination, both versions are retained. Expand **Recovery paths**, inspect both files on the server, move the backup you want to retain to a separate name, then retry recovery. Keep the profile and its subfolder available until recovery finishes.

Local traversal uses directory descriptors and refuses symlinks. Remote operations recheck the canonical parent and inspect path components with SFTP lstat. SFTP v3 uses path-based requests, so the dedicated tree and its ancestors must be under trusted control during transfer. Case or Unicode spelling collisions, traversal, unsafe names and special-file substitutions are refused or protected in the preview. Each project, server profile, authenticated host key, account and canonical destination has independent baseline state on the device.

## Physical device acceptance

Record the workflow commit, iPad/iPhone model, OS, installation method, server OS and connection type. Mark each group PASS, FAIL or NOT TESTED. Use a disposable workspace and compare remote bytes with a server-side SHA-256 tool.

1. **Offline edits.** In airplane mode create and save several nested files, including Unicode and an empty file. Disable autosave, make an edit, and exercise Cancel, Save and Discard Changes on dirty navigation. Relaunch and check which bytes persisted. Confirm on the server that ordinary saves triggered no transfer.
2. **First sync.** Reconnect. Prepopulate the dedicated folder with an identical source, a different same-name source, a server-only file and a build cache. Preview and examine each group. Leave the conflict off. Apply, compare hashes, and confirm the server-only file, conflict and cache survived.
3. **Incremental uploads.** Run a second normal preview and apply. Expect zero remote file bytes read in the preview and zero uploaded bytes. Edit just two sources with equal-length replacements and repeat. Expect only those two uploads. Enable full verification after changing a server copy independently and check the conflict preview.
4. **Explicit resolution.** Modify the same tracked file on both sides. First keep both, then select the local version. Change the remote copy again after preview and confirm Apply refuses the stale choice. Preview and approve the intended version and compare it on the server.
5. **Rename and deletion.** Rename a uniquely populated local file and remove another. Check the possible rename and both removal switches. Apply with deletions off, then approve only one removal in a fresh preview. Check the other old file and unrelated server files.
6. **Boundaries.** Include one normally skipped source directory, add an exclude pattern, and put a dummy `.env` and a symlink in the workspace. Inspect the excluded paths. Try a traversal component as the destination and a file/directory conflict. Switch to a second profile or subfolder and check its independent first-sync preview.
7. **Interrupt and retry.** On a slow link, sync several files including a multi-MiB replacement. Hide and reopen the dock mid-sync and check that progress returns. Tap Cancel or disconnect Wi-Fi during transfer, reconnect and follow recovery. Verify complete destination hashes, rerun unchanged, and repeat with background/foreground and relaunch.
8. **Regressions.** Repeat local Git status/commit, editor recovery, external-folder save, SSH host-key verification, terminal Ctrl+C/resize and manual SFTP Upload from Project. Record the previously deferred Upload from Files picker separately. [Server device checks](Servers.md#physical-ipad-acceptance)

### Owner-reported checkpoint — 2026-12-03

The owner reported all nine abbreviated iPad checks passed on the Build 05 device build associated with `6886d543c01c0016ebe83230067e1231cbe4ae94`: first and unchanged syncs, two-file incremental sync, remote-only file preservation, conflict confirmation, deletion protection, generated-folder exclusion, interruption/retry and remote Rust compilation. This is not a claim that all detailed acceptance groups above were exercised. The interruption produced an SFTP recovery message followed by an unsafe/unavailable/changed-type path message for a test ZIP. The owner marked retry PASS; the final ZIP hash was not independently checked. If the error persists after recovery and fresh preview, treat the affected file as unresolved; verify its final bytes before claiming publication succeeded.

The subsequent terminal wake-pipe compilation fix `fcd5f696a559c4632f730e0ce199356fc4fb8a95` passed [the independent IPA build](https://github.com/kipd0/kipd0-code-editor/actions/runs/47181682363) and [Linux OpenSSH/sync integration](https://github.com/kipd0/kipd0-code-editor/actions/runs/47181682324/job/144522384499). Full CI remains red because of the simulator autosave-switch timeout. Physical retesting of the fix revision is not recorded. See [STATUS.md](../STATUS.md#build-05-owner-approved-checkpoint-handoff--2026-12-03) for the acceptance limits and deferred issues.

Build 05 publishes source files to the server, not build outputs back to the iPad. Dedicated build profiles, streamed logs, exit status and artifact retrieval belong to Build 06. Do not launch a remote build after a failed, cancelled or unresolved synchronization; retain remote build caches.

## Builds and artifacts

Both workflows run on the final implementation push to `milestone-5-sync`. The independent device workflow archives for generic iOS and uploads `kipd0-device-test-<commit>`. Download that ZIP, extract `kipd0-unsigned.ipa` and sign it for your device. The full workflow separately runs the Linux transport/sync checks, macOS Git and storage tests, iPad simulator tests and a device archive. [Device workflow](https://github.com/kipd0/kipd0-code-editor/actions/workflows/ipa-only.yml?query=branch%3Amilestone-5-sync) · [Full CI](https://github.com/kipd0/kipd0-code-editor/actions/workflows/ios.yml?query=branch%3Amilestone-5-sync) · [Signing](Signing.md)

On Linux, set the include and library paths to the pinned, patched libssh2 build as shown in the OpenSSH workflow job. Install Swift, a C compiler, OpenSSL headers, OpenSSH server and Python Paramiko. Run `ios/SyncTests/test.sh` from the repository root. On macOS, use the following from `ios/` with an installed iPad simulator UUID in `SIMULATOR_ID`.

```sh
scripts/prepare-git.sh macosx iphonesimulator iphoneos
scripts/prepare-ssh.sh iphoneos iphonesimulator
xcrun swiftc Workbench/FileSystem/ProjectDisk.swift Preview/PreviewResource.swift StorageTests.swift -o /tmp/kipd0-storage-tests
/tmp/kipd0-storage-tests
xcodebuild test -project Workbench.xcodeproj -scheme Workbench -destination "platform=iOS Simulator,id=$SIMULATOR_ID" -parallel-testing-enabled NO
xcodebuild archive -project Workbench.xcodeproj -scheme Workbench -destination generic/platform=iOS -archivePath Build05.xcarchive CODE_SIGNING_ALLOWED=NO
```
