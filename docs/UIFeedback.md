# Build 11 — Owner UI feedback and fix backlog

Collect physical iPad feedback here before implementing the fixes together. Preserve the approved Graphite design and existing functionality. Owner authorized the consolidated UI-001–UI-007 implementation pass on 2026-12-04. Use this backlog as the scope of the fix pass; where it supersedes the initial design specification, follow the owner feedback. Do not expand into unrelated redesigns or features. Keep IDs stable; mark fixed only after implementation and record verification separately.

## UI-001 — Inline Spotlight-style toolbar search

- Status: Implemented. Apple CI and device verification pending. Implemented with the shared toolbar field and the existing bounded offline filename search. Priority: Medium (interaction/usability).
- Current behavior (owner screenshots, 2026-12-04): tapping the main toolbar's “Search files or commands” field opens a large Quick Open sheet with a separate search field and file list. The original toolbar field cannot directly accept the query.
- Requested behavior: the toolbar search itself is editable; typing immediately displays matching project filenames in a compact list anchored below the field, similar to the iPad Spotlight interaction shown by the owner. No separate full-size search window or duplicate search field on regular-width iPad.
- Acceptance: focus the original field with one tap; type a partial filename and show live filtered matches including filename and relative path to distinguish duplicates; select a result to open the file via existing unsaved-change protection; close the list when a result is selected or dismissed (Escape/outside tap); preserve the workspace behind it. Reuse existing local quick-open search and limits, with no network dependency. Support touch and hardware keyboard selection, and adapt the same single-field experience to compact widths. Preserve existing separate project-content search and command palette capabilities; the toolbar label should accurately describe supported searches.
- Reference: owner supplied screenshots of current Quick Open sheet and native iPad Spotlight results. Screenshots remain in the conversation and are not uploaded to the repository.

## UI-002 — Inline command palette with pinned commands

- Status: Implemented. Apple CI and device verification pending. Implemented with an anchored command list and persistent pins keyed by command ID. Priority: Medium.
- Current behavior: the toolbar command palette opens a large separate sheet.
- Requested behavior: use a compact anchored scrollable menu like the Run dropdown, leaving the workspace visible. Keep live command filtering, touch and keyboard execution, and dismissal. Long-press a command to pin/unpin it; pinned commands appear first and persist across opens/relaunches. Use real command identifiers and preserve existing actions and shortcuts. Provide accessible pin/unpin alternatives; long-press must not execute the command.

## UI-003 — Consolidate duplicate development-tool entry points

- Status: Open. Priority: Medium.
- Owner report (first screenshot): Terminal, Servers and Build & Run activity-rail buttons and the toolbar Run menu all open the same bottom dock/window (Problems, Terminal, Build Output, Sync). Multiple buttons for the same destination are unnecessary.
- Requested behavior: retain just one dedicated button for opening the shared development dock; remove redundant visible launchers for that same window. Preserve every actual tool and operation, including real terminal, server management, Run, Test, Sync & Build, Batch Sync, problems and build output. Make each reachable inside the consolidated interface, and retain safe sync/build reviews, profile selection and existing shortcuts. Suggested placement (implementation decision, not explicitly selected by owner): one clearly labeled development-tools entry in the activity rail, with run/test/build/sync actions within the shared panel; keep separately reachable server configuration inside it. Do not remove functional capabilities simply to reduce buttons.
- Acceptance: no redundant buttons opening the same dock in the main chrome; all prior operations remain reachable and perform their real actions; panel tabs and session state remain usable.

## UI-004 — Surface frequent editor actions and remove duplicate split entries

- Status: Open. Priority: Medium.
- Owner report (second screenshot): Undo, Redo and Toggle Comment are buried in the editor overflow menu, despite frequent use. Split: <filename> entries duplicate the dedicated split button in the main toolbar.
- Requested behavior: move Undo, Redo and Toggle Comment out of the overflow into directly accessible compact editor controls (suggested placement: near Save in the editor breadcrumb/action row). Remove split entries from the editor overflow; the existing dedicated split control handles all split selection/closing. Preserve keyboard shortcuts, undo history, focus/selection and the active editor pane; show appropriate disabled state where unavailable. Do not remove other overflow actions.
- Acceptance: all three common actions work in one tap on an active editable file, with no menu opening; split remains fully accessible through its dedicated control; compact widths adapt without clipping or making essential actions unreachable.

## UI-005 — Remove duplicate Settings button

- Status: Open. Priority: Medium.
- Owner report (third screenshot): both top-toolbar gear and left activity-rail gear open the same Settings screen.
- Requested behavior: keep only one visible Settings entry in the normal workspace chrome. Suggested placement (not explicitly selected by owner): retain the activity-rail gear and remove the top-toolbar duplicate; compact layouts must still provide Settings access. Preserve all settings and existing keyboard/accessible navigation.
- Acceptance: exactly one normal visible Settings button on regular-width iPad, opening the existing fully functional Settings screen.

## UI-006 — Streamline Rust analysis setup and prefill remote Cargo directory

- Status: Open. Priority: Medium (interaction/usability).
- Owner report (2026-12-04): tapping Start Rust Analysis in the editor currently requires selecting a server again, opening that server's general management screen, and then tapping Remote Rust Analysis. The active project already has a server selected in the toolbar beside Run. The analysis form also asks the user to manually enter an absolute remote Cargo directory despite the project and remote workspace already being configured.
- Requested behavior: tapping Start Rust Analysis should open the Remote Rust Analysis configuration directly for the currently selected server, skipping redundant server selection and general server management. Prefill the absolute remote Cargo directory from the selected project's configured remote workspace on that server.
- Implementation constraints: reuse the existing project/server/root mapping and verified remote path resolution (including relative roots and nested Cargo workspaces); never substitute the local iPad path or guess an absolute server path. Preserve a previously approved valid project/server-specific Cargo directory where applicable; allow manual editing or choosing a nested Cargo directory. If no server is selected or no valid remote workspace mapping can be resolved, show only the necessary selection/configuration step or an actionable error. Never silently switch servers, sync/upload project files or start analysis. Keep host trust, saved login handling, explicit approved-tab consent, path/Cargo.toml validation and optional foreground reconnect intact. Resolve paths using existing safe mechanisms; don't require a live connection merely to display an already known valid configured path.
- Acceptance: with an existing selected server and configured remote Cargo project, one tap on Start Rust Analysis opens its analysis form with the correct server and prefilled editable absolute Cargo directory; no intervening server screens or repeated input. Switching projects or servers cannot reuse an unrelated path. Missing or invalid paths get clear recovery instructions. Starting analysis still requires the existing explicit approval and validation. Retest remembered paths, approved-tab switching and reconnect from Build 10.

## UI-007 — Flexible terminal and editor split placement and resizing

- Status: Open. Priority: Medium (workspace layout).
- Owner report (2026-12-04 screenshot): the terminal is fixed to the bottom of the editor, while the secondary editor split is fixed side-by-side. The owner wants either to occupy either position, with adjustable sizes.
- Requested behavior: allow the terminal/development dock to move between bottom and right-side placements on regular-width iPad. Allow the secondary editor split to move between side-by-side (vertical divider) and stacked top/bottom (horizontal divider), including placing the secondary editor in the current terminal area while the terminal occupies the side area. Both editor split and terminal/dock must be independently resizable in either supported orientation with touch-friendly drag handles. Provide discoverable move/placement controls; exact control design is an implementation choice. Keep the currently approved Graphite appearance.
- Implementation constraints: preserve existing editor buffers, active pane, undo/redo, selection, unsaved-change guards, preview functionality, terminal sessions, running builds, SSH connection and PTY resize behavior when changing layout; do not restart or disconnect sessions just to move panels. Persist placement and reasonable size preferences across relaunches. Respect available width/height, minimum readable pane dimensions, keyboard/safe areas, rotation and accessibility. Compact widths can adapt to a simpler single-pane presentation while retaining access to all tools. Avoid nested panes becoming unusably small; support collapsing/closing with existing semantics.
- Acceptance: on regular-width iPad, switch terminal between bottom and right side, switch editor split between right side and bottom, demonstrate terminal on the side while the secondary editor is below, drag each divider to resize independently, hide/reopen the dock and restore preferences after relaunch. Verify real terminal input/output and PTY resizing remain functional and edits in both panes remain intact throughout. Test narrow/rotated windows, keyboard and preview/split regressions.
