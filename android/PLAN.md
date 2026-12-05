# Android port — feature parity tracker

Target: iOS main at 4b51d81c2a739fd7fb1e81bb59036708c968a4b3. Keep iOS unchanged. Android uses official Termux; no Alpine, ios-linuxkit, bundled distro, or custom package repository.

## Architecture and build
- Android Activity/Kotlin host, local WebView workbench, CodeMirror editor, existing iOS xterm.js and fit assets.
- SSH strictly to 127.0.0.1:8022, with a user-supplied Termux ECDSA (or Ed25519) host public key. Password is not persisted. SFTP operates on the real Termux ~/Projects directory; separate shell channels use PTYs. No root, no shared-storage sync or world-readable project files. The initial SSH setup is manual.
- Preview is a separate WebView with no native bridge, limited to resources from the current project. It reads saved project resources with an unsaved text overlay. Preview can be split or fullscreen and displays JavaScript console messages.
- Gradle 8.10.2, Android SDK 35, Java 17, npm install. GitHub Actions Android APK workflow produces a debug APK.
- UI reuses the iOS theme color definitions; platform-native SwiftUI/UIKit views cannot be reused directly. Current UI is a first implementation, not a pixel-verified replica.

## Feature checklist (initial implementation, not device-tested)
- [x] Project list, project creation, recent project ordering, expandable explorer, file/folder creation and rename
- [x] Text editing, syntax modes, line numbers, indentation, bracket matching/auto-close, undo/redo, word completions, code folding, comment, JSON formatting, multiple selections, delimiter navigation
- [x] Tabs, split editors, split placement toggle, status line, custom coding symbols
- [x] Find/replace, replace all, go to line, quick open, bounded project search
- [x] Cut/move, binary-safe file/folder copy and duplicate, trash move, restore and permanent deletion (local metadata)
- [x] Autosave, disk conflict detection before save, local draft recovery, limited local version history
- [x] Terminal tabs, PTY resize, input, restart, extra keys, native Termux packages/commands
- [x] HTML preview, split/fullscreen, resource loading, refresh, JavaScript console, unsaved text overlay
- [x] Five appearance themes, separate editor theme, font size, autosave preferences, activity rail, command palette, Zen mode, explorer resize, dock placement
- [ ] Build and device validation; screenshot comparison against iOS on phone/tablet and fix UI differences
- [ ] External folder picker, import/export, drag/drop, trash metadata durable in Termux
- [ ] Better split/dock resizing, compact navigation behavior, command pinning, persistent open tabs/project selection, unsaved-change dialogs and per-file selection restoration
- [ ] Durable recovery/history outside WebView localStorage, recovery conflict resolution, refresh after shell changes, autosave lifecycle tests
- [ ] Preview security, MIME and live refresh parity tests
- [ ] Native terminal selection/copy/paste behavior and Android clipboard verification, keyboard modifier integration, accessibility, terminal backpressure and session lifecycle tests
- [ ] Automated parity tests, keyboard shortcut audit, touch/stylus/IME testing, Android tablet/rotation testing
- [ ] Review dependencies and license notices, production signing, APK release.
 
## Test instructions
Install official Termux from its official distribution, open it and run:
```sh
pkg install openssh
passwd
sshd -o ListenAddress=127.0.0.1
whoami
cat $PREFIX/etc/ssh/ssh_host_ecdsa_key.pub
```
If sshd is already listening on all interfaces, stop that instance first and restart with the above loopback binding. Use a strong password. Install the debug APK, connect with username/password/public key, create a project. In a terminal, verify pwd, create a file with shell, refresh explorer, edit and save it, check contents from shell. Verify multiple terminals, keyboard input, resize, Ctrl-C, and HTML preview. Clone repositories under ~/Projects (not shared storage) so build tools retain normal permissions.
 
Local build from repository root:
```sh
npm install --prefix android --ignore-scripts
gradle -p android :app:assembleDebug
```
No iOS changes should be made as part of the Android port.
