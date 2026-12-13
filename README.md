# PhotoDeFrigifier

A Mac app for quick, repeatable clean-up of an Apple Photos library. It shows one photo at a time with one-key fixes, so a session can be 5 photos or 500. Everything it learns goes into a JSON store, so later passes (and scripts, and Claude) can build on it.

![The review screen: one photo with its health checks and recent albums beside it, and the keys to fix, mark and finish it along the bottom](docs/review.jpg)

<p>
  <img src="docs/summary.png" width="52%" alt="Today's Summary: the day's count and pace, what was kept, archived and marked to delete, how far the library has moved, and what is still waiting in Photos">
  <img src="docs/progress.png" width="45%" alt="The Progress window: the share of photos reviewed, what was decided, a column of photos reviewed for each day, and the same days as a table">
</p>

*The review screen, then Today's Summary and the Progress window.*

> Earlier versions of this repo were a multi-provider reconciliation catalog. That code was retired in favour of this app; it's still in the git history before the `photo-quick-fix` branch.

## What it does

- **Sidebar**
  - **All Photos.**
  - **Needs a Look:** not reviewed yet, Undated (1900), screenshots, short videos, low resolution, no location.
  - **Marked:** Look at Later, To Delete, Blurry, To Records.
  - **Every album and folder** in your library. Pick one to work through just that album.
- **Fix:**
  - **Rotate** (E / R) as a normal Photos edit, so "Revert to Original" still works.
  - **Favourite** (F).
  - **Set the date** (T), either exact or "year / month only" with the date-approximate convention.
- **Mark:**
  - **To Delete** (D).
  - **Blurry** (B).
  - **To Records** (P): saves the original to your records folder (Google Drive › Personal Records is found automatically). Once saved, it's marked To Delete.
- **Done with this photo:**
  - **Good Enough** (1).
  - **Look at Later** (2).
  - **Everything is in Order!** (3). New passes leave these out by default.
  - **Archive** (A): important to keep, but not to see every day. The app records it and moves on at once, then adds the keyword **Archived** in Photos in the background and checks Photos reports it. The keyword is the lasting label: it shows in Photos' Info panel and search, and travels with exports.
    - **If Photos can't be reached,** a strip at the top says how many archived photos are still untagged, with a button to show the photo and **Try Again**. The app remembers them between launches, and catches up by itself the next time a keyword goes through.
    - **Hiding is batched.** macOS asks for confirmation every time an app hides photos, so archived photos stay visible until you click **Hide Archived (N)** in the toolbar (or ⇧⌘H). That hides them all with one confirmation. A photo is only hidden once it has the keyword.
    - **Undo (U)** removes the keyword, and unhides the photo if it was already hidden. Unhiding can fail if Photos keeps the Hidden album locked to other apps; then unhide it in Photos › Hidden.
    - The first use asks for permission to control Photos.
- **Move around:** → or Space skips, ← goes back, U or ⌘Z undoes the last action.
- **Passes:** each album or queue remembers where you left off, in a stable shuffled (or date) order. When you've seen everything, start another pass.
- **Keeping count:**
  - **Today's tally** sits in the header: kept, archived, to delete and photos a minute. Each photo counts once, under where it stands now, so an undo takes it back out.
  - **Today's Summary** (click the tally, or ⇧⌘S): the day's count and pace, how far the library moved, and what's still waiting in Photos. **Copy Summary** puts it on the clipboard as text.
  - **Progress** (toolbar, or ⇧⌘P) is its own window: the share of your photos reviewed, what you decided, a column per day (point at one for its numbers) and the same days as a table, with an estimate of the time left at your pace. A photo keeps counting as reviewed after you delete or hide it, so tidying up never takes the percentage down.
- **Deleting** only happens in **Review Deletions**: untick anything to keep, then confirm. macOS asks too, and Photos keeps deleted items in Recently Deleted for 30 days.
- **Health panel** (top right of the photo, H to hide or show): coloured rows for what the app can measure about the photo.
  - **Date:** red for no date (1900), yellow when approximate (redated by year or month, or the "Date approximate" keyword).
  - **Location:** grey for screenshots.
  - **Size:** red under 1 MP, yellow under 2 MP.
  - **Sharpness:** red if marked Blurry, green once you've reviewed it without marking it, yellow before that.
  - **Album:** red in none, yellow only in import or Quick Fix albums.

  Hidden, it shrinks to a slim colour strip. Click the Date row to set the date. Keywords are read from Photos a moment after a photo appears, and also show in the info panel.
- **Albums** (L, or the Album tile).
  - **Recent albums** sit under the health panel, newest first. **⌥1–⌥5** add the photo to one of them; press again to take it back out. ⌘Z undoes.
  - **L** opens the picker, which has the search box ready and lists:
    - **Recent**, with ⌘1–⌘5;
    - **Same day as this photo**: albums that already hold photos from that day;
    - **all albums A–Z**;
    - **New album…** (⌘N), which starts in the folder of your most recent album.
  - In the picker, ⏎ adds or removes, and ⌘⏎ adds and moves to the next photo.
  - Recent albums are the ones you've used in this app. Until you've used a few, they're filled from the albums of photos you reviewed recently.
  - The Quick Fix marker albums are never offered.
- **Right-click the photo** for:
  - **Copy Photo** (also ⌘C): the full-size current version goes on the clipboard. For a video, the file goes on instead, ready to paste into Finder, Messages or Mail.
  - **Copy File Name**.
  - **Show in Photos**, which brings Photos forward on that item.
  - **Add to Album…**, **Set Date…** and **Favourite**.
- **Hidden photos are left out everywhere:** in queues, albums, counts, and the delete and records reviews. A photo you hide in Photos disappears from the app.
- **Albums in Photos:** markers are mirrored into a **Quick Fix** folder in Photos, so they show on your iPhone too. You can turn this off.

The review store is `~/Library/Application Support/PhotoDeFrigifier/review-store.json`, with `actions.jsonl` as an append-only history. Each launch that changes something first copies the store into a `backups` folder beside it (named for when that state was saved; the newest 20 are kept). The format is in [skills/photo-review-store/SKILL.md](skills/photo-review-store/SKILL.md).

## Install with Homebrew

```sh
brew tap bradhannah/photodefrigifier https://github.com/bradhannah/PhotoDeFrigifier
brew install --cask bradhannah/photodefrigifier/photodefrigifier
```

- **Requirements:** macOS 26 on Apple silicon.
- **Not notarised:** the app is signed ad hoc, so the cask takes macOS's quarantine flag off it to let it open.
- **Upgrades:** `brew upgrade --cask photodefrigifier`. macOS asks for Photos access again after each one.
- **Your review store is kept** when you upgrade or uninstall, even with `--zap`.

[HOMEBREW.md](HOMEBREW.md) has the details, and how a release is made.

## Build and run

```sh
make run      # build, package .build/apps/PhotoDeFrigifier.app and open it
make install  # the same, then copy the app into /Applications
make test     # unit tests (QuickFixCore)
make check    # plist, tests, build
```

The app is built with optimisations by default. `make run CONFIGURATION=debug` gives a faster compile.

- **Requirements:** macOS 26 and Xcode 26 (Swift 6.2+). No third-party dependencies.
- **Photos access:** the first launch asks for it.
- **Signing:** the app is ad-hoc signed, so macOS may ask for Photos access again after a rebuild. Set `SIGN_IDENTITY="Apple Development: …"` to sign with your own certificate and keep the permission.

**Diagnostics** (read-only): this writes counts and timings to `self-check.json` and quits.

```sh
open .build/apps/PhotoDeFrigifier.app --args --self-check
```

`--args --snapshot <folder>` (also read-only) draws the app into PNG files in that folder, and quits:

- **The window** at three sizes, with the album picker and the delete review as they open over it. These show whichever photo is up.
- **The review screen, Today's Summary and the Progress page** on their own (`review.png`, `summary.png`, `progress.png`), drawn off screen at twice the size, so they're sharp on any display.

Options:

- `--album "<title>"` works through that album and names no other album on the review screen. `--photo <file name or number>` picks the photo it shows, and `--contact-sheet yes` also draws the album as numbered grids to choose from.
- `--appearance light` or `dark` chooses the appearance.
- `--as-of 2026-12-05T18:00:00Z` shows the tally and summary for an earlier day.

The pictures at the top of this page were made that way. `make screenshots ALBUM="<title>" PHOTO=<file name>` redraws them into `docs/`.

## Layout

| Path | What |
|---|---|
| `Sources/QuickFixCore` | Models, review store, queue ordering and counts, progress stats, the background keyword queue, date rules. No PhotoKit, fully unit-tested. |
| `Sources/PhotoDeFrigifierApp` | SwiftUI app: `PhotoLibrary` (all PhotoKit access), `ReviewModel` (actions, undo, keys), views and sheets. |
| `Tests/QuickFixCoreTests` | Swift Testing suite. |
| `docs/` | The pictures at the top of this page. |
| `Casks/`, `HOMEBREW.md` | The Homebrew cask, and how a release is made. |
| `skills/` | Reusable Claude skills from the Amazon → Apple Photos migration (below). |

## Claude skills

The `skills/` folder holds what we learned moving an Amazon Photos library into Apple Photos, written as Claude skills:

| Skill | Covers |
|---|---|
| `photo-library-migration` | The end-to-end playbook and safety rules. |
| `amazon-photos-export` | Amazon Photos' private web API: inventory, People, download, completeness proof. |
| `photo-duplicate-finding` | Exact, same-moment, fingerprint and perceptual-hash matching, keeper rules, review tools. |
| `photo-date-repair` | Trustworthy dates, camera clocks, video UTC quirks, placeholder conventions. |
| `apple-photos-automation` | osxphotos, photoscript, PhotoKit, permissions, import recipe. |
| `photo-review-store` | Reading and acting on this app's review store. |

`make install-skills` links them into `~/.claude/skills` so every Claude Code session can use them. `make uninstall-skills` removes the links.
