# Android port parity tracker

The iOS reference is `main` at `4b51d81c2a739fd7fb1e81bb59036708c968a4b3`. Keep changes on `android` and preserve `ios/`. Android uses the official Termux app and its OpenSSH server. The editor accesses `~/Projects` by SFTP, and each terminal is an SSH PTY in the same directory. No distribution, shell runtime, or project mirror is packaged.

## Implementation status

| Area | Android implementation and evidence |
| --- | --- |
| Project library and explorer | Project list, recent projects, expandable folders, file and folder creation, rename, copy, move, duplicate, and trash. Trash records live alongside entries in Termux. Legacy local trash entries are still offered on the installation that created them. |
| Storage Access Framework | Import files with a multi-select picker or choose a tree to import as a project or subfolder. Export files and project trees to a selected destination. Transfers stream binary data, and imports stage the new entry before publishing it. SAF folder selection imports a snapshot into Termux. Opening a provider tree in place is still missing because a SAF URI is not a Termux POSIX path. |
| Drag and drop | Workbench tree files and folders can be moved to folders, with Ctrl-drag for copying. Android content-URI file drops target the active project root. Folder drops from other apps and outgoing drag are unverified or unsupported. |
| Workspace persistence | Project, open tabs, active and secondary tabs, explorer expansion, navigator and terminal visibility, Zen, split and dock layout, and per-file selections are persisted. Reconnect with the same verified Termux identity to restore. A restored dock starts a new shell. Running processes, terminal scrollback, and editor undo stacks do not survive a process restart. |
| Saving and recovery | Debounced autosave, private atomic per-file draft checkpoints, five saved versions per file, clean-buffer refresh, and checked overwrite of disk conflicts. Close, project switch and trash offer Save, Discard Changes, and Cancel. Browser tests cover representative cases. A hard kill can lose edits since the last checkpoint. Concurrent shell edits can still race the final SFTP rename, since SFTP provides no compare-and-swap operation. |
| Editor | CodeMirror syntax modes, contextual indentation, bracket completion and matching, multiple selections, folding, word completion, literal find/replace with confirmed Replace All, project search, and quick open. Content search is bounded to 1,000 paths and 100 results and includes open buffers. Text editing is UTF-8 with a 2 MiB limit. Uniform CRLF is preserved. Mixed newline conventions and language-specific completion still need parity work. |
| Shortcuts and coding keys | Cmd/Ctrl+S, P, Shift+P, B, F, Shift+F, L, W and / are wired to the iOS workbench actions. Command pins persist. Terminal focus reserves shell chords. Configurable coding symbols and terminal modifier keys are available. Physical keyboard, IME, and accessibility validation remain open. |
| Terminal | Localhost SSH on port 8022, pinned host public key, in-memory password, keepalive, bounded output delivery with renderer acknowledgements, multiple sessions, clipboard, long-press selection, restart, dock resize and fullscreen. Filesystem refresh runs after command input, on resume, and periodically while visible, so shell changes eventually appear even after a long-running command. Native touch, clipboard, output saturation, and reauthentication remain to be exercised on devices. |
| Preview | Isolated WebView without a native bridge, local HTML and supported images, resource loads from the project, unsaved text overrides, refreshed buffer display, and a bounded JavaScript console. Hidden and unsafe path components are rejected. Native Markdown, JSON, PDF, and other iOS preview formats, along with resource and isolation device tests, are still open. |
| Appearance and form factors | Five iOS theme choices and independent editor colors, themed chrome, activity rail, explorer, tabs, file actions, status bar, pane handles, terminal controls, and responsive compact and wide layouts. Toolbar symbols and platform dialogs differ. Screenshot comparison and physical phone, tablet, rotation, multitasking, mouse, trackpad, and Xiaomi Pad 8 Pro testing remain open. |

## Automated checks and APK

- The [Android APK workflow](https://github.com/kipd0/kipd0-code-editor/actions/workflows/android.yml?query=branch%3Aandroid) installs SDK 35, builds the debug APK, runs Kotlin unit tests and Android lint, and uploads `kipd0-android`.
- [Run 47564178519](https://github.com/kipd0/kipd0-code-editor/actions/runs/47564178519) passed the APK build, Android lint, Kotlin path tests, and the browser regression suite then present. The suite now also checks clean-buffer refresh and literal replacement.
- Browser tests use the real workbench assets and a simulated native bridge. They cover reconnect restoration, retained drafts, selections, pins, CRLF, edit-during-save, disk conflicts, discard/cancel behavior, folder-picker routing, and literal replacement. They do not exercise the Android WebView, SAF provider, or live SSH server.
- The Android and reference iOS trees were compared with `git diff --exit-code FETCH_HEAD -- ios` after fetching `main` read-only. Device runtime and screenshot parity have not been verified.

From the repository root with Node 22, Java 17, Gradle 8.10.2, and Android SDK 35 available:

```sh
npm ci --prefix android --ignore-scripts
(cd android && npx playwright install chromium && npx playwright test --workers=1)
node --check android/app/src/main/assets/workbench.js
gradle -p android :app:assembleDebug :app:testDebugUnitTest :app:lintDebug
```

## Device checks for the next pass

Install official Termux and run the following in its terminal. If an SSH server is already running, stop that instance before restarting it with the loopback binding.

```sh
pkg install openssh
passwd
sshd -o ListenAddress=127.0.0.1
whoami
cat "$PREFIX/etc/ssh/ssh_host_ecdsa_key.pub"
```

Install the workflow APK and connect with the displayed username, password, and complete host public key. Verify that a wrong host key is rejected. Create a project in the UI and use its terminal to confirm that `pwd` points to that project. Create and edit files from both sides, including a clean open tab and a dirty one. Test split restoration and crash recovery by force-stopping Android and reconnecting. Verify SAF import and export using both binary files and nested folders, and confirm the exported bytes match the originals. Confirm trash survives app data loss by testing with a disposable installation and project.

Compare the phone and tablet workspace side by side with iOS at the reference revision. Test the Xiaomi Pad 8 Pro with a hardware keyboard, touch, trackpad, portrait and landscape, split-screen windows, and resizing while the keyboard is open. Check terminal selection and paste, repeated Ctrl/Alt shell chords, concurrent terminals, a high-output command, and reconnect after restarting SSH. Test preview with unsaved HTML, CSS and JavaScript, relative assets, blocked remote requests, and a console-heavy page. Record actual results here before marking device parity complete.
