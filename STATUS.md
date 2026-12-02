# Milestone 1 · Foundation / Build 01

- [x] Build 01 implementation on `milestone-1-foundation`
- [x] Physical iPad acceptance, including Apple Files visibility (owner-reported)
- [x] Foundation 1 accepted by owner; approved to prepare the Build 02 branch
- [ ] Build 02 — Editor (next milestone; implementation not started)
- [ ] Builds 03–10 deferred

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
