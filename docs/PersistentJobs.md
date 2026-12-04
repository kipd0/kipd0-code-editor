# Build 09A · persistent SSH jobs

Remote Builds defaults to the existing foreground build over SSH and SFTP. The optional helper runs under your SSH login on demand. Batch Sync has a separate server-side hash switch. The helper uses the existing SSH host pin, authentication and port.

## Install on the server

**Linux x86_64.** From the full CI run for your chosen commit, download and unzip `kipd0-helper-linux-x86_64-<SHA>` on the server. Confirm the repository, workflow and commit before trusting the download. From the extracted directory run the following commands as the SSH user. Installing again replaces the previous executable. Finish active jobs before updating.

```sh
sha256sum -c SHA256SUMS &&
install -d -m 700 "$HOME/.local/bin" &&
install -m 700 kipd0-helper "$HOME/.local/bin/kipd0-helper.new" &&
mv -f "$HOME/.local/bin/kipd0-helper.new" "$HOME/.local/bin/kipd0-helper"
```

**Native source build.** Use an installed Rust toolchain, C linker, Git and sha256sum. On Termux use a current Termux installation, keep files in its private home, and install native packages with `pkg install git rust clang openssh coreutils`. Run `sshd` and use the Termux username from `whoami` and the configured SSH port (usually 8022). Verify the SSH host fingerprint in the app. Keep Termux awake for the test, using `termux-wake-lock` if available. Android or the vendor battery manager can still suspend or terminate the server.

From a trusted checkout on the target machine, use the exact 40-character commit shown in the handoff as EXPECTED_SHA. Run the block after setting that variable. The source comparison pins the checkout, Cargo verifies locked dependency checksums, and the final check verifies the staged installation before replacing the executable.

```sh
git clone --branch milestone-9-advanced-remote https://github.com/kipd0/kipd0-code-editor.git kipd0-helper-src &&
cd kipd0-helper-src &&
git checkout --detach "${EXPECTED_SHA:?set the trusted commit SHA first}" &&
test "$(git rev-parse HEAD)" = "$EXPECTED_SHA" &&
cargo build --release --locked --manifest-path server/Cargo.toml &&
install -d -m 700 "$HOME/.local/bin" &&
install -m 700 server/target/release/kipd0-helper "$HOME/.local/bin/kipd0-helper.new" &&
printf '%s  %s\n' "$(sha256sum server/target/release/kipd0-helper | cut -d' ' -f1)" "$HOME/.local/bin/kipd0-helper.new" | sha256sum -c - &&
mv -f "$HOME/.local/bin/kipd0-helper.new" "$HOME/.local/bin/kipd0-helper"
```

Linux x86_64 was exercised over loopback OpenSSH. ARM64 Android passed Rust target checking only. Termux execution, Android background restrictions, other Linux architectures and WSL require field testing. Native Windows and macOS helper binaries are unavailable. Existing standard SSH profiles remain the route on those hosts. The helper assumes a Linux-style proc filesystem, a POSIX shell, and command/SFTP sessions with the same paths.

## Physical iPad acceptance

Record the app SHA, IPA artifact name, iPad model/iPadOS, signing method, server OS/architecture, helper SHA-256, SSH port and each PASS, FAIL or NOT TESTED. Repeat the server-facing checks separately for Termux and Linux. Use a disposable project and folder.

1. Sign and install the independent unsigned IPA for the final SHA. Before installing the helper, edit and save a file offline, reopen it, then reconnect. In **Servers & Terminal → server**, test the pinned connection, open Terminal, browse over SFTP, run Batch Sync, and complete a foreground build with the optional switches off. **Remote Builds → Check helper capabilities** should report an unavailable helper. Check that ordinary builds still work.
2. Install the helper and check capabilities again. Record OS, architecture, CPU count, job slots and tools on the SSH session's PATH. Enable **Persistent jobs and server-side hashes**. Leave an existing remote-only sentinel and cache in the dedicated workspace.
3. Create a local file named `main.rs` with `fn main() { println!("device-09a"); }`. Choose the Rust parser, leave Working directory blank, and enter the command below. Declare `out/result.txt` under Artifact paths. The compiler must be on the SSH session's PATH. Save, Preview Sync, inspect uploads and confirm Sync & Build. Record the job ID and snapshot under Recent commands.

   ```sh
   set -e
   mkdir -p out
   echo started
   sleep 45
   rustc main.rs -o out/probe
   ./out/probe > out/result.txt
   cat out/result.txt
   exit 17
   ```

4. Read the next log while the command sleeps. Record the byte offset. Background the app, disconnect Wi-Fi and close it. Change the local source to print a different string and save. Reopen the same project and profile, reconnect and use **Read next log** on the original job. Repeat until it shows finished, exit 17 and the original output. Check the offset advances once per byte. **Read log from start** should replay the original beginning. Use Batch Sync to publish the local edit during a second job and verify that job also uses its original snapshot.
5. Use **Export job artifact · out/result.txt** on that job, save in Files and inspect the original contents. Compare its SHA-256 with `sha256sum "$HOME/.kipd0-jobs-v1/<job-id>/source/out/result.txt"` on the server. Repeat with a file larger than 24 KiB. Try a missing declared file, a declared symlink, and a file larger than 8 MiB. Each should report an error before Files export. Try declaring `../outside` and verify no job starts. Confirm the workspace sentinel and cache survive.
6. Start a command `echo ready; sleep 60; echo unexpected`. Read until ready, tap **Cancel remote job**, then read again until cancelled. Confirm the final echo is absent. Start two sleeping jobs, try a third, verify its rejection, then cancel the two active jobs. Switching the dedicated folder or host identity must prevent reading the original job through that changed scope.
7. Introduce an error in the Rust source, submit a fresh build, and read its result. Expect a nonzero exit and a tappable source location at the failing line. Repeat in a nested working directory. With a Java toolchain, repeat using the Java parser and javac. Deliberately create a both-side edit and interrupt a sync. Verify the existing conflict, dirty-buffer and recovery gates prevent an unreviewed build.
8. In Batch Sync enable **Use server-side hashes** and **Also hash locally unchanged remote files**. Repeat Preview Sync without edits and check the reported remote file bytes are zero. Edit one file, review and apply, then verify its SHA-256 on the server. Remote-only files should still be preserved. Turn both helper switches off and repeat a standard SFTP sync and foreground build.
9. On Termux, repeat disconnect/reconnect with the Android screen locked. Record sleep duration and battery settings. If Android stops the worker, read the job after restarting SSH and record the observed state. A lost worker without a final result should report unknown. A host restart can stop a job. Keep its ID when investigating ambiguous submission or execution.

## Limits and cleanup

Persistent builds copy reviewed source files into a fresh private job tree. They do not inherit workspace caches, excluded files, remote-only inputs or empty directories. Create output directories in the build command. Foreground builds continue to use the shared workspace and its caches. Standard SFTP uploads still use reviewed whole-file staging, hash verification and atomic replacement. Helper previews batch up to 16 remote hashes per round trip. Block deltas and compressed uploads are outside this implementation.

The helper retains 32 jobs per SSH account, two running at once, and the app lists its most recent 30 commands per project/profile endpoint. Each local log interaction reads up to 192 KiB, displays a 64 KiB tail and saves its cursor. The server retains the first 8 MiB. Source and artifact limits are documented in the protocol. The job command runs with the SSH user's permissions and can create output beyond those transfer limits. Keep sensitive values out of commands and logs. On a private server, inspect completed job directories under `$HOME/.kipd0-jobs-v1`, export needed outputs and remove only the completed job directories you select. Jobs do not restart after host reboot. Turn off helper mode to use standard builds; uninstalling the executable is a separate manual action.
