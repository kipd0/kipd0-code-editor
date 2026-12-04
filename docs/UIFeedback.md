# Build 11 — Owner UI feedback and fix backlog

Collect physical iPad feedback here before implementing the fixes together. Preserve the approved Graphite design and existing functionality. No implementation is requested until the owner finishes reporting and authorizes the fix pass. Keep IDs stable; mark fixed only after implementation and record verification separately.

## UI-001 — Inline Spotlight-style toolbar search

- Status: Open. Priority: Medium (interaction/usability).
- Current behavior (owner screenshots, 2026-12-04): tapping the main toolbar's “Search files or commands” field opens a large Quick Open sheet with a separate search field and file list. The original toolbar field cannot directly accept the query.
- Requested behavior: the toolbar search itself is editable; typing immediately displays matching project filenames in a compact list anchored below the field, similar to the iPad Spotlight interaction shown by the owner. No separate full-size search window or duplicate search field on regular-width iPad.
- Acceptance: focus the original field with one tap; type a partial filename and show live filtered matches including filename and relative path to distinguish duplicates; select a result to open the file via existing unsaved-change protection; close the list when a result is selected or dismissed (Escape/outside tap); preserve the workspace behind it. Reuse existing local quick-open search and limits, with no network dependency. Support touch and hardware keyboard selection, and adapt the same single-field experience to compact widths. Preserve existing separate project-content search and command palette capabilities; the toolbar label should accurately describe supported searches.
- Reference: owner supplied screenshots of current Quick Open sheet and native iPad Spotlight results. Screenshots remain in the conversation and are not uploaded to the repository.
