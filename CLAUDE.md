# PhotoDeFrigifier: notes for Claude

A SwiftUI macOS app (macOS 26, Swift 6.2 tools, SwiftPM only) for one-photo-at-a-time clean-up of Apple Photos. See README.md.

## Commands

- `make test`: QuickFixCore unit tests (Swift Testing). Run them after any change to Sources/QuickFixCore.
- `make package` / `make run`: build `.build/apps/PhotoDeFrigifier.app` (ad-hoc signed, release build by default) and open it.
- `make install`: the same, then replace `/Applications/PhotoDeFrigifier.app`. Only run it when asked.
- `open .build/apps/PhotoDeFrigifier.app --args --self-check`: read-only check against the real library. It writes `~/Library/Application Support/PhotoDeFrigifier/self-check.json` and quits. Use it to verify PhotoKit changes, since Claude's shell can't see the app's window.
- `open .build/apps/PhotoDeFrigifier.app --args --snapshot <folder>`: read-only. Draws the window, the album picker, Today's Summary and the Progress window into PNGs and quits. Add `--as-of 2026-12-05T18:00:00Z` to see the summary for an earlier day (the small Progress picture then shows that day as if pointed at), and `--appearance light` for the other appearance. The main-window and delete-review PNGs show the user's photos, so never publish them.

## Rules

- **The library is the user's real photo library.** Don't test change actions (rotate, date, favourite, album mirroring, delete, export) on it without the user's go-ahead. Read-only checks are fine.
- **Hidden photos are always excluded.** Every library or album fetch uses `PhotoLibrary.visibleOnly()`, and lists are filtered through `summaryByID`, which never contains hidden items.
- **Deletion goes only through `PhotoLibrary.delete`,** behind the delete review sheet and macOS's own confirmation. Never add a silent or bulk delete path.
- **Every change to a review record goes through `ReviewModel.changeRecord`,** or the same pattern: before/after for undo, `store.save()`, the model's `log(...)` (which also feeds the time tracking), album mirroring, and then `recordChanged(id, from:to:)` for one record or `recount()` after changing many. The header, sidebar and toolbar numbers are kept current by those two calls, not recounted on their own.
- **`store.save()` returns before the file is written.** A background queue writes the newest state; `store.flush()` waits for it (the app calls it on quit, tests call it before reading the file). Opening a store must write nothing, so read-only runs stay read-only.
- **The Archived keyword is written by `ReviewModel.tagger`** (a `KeywordQueue`), after the verdict is recorded. `store.pendingKeywords` lists what Photos hasn't confirmed, and `hideArchived` never hides a photo that is still listed.
- **Keep QuickFixCore free of PhotoKit** so it stays testable.
- **The review store format** is documented in `skills/photo-review-store/SKILL.md`. If you change `ReviewStoreData` or `AssetRecord`, update that file, keep decoding tolerant of missing fields, and bump `ReviewStoreData.currentVersion` for incompatible changes.
- **`COOKIE.secret`** in the repo root is the user's old Amazon session file. It is gitignored. Never read it.

## Skills

`skills/*` are the user's reusable Claude skills (migration learnings plus the review store). Edit them here; `make install-skills` symlinks them into `~/.claude/skills`.
