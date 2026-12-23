# Remvel

[![Build](https://github.com/mgh3326/remvel/actions/workflows/build.yml/badge.svg)](https://github.com/mgh3326/remvel/actions/workflows/build.yml)

A fast clipboard history manager for macOS that stays fast with a very large history.

Remvel (*rem*ember + *vel*ocity) keeps tens of thousands of clips and still opens, searches, and previews them instantly.
The UI is native AppKit. Storage and search are a Rust core (SQLite FTS5 + [nucleo](https://github.com/helix-editor/nucleo)) behind [UniFFI](https://github.com/mozilla/uniffi-rs).

> Status: early prototype. Expect breaking changes.

## Why

Clipboard managers usually slow down as history grows, because they load and prepare every item when the popup opens.
Remvel does the expensive work once, in the background, when you copy:

- The list reads only metadata, one page at a time.
- Search runs off the main thread: fuzzy over titles, substring over full text (CJK included).
- Previews read 64 KB at a time, and images are downsampled before decoding.

On 100,000 items, a list page takes 0.03 ms, fuzzy search about 19 ms, and full-text search about 20 ms (Apple M1 Pro, synthetic data). See [DESIGN.md](DESIGN.md).

macOS 26 added a clipboard history to Spotlight. Remvel is for when that is not enough: unlimited history, full-text search that finds Korean and other CJK text anywhere in a clip, and no telemetry. Everything stays in one local SQLite file.

## Install

Remvel runs on macOS 14 or later, on Apple silicon and Intel Macs.


Download `Remvel-<build>.zip` from the [latest release](https://github.com/mgh3326/remvel/releases/latest), unzip it, and move Remvel to Applications. Or, in Terminal:

```sh
curl -fsSL https://raw.githubusercontent.com/mgh3326/remvel/main/scripts/install-latest.sh | sh
```

Remvel is signed with its own certificate, not an Apple Developer ID, and is not notarized. When the app comes from a browser download, macOS blocks the first launch; open **System Settings → Privacy & Security** and click **Open Anyway**. The Terminal install does not hit this.

Remvel checks for updates every six hours and offers them from its menu bar menu, with the release notes. Settings → Updates → **Include nightly builds** also offers every build of `main`.
An update is installed only if it is signed with the same certificate as the running copy, so macOS keeps the Accessibility permission across updates.

## Use

Press **⇧⌘C** (changeable in Settings) to open the history.

| Key | Action |
|---|---|
| ⏎ | Paste the selected item |
| ⇧⏎ | Paste as plain text |
| ⌥⏎ | Copy only, without pasting |
| ⌘1–⌘9 | Paste the item with that number |
| ⌘-click, then ⏎ | Paste several items in the order you picked them |
| ⌥P | Pin or unpin: pinned items stay on top and are never trimmed |
| ⌥⌫ | Delete the selected item |
| ⌘N | New note |
| ⌘E | Edit the selected note, or the selected copy's text as a new note |
| ⌘K | Actions for the selected item, including pasting it changed (case, JSON, URL, Base64, lines) |
| ⌘Y | List only → list and preview → large preview. Settings → Open with picks the starting size |
| → | Show the preview (at the end of the search text) |
| Esc | Clear the queue, then the search, then close |
| ⌥⌘S | Show the sidebar: browse by kind and source app |
| ⌘, | Settings |

Filter with the filter button next to the search field, or type `#note` `#link` `#image` `#file` `#color` `#text` `#rich` along with search text. `@` and the start of an app's name filters by source app: `@safari #link github`.

Notes take the place of a scratch note in another app: ⌘E opens a copy in a small editor to fix it up, ⌘N (or New Note in the menu bar) starts an empty one. A note saves as you type, is searched and pasted like any copy, and is never trimmed; ⌘⏎ in the editor pastes it into the app you were in. A note left empty is deleted.

A copied path to a file on this Mac (`~/work/inbox/brief.md`, or `cat /Users/…/brief.md` from a terminal) previews as the file itself, as it is now, so there is no need to `cat` it; ⌘K pastes its contents, opens it or shows it in Finder. For longer text, ⌘K lists the files it names and shows the one you pick in the preview.

Search also finds words inside copied images: Remvel reads them on your Mac with Apple's Vision framework, in a separate short-lived process so the app itself stays small. ⇧⏎ on an image pastes its text.

The Shortcuts app lists Remvel's actions (search, recent items, get text, copy, open), which Spotlight and Siri can run too.

### Search browser tabs

⌃⌥B opens every tab of every open browser in one list: Safari and the Chromium family (Edge, Chrome, Whale, Arc, Brave, Aside…). The tab you looked at last comes first, as Remvel saw it while you used the browser, and tabs of the same address in one browser share a row (×3): ⏎ goes to the one a window shows, ⌥⏎ lists each to pick from, and ⌥⌫ closes the copies. Type to filter by title or address, `@whale` to keep one browser, and ⏎ goes to the tab, bringing its window forward on its desktop. ⌘⏎ lists the other open browsers under any row to open its page in one instead. ⌥⌫ closes the selected tab where it is, and ⌘Y (or →) shows its page beside the list, as the clipboard popup previews a link. ⇥ switches between the tab list and the clipboard popup, keeping what you typed.

Closed tabs stay findable. Remvel reads a browser's tabs when you use it: two seconds after its window title settles (another tab, a new page, a closed tab) and when you switch away, at most every ten seconds, and never while it sits unused. So a tab that was open and is gone shows below the open ones as "closed 2 hr. ago"; ⏎ opens it again in the same browser, ⌥⌫ forgets it. Remvel also keeps the text of the page you were reading when you left, so a search finds an open or closed tab by what it said, and the preview shows that text: Safari gives it as is, Chromium browsers once View › Developer › Allow JavaScript from Apple Events is on. While you search, pages from the browsers' own history follow, copied into Remvel so they outlive the browser's 90 days (a year, 100,000 pages at most): Edge, Chrome, Whale, Aside, Arc, Brave and Vivaldi as they are, Safari once Remvel has Full Disk Access (Settings › Browser tabs shows the way). All of this can be turned off under Settings › Browser tabs; everything stays on this Mac.

Tabs are read through AppleScript when the list opens, about half a second for a few hundred tabs. The first time, macOS asks once per browser whether Remvel may control it; until you allow it, the list shows a row that asks. Firefox has no AppleScript, so its tabs are not listed.

### Look over changes

⌃⌥P lists what landed in your GitHub repositories in the last seven days, pull requests and direct pushes alike, and the pull requests open there. "Worth a look" comes first: changes to files or with a description you chose to have pointed out, failed checks, a submodule that went back to an earlier commit, and more than 1,000 changed lines by someone else. Other people's work follows by author; your own, automations' and what you have seen are folded until ⏎ opens them. Beside the list are the description, what reviewers said, the files, and for a moved submodule the commits behind it. Type to search by title, author, repository, number or file.

⏎ opens a pull request in [tuicr](https://tuicr.dev) (`brew install tuicr`), in cmux when you have it and your usual terminal otherwise; without tuicr, and for direct pushes, on GitHub. ⌘⏎ always opens GitHub. ⌥⌫ marks a change, or a whole group, as seen; a pull request with new commits comes back.

Add the folders your checkouts are in under Settings › Changes. Remvel follows the repositories in them that you can push to, reading GitHub through the [`gh`](https://cli.github.com) command and every account signed in there when you open the list. It never fetches into a checkout or changes anything on GitHub, and what it reads stays on this Mac.

### Send windows to other desktops and displays

Settings → Windows turns on shortcuts for what macOS tiling (Window → Move & Resize) does not do:

| Key | Action |
|---|---|
| ⌃⌥⇧← / → | Send the focused window to the previous or next desktop |
| ⌃⌥⇧1–9 | Send it to that desktop |
| ⌃⌥⌘← / → | Send it to the display on the left or right, keeping its place: a left half stays a left half |

Moving between desktops uses a private macOS interface (the one Loop uses), so a future macOS may break it; Remvel beeps when a window did not move. Desktops of full-screen apps can't take other windows.

### Copy from an ssh session

`scripts/rcopy` copies from a remote shell to the clipboard of the Mac you are on, so it lands in Remvel too. It uses the OSC 52 terminal sequence, which Ghostty, cmux, iTerm2, kitty and WezTerm support (Terminal.app does not). Put it on the remote host:

```sh
ssh host 'mkdir -p ~/.local/bin && cat > ~/.local/bin/rcopy && chmod +x ~/.local/bin/rcopy' < scripts/rcopy
```

Then, on that host: `git diff | rcopy`, `rcopy ~/.ssh/config`, or `rcopy -t` to test. Inside tmux, also set `set -g allow-passthrough on`.

Pasting needs Accessibility permission; Remvel asks on first launch. Without it, Remvel only copies the item.

The menu bar menu can pause recording. Settings has the shortcut, popup position, history limit, Show in Dock, launch at login, updates, ignored apps, and whether to record copies from other devices (Universal Clipboard). Passwords that apps mark as concealed are never recorded.

## Build

Requirements: macOS 14+, Xcode, Rust (stable), [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
make run     # build core + app and launch
make test    # core tests
```

## Releasing

Add a section for the version to [CHANGELOG.md](CHANGELOG.md), then push a tag:

```sh
git tag v0.3.0 && git push origin v0.3.0
```

CI builds and signs it and publishes a GitHub release whose notes are that CHANGELOG section. Every push to `main` also updates the [`nightly`](https://github.com/mgh3326/remvel/releases/tag/nightly) prerelease.
Local builds (`make run`) are build 0 and never update themselves.

## Layout

```
core/   Rust: storage, ingest, search, preview (UniFFI)
app/    Swift/AppKit menu bar app (XcodeGen project.yml)
docs/   references and notes
```

## License

Remvel is licensed under the [GNU General Public License v3.0](LICENSE).

The name "Remvel" and its icon are not covered by the license. Forks must use a different name and icon.

Contributions require agreeing that the maintainer may also distribute them under other terms (for example, through the Mac App Store). This will be formalized as a CLA before the first outside contribution is merged.
