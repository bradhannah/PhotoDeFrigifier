# PhotoDeFrigifier: notes for Claude

A SwiftUI macOS app (macOS 26, Swift 6.2 tools, SwiftPM only) for one-photo-at-a-time clean-up of Apple Photos. See README.md.

## Commands

- `make test`: QuickFixCore unit tests (Swift Testing). Run them after any change to Sources/QuickFixCore.
- `make package` / `make run`: build `.build/apps/PhotoDeFrigifier.app` (ad-hoc signed, release build by default) and open it.
- `make install`: the same, then replace `/Applications/PhotoDeFrigifier.app`. Only run it when asked.
- `open .build/apps/PhotoDeFrigifier.app --args --self-check`: read-only check against the real library. It writes `~/Library/Application Support/PhotoDeFrigifier/self-check.json` and quits. Use it to verify PhotoKit changes, since Claude's shell can't see the app's window.
- `open .build/apps/PhotoDeFrigifier.app --args --snapshot <folder>`: read-only. Draws the app into PNGs and quits: the window at three sizes with the album picker and the delete review as they open over it, and `review.png`, `summary.png`, `progress.png` and `progress-720x700.png` (the review screen, Today's Summary and the Progress page on their own, off screen at twice the size). Options:
  - `--as-of 2026-12-05T18:00:00Z`: treat that as today (the small Progress picture then shows that day as if pointed at).
  - `--appearance light` for the other appearance.
  - `--album "<title>"`: work through that album and name no other album on the review screen. `--photo <file name or number>` picks the photo `review.png` shows, and `--contact-sheet yes` also draws the album as numbered grids to choose from.
- `make screenshots ALBUM="<title>" PHOTO=<file name>`: redraws the README pictures in `docs/` with those options.
- `make release-macos`: zips the signed app into `dist/` with its checksum, as a GitHub release carries it. `make cask-pin` copies a published release's version and checksum into `Casks/photodefrigifier.rb`. The steps of a release are in `HOMEBREW.md`.
- **GitHub builds with its own Xcode, which can be older than this Mac's** (Xcode 26.6 with Swift 6.3 in December 2026, against Xcode 27 with Swift 6.4 here). Code that compiles here can fail there, usually on an expression its type-checker gives up on. `make check` passing here doesn't settle it: the pull request's `build-and-release-macos` check does.
- **Each new build stops at macOS's Photos prompt.** The app is ad-hoc signed, so a rebuilt app is a stranger to macOS, and its first launch waits until the user clicks Allow. A `--self-check` or `--snapshot` run that writes nothing and doesn't quit is waiting on that: tell the user, don't start another. The app must not be running twice.
- **macOS keeps Photos access for one build at a time.** Allowing a local build takes access away from the Homebrew copy in `/Applications` (installed if `brew list --cask photodefrigifier` shows it), which then asks again on its next launch, and the other way round. When the checked-out code is what the installed version was built from, run `--self-check` and `--snapshot` from `/Applications/PhotoDeFrigifier.app` instead: that asks for nothing.

## Rules

- **The library is the user's real photo library.** Don't test change actions (rotate, date, favourite, album mirroring, delete, export) on it without the user's go-ahead. Read-only checks are fine.
- **Hidden photos are always excluded.** Every library or album fetch uses `PhotoLibrary.visibleOnly()`, and lists are filtered through `summaryByID`, which never contains hidden items.
- **Deletion goes only through `PhotoLibrary.delete`,** behind the delete review sheet and macOS's own confirmation. Never add a silent or bulk delete path.
- **Every change to a review record goes through `ReviewModel.changeRecord`,** or the same pattern: before/after for undo, `store.save()`, the model's `log(...)` (which also feeds the time tracking), album mirroring, and then `recordChanged(id, from:to:)` for one record or `recount()` after changing many. The header, sidebar and toolbar numbers are kept current by those two calls, not recounted on their own.
- **`store.save()` returns before the file is written.** A background queue writes the newest state; `store.flush()` waits for it (the app calls it on quit, tests call it before reading the file). Opening a store must write nothing, so read-only runs stay read-only.
- **The Archived keyword is written by `ReviewModel.tagger`** (a `KeywordQueue`), after the verdict is recorded. `store.pendingKeywords` lists what Photos hasn't confirmed, and `hideArchived` never hides a photo that is still listed.
- **Keep QuickFixCore free of PhotoKit** so it stays testable.
- **The review store format** is documented in `skills/photo-review-store/SKILL.md`. If you change `ReviewStoreData` or `AssetRecord`, update that file, keep decoding tolerant of missing fields, and bump `ReviewStoreData.currentVersion` for incompatible changes.
- **Pictures of the app show the user's photos and numbers.** The repo is public, so nothing drawn from the library goes into it unseen. The window pictures, the album picker, the delete review and the contact sheets are never published. A `review.png` is only for the README when it was drawn with `--album` and `--photo` from an album the user named for that (their game development or city photos, never a photo of a person), and you have looked at it. The user decides what's committed.
- **A published release is never replaced.** Don't move a tag, and don't publish different files for a version that is already out: release a new patch version instead. Pushing a `v*` tag publishes a release, so only do it when asked.
- **The cask's `zap` must not list the review store** (`~/Library/Application Support/PhotoDeFrigifier`).
- **Testing the cask with Homebrew changes the user's Homebrew.** Use a throwaway local tap and `--appdir` pointing at a scratch folder, never `/Applications`. Set `HOMEBREW_NO_AUTO_UPDATE=1` and `HOMEBREW_NO_AUTOREMOVE=1` first: without the second, `brew uninstall` also removes any formulae Homebrew considers unneeded. Never run `--zap` in a test, since it would trash the real app's preferences. Afterwards remove the tap, its trust entries and the cached download.
- **`COOKIE.secret`** in the repo root is the user's old Amazon session file. It is gitignored. Never read it.

## Skills

`skills/*` are the user's reusable Claude skills (migration learnings plus the review store). Edit them here; `make install-skills` symlinks them into `~/.claude/skills`.
