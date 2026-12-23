# Changelog

Each version's section becomes its GitHub release notes and is shown in Remvel's update prompt.

## 0.4.0

- Changes (⌃⌥P): what landed in your GitHub repositories in the last seven days, and what is open there, in one list. Changes worth a look come first (files or labels you chose, failed checks, a submodule that went back, large changes by others), then other people's work by author. Yours, automations' and what you have seen are folded. A moved submodule shows the commits it stands for. ⏎ opens a pull request in [tuicr](https://tuicr.dev), ⌘⏎ on GitHub, ⌥⌫ marks it seen. Choose the folders to follow in Settings › Changes; it needs the `gh` command.
- Fixed: updating could fail with "The download is not a Remvel build" when a newer nightly had replaced the one Remvel found earlier. The update menu now checks GitHub again before installing.
- Fixed: Remvel could use a full CPU core in the background, reloading image thumbnails in a loop while macOS was short of memory.
- Settings → Launch at login says when macOS is waiting for you to allow Remvel in Login Items, with a button to open them.
- A copied path to a file on this Mac (or `cat <path>` copied from a terminal) previews as that file, read when you look, instead of the bare path. Text files show their text, also ones Quick Look has no type for (`.env`, `Makefile`, logs). ⇧⌘C copies the file's text to the clipboard, like `pbcopy < file`, with or without the preview open; ⌘K pastes its contents, opens it or shows it in Finder. ⌘K on longer text lists the files it names and previews the one you pick.
- Notes: ⌘E in the popup opens the selected copy's text in a small editor, ⌘N (or New Note in the menu bar) an empty one. Notes save as you type, show with a note icon, are found by search and `#note`, paste like copies and are never trimmed. ⌘⏎ in the editor pastes the note into the app you were in; a note left empty is deleted.
- Settings → Windows: ⌃⌥⇧←/→ and ⌃⌥⇧1–9 send the focused window to another desktop, ⌃⌥⌘←/→ to another display, keeping its place on the screen. Off by default.
- An image's preview shows the text read from it below the picture, selectable and scrolling. Words of the search are marked in it.
- A link whose page shows no picture (a sign-in wall, a bot check, a private link) shows its full address large under the card, host in bold.
- Link rows drop `https://` and `www.` and cut the middle of a long address, so links to one site show where they differ.
- ⌃⌥B searches the open tabs of Safari and every Chromium browser (Edge, Chrome, Whale, Arc…) and goes to the one you pick (⏎), closes it (⌥⌫) or previews its page (⌘Y). ⇥ switches between it and the clipboard popup.
- ⌘⏎ on any row of the tab list lists the other running browsers under it, to open that page in one (a Safari history page in Edge, say).
- Typing an address in the tab list (naver.com) puts the tab showing exactly that page first, or offers to open it in the browser you came from.
- The tab list sets closed tabs and history apart under their own headings, shows how long ago in a column, marks the search words, folds history pages that differ only in their query (×3) and puts sign-in pages last.
- Tab memory reads a browser only while you use it (background tabs that retitle themselves no longer wake it), skips writing an unchanged list, and keeps a page's text once; link previews load once the selection rests. Logs go to the macOS log under the subsystem io.github.remvel, with addresses and text left out.
- The tab list puts the tab you looked at last first, and folds tabs of one address in one browser into a row: ⌥⏎ picks which one to go to, ⌥⌫ closes the copies.
- Searching tabs also finds pages from the browsers' history, kept in Remvel for a year: Chromium browsers as they are, Safari with Full Disk Access.
- Closed browser tabs stay searchable in the tab list, by title, address, or the text of the page, and ⏎ opens one again. Remvel reads a browser's tabs as you use it, when its window title changes or you leave it; open tabs are found by their page text too, and ⌘A and ⌥⌫ work with Korean input (⌥⌫ also deletes clipboard items again while typing Korean).
- Image rows show a thumbnail and the first words found in the image, so screenshots of one size tell apart.
- ⌘K opens the selected item's actions in a list inside the popup (type to filter, ↑↓, ⏎, Esc): paste, copy, pin, delete, and paste it changed — UPPERCASE, lowercase, Title Case, camelCase, snake_case, kebab-case, trimmed, joined, sorted or de-duplicated lines, formatted or minified JSON, URL and Base64 encoded or decoded. Right-click a row opens the same list.
- Links show the page's title, site and image. The page is loaded only when you select the link, never for links that look like sign-in, reset or token links, and Settings → Privacy turns it off.
- The popup opens small, as a list (520 × 480), so it covers less of the screen. ⌘Y adds the preview, then shows it across the popup, then goes back to the list; → at the end of the search text also shows the preview. Settings → Open with: list only, list and preview, or as you last left it. Link pages are not loaded while the preview is hidden.
- Deleted rows fade out.
- A copy of several files shows every file as a tile and is titled "3 files: …". Click a tile, or pick it under ⌘K → Paste One File, to paste that file alone. Files that were moved or deleted are greyed out.
- Runs on Intel Macs too (universal build).
- `@safari` and the like in the search field filter by source app.
- The sidebar (⌥⌘S) lists every app you copied from, not just the top 12.
- Settings → Privacy can hide the popup from screen sharing, recordings and screenshots.
- Pin items with ⌥P: pinned items stay at the top of the history and are never trimmed.
- Delete an item with ⌥⌫.
- Text in copied images is recognized on your Mac (Apple Vision), so searches find the words in screenshots. ⇧⏎ on an image pastes its text. Settings → Search turns this off.
- Two-letter searches, like most Korean words, also find text in images.
- ⌘K, ⌘Y, ⌘A, ⌘C and the other shortcuts work while typing Korean or another non-Latin script.
- Shortcuts, Spotlight and Siri actions: Search Clipboard History, Get Recent Clipboard Items, Get Text of Clipboard Item, Copy Clipboard Item, Open Remvel.
- ⌘A, ⌘C, ⌘X, ⌘V and ⌘Z work in the search field. ⌘C with nothing selected there copies the selected item.
- The popup and Shortcuts show search results in the same order.
- Kinds and apps with the same number of items keep one order in the sidebar and filter menu.
- Filtered lists (a kind, an app, or a `#tag` with no search text) show pinned items first, like the full history. Search results rank by match and ignore pins; pinned items keep their badge.
- Items copied or pasted at the same moment keep one order in the list, filters, search, and after relaunch.

## 0.3.0

- The default shortcut is now ⇧⌘C, as in Maccy. Remvel warns when another app already holds the shortcut.
- Redesigned popup with a fixed size (960 × 600): a counted history list, a preview card with the app, first and last copy time, counts, and copy count pinned below it, and a footer that shows what ⏎ does right now.
- A large image no longer makes the popup grow.
- Filter by kind or source app from the filter button, with removable chips.
- Sidebar (⌥⌘S or the sidebar button) to browse by kind and app with counts.
- Colours (#hex, rgb(), hsl()) are a kind of their own, with a swatch.
- Images are titled with their size.
- The ⌘-click queue keeps its order while you search or filter; Esc clears it first.
- ⏎ while composing Korean (or any input method) finishes the character instead of pasting.

## 0.2.0

- Settings window: shortcut, popup position, history limit, launch at login, Show in Dock, ignored apps.
- Paste as plain text (⇧⏎), copy only (⌥⏎), quick paste (⌘1–9), and pasting several items in order (⌘-click, then ⏎).
- Filter by kind with `#link`, `#image`, `#file`, `#text`, `#rich`.
- Copied files keep every path and show a Quick Look thumbnail and preview.
- Rows show the source app's icon; the preview shows character, line, and file counts.
- Pause recording; skip ignored apps and, optionally, Universal Clipboard copies.
- Polling speeds up after a copy and slows down when idle.
- New app and menu bar icons.
- Updates from GitHub Releases, with an option to include nightly builds.

## 0.1.0

- First prototype: Rust core with SQLite full-text and fuzzy search, AppKit popup with paged list and chunked preview.
