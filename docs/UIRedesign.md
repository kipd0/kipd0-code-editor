# Milestone 11 — UI/UX redesign

Owner approved the previously presented “Redesigned main editor” Graphite concept on 2026-12-04. Target branch: `milestone-11-ui-redesign`. Functional baseline: Build 10 accepted checkpoint `85e6da89fd3fe29a06eb9034f6c3d98e94b1b78c` (application/CI revision `818b629e572f1c866e16c9e3e3a9980e31acd7a7`). See STATUS.md for actual acceptance and outstanding tests.

![Approved concept — reconstructed Graphite workbench reference](media/workbench-graphite.svg)

This is a reconstructed static design reference from the approved illustration, not a screenshot or implemented app. Example project, source, terminal output, sync and connection indicators are illustrative only. Follow the layout, hierarchy, proportions, color and interaction intent; do not hardcode the sample data. Maintain real functionality and adapt to device width rather than copying desktop pixel sizes.

## Scope and non-negotiables

A complete presentation, navigation and interaction redesign of the existing native app, with the main workbench the first priority. Use SwiftUI and the existing UIKit/editor/terminal bridges. Retain existing models, editor engine, services, deployment target (iOS/iPadOS 16), bundle identity, file formats, bookmarks, project state, recovery, credentials and host trust. Preserve offline/local-first editing, explicit remote consent, sync conflict and deletion reviews, Git safety, preview isolation and existing tests. No new AI agent API, local compiler, telemetry, account, dependency overhaul, paid service or gameplay-related work. No feature removal to simplify the layout. A future AI panel can be accommodated by the layout but no dummy AI button or fake feature should ship.

## Visual system

- Graphite default for a fresh installation (respect previously saved appearance and system accessibility preferences; migrate settings safely). Offer System, Graphite dark, Midnight black, Xcode-inspired light and Nord; keep existing font-size preferences. Theme the whole workspace, sheets, panels, terminal and supported editor syntax via shared semantic tokens, not scattered per-view constants.
- Reference colors: editor #15171C, toolbar/tab strip #20232B, activity rail #1B1E25, explorer #1C1F26, terminal #111319, separators #333740, status bar #252F41, primary text #E0E5F0, secondary #A4ADBF, accent #6BA1FF, selected row #2C3B54, success #55CC92. Adapt colors for contrast and light mode; never rely on color alone.
- Compact flat chrome, thin dividers, restrained rounded selections, SF Symbols and native typography. Monospaced code/terminal. Avoid oversized cards, excessive padding, gradients and heavy blur. Use 44pt effective touch targets, readable contrast, accessibility labels, focus states and Reduce Motion support. Visual density may change with keyboard/pointer or narrow layouts but touch remains first class.

## Main editor layout — required

Landscape regular-width iPad: single horizontal toolbar, then activity rail + resizable navigator + main editor, with a docked bottom panel beneath the editor and a full-width status bar. The reference 1000×620 illustration uses a 48-unit toolbar, 49-unit rail, 205-unit navigator, 37-unit tabs, and 24-unit status bar. These are proportions, not hard device points. Main editor should dominate; default bottom panel around 30% of available editor height when open. Preserve minimum useful editor width, allow collapse and drag-resize, and restore user-selected sizes. Do not add permanent right sidebar or minimap.

| Region | Required behavior |
| --- | --- |
| Toolbar | Sidebar toggle, app/project name with project switcher, centered search/quick-open field, actual active server connection indicator, prominent Run with Build/Test/Sync & Build profile actions, command palette, split/preview controls, settings. Condense less-used items into an accessible overflow at narrow widths. No action initiates a remote transfer/build without existing consent and profile checks. |
| Activity rail | Explorer, Search, Source Control, Terminal, Servers, Build & Run, GitHub, Settings. Choose recognizable SF Symbols and tooltips; highlight current selection, offer badges only for real counts. Terminal opens the bottom panel; other features use navigator or suitably sized detail content. No deep nesting behind a generic search menu. |
| Explorer | Collapsible project tree, language/file icons, real Git change markers where known, selected file highlight, New File/Folder and overflow, native context menus. Keep all current file operations and external folder behavior. Recent files/outline only if supported by real existing data; omit rather than fake unsupported sections. |
| Editor | Horizontal scrollable tabs, dirty indicator and close affordance, breadcrumbs, existing editor features and split/preview behavior. Respect undo stack, selection, scroll, IME, keyboard shortcuts, native accessory and file recovery when switching panels. Avoid destroying/recreating editor state during navigation. |
| Bottom dock | Problems (real diagnostics), Terminal (existing local command dispatcher and real remote SSH sessions, clearly labeled), Build Output (real logs/cancel/history/artifacts), Sync (preview/progress/conflicts). Tabs switch without unnecessary disconnection; hide/collapse and drag-resize, restore state. Keep terminal input focus, PTY resize and Ctrl+C; preserve running work when panels hide, and indicate disconnect honestly. Modal confirmations remain for safety-critical actions. |
| Status bar | Real branch, sync state for selected server/root, diagnostics counts, Rust analyzer state, cursor line/column, encoding/language and saved/dirty state when known. Omit or label unknown values, never manufacture status. Compact overflow on smaller windows. |

Additional layout rules: Zen mode collapses non-editor chrome with accessible exit; split/preview uses existing engine, does not stack so many panes that code becomes unreadable. Portrait, Stage Manager/split view and compact iPhone adapt to available width (not orientation alone), using a single pane or collapsible overlay/drawer and reachable bottom tools. Keep safe areas and software keyboard insets correct; support hardware keyboard, trackpad, mouse, Dynamic Type and VoiceOver. Maintain existing shortcut bindings, add nonconflicting shortcuts only with tests. Keep UI responsive during async operations; scope busy/disabled states to relevant operations without relaxing safety guards.

## Other screens

Redesign project library, Git and GitHub, servers/SFTP, build profiles/history/artifacts, sync review/conflicts, Rust analysis, previews and preferences with the same visual hierarchy. Prefer inline/side/bottom panels for frequent work, focused sheets for setup, authentication, file picker and critical confirmations. Git diffs, logs and remote output must remain readable and selectable. Settings grouped into Appearance, Editor, Workspace, Connections/Build and applicable security/privacy controls; preserve every existing preference and meaning. Do not rewrite functional backends simply to move a view.

## Implementation checkpoints

1. **11.1 — Graphite shell and themes:** inspect baseline, introduce semantic theme tokens and reusable toolbar/rail/panel primitives; build responsive workbench with navigator, tabs, breadcrumbs, editor and status bar; wire genuine existing actions; preserve editing and focus. Add layout/theme persistence tests. This is the visual priority.
2. **11.2 — Integrated development tools:** dock terminal, problems, build output and sync; surface Git, GitHub, server and analysis views; verify real state, async cancellation, session lifetime, keyboard/PTY resizing, existing safety confirmations and remote/local distinction. Keep preview/split and resize behavior intact.
3. **11.3 — Library/settings/polish:** unify remaining screens and themes, portrait/compact layouts, keyboard/pointer, accessibility, Zen mode and persistence; run full regression, update manual checklist and produce candidate IPA via existing workflows.

Keep each checkpoint usable and committed/pushed on the assigned branch after relevant local checks and STATUS.md updates. Do not wait or repeatedly poll CI; follow AGENTS.md usage/checkpoint rules. If blocked by macOS availability, document what was not tested and let existing CI validate. Do not dispatch duplicate builds, weaken tests or merge main. Capture actual simulator screenshots when a simulator is available; otherwise label the reference as a mockup and request physical screenshots in the handoff.

## Acceptance and regression gate

- Compare actual landscape workbench against the reference: compact header, left rail, explorer, wide editor, integrated dock and status bar; no clutter or dead controls. Check portrait, narrow window, rotation and iPhone compact; no clipping, overlapping keyboard, inaccessible controls or unusable editor width.
- Switch each theme and restore it after relaunch; verify upgrade from Build 10 preserves settings, projects, bookmarks, unsaved recovery, tabs, Keychain connections and trust; ensure existing source files are unchanged by UI migration.
- Recheck Milestones 1–10 using disposable projects: offline file CRUD, autosave/manual Save/Discard/Cancel, undo/redo, IME/Unicode, search/replace, tabs/split, external files and recovery; offline Git commit/history/fetch preservation; GitHub actions; SSH/SFTP trust and transfer/cancel; batch sync and conflict/interruption safety; real remote Build/Test/Run/logs/artifact/error navigation; persistent jobs and LSP approval/diagnostics/reconnect; isolated local/forwarded preview.
- Verify panel switches preserve buffer selection, running terminal/build state and connection semantics; hide/show dock, resize, status changes, shortcuts and accessibility focus. Test native and sideload methods as applicable. Measure actual launch, typing/scrolling, memory and large project search where hardware is available; distinguish host from device measurements.
- Extend existing tests, do not delete persistence/security tests. Run relevant deterministic checks at each stage and required final full CI plus independent unsigned IPA workflow; separate local, simulator, CI and physical results. Record actual commit and workflow/artifact links when available and untested cases. Full physical regression follows redesign per owner decision. No automatic release or main merge; owner approves final acceptance.

See [release candidate checklist](ReleaseCandidate.md), [editor](Editor.md), [servers](Servers.md), [sync](Sync.md), and [remote builds](RemoteBuilds.md). AGENTS.md remains authoritative for all safety and delivery requirements.
