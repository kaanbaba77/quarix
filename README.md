<p align="center">
  <img src="docs/icon.png" width="128" alt="Quarry icon (light)">
  <img src="docs/icon-dark.png" width="128" alt="Quarry icon (dark)">
</p>

# Quarry

**Everything-style instant search and a Windows-style Explorer for the Mac, in one small native app.**

Spotlight is slow to find files and Finder still has no Cut, no Copy Path and no folder sizes. Quarry fixes both:
a ⌘Space search bar that answers in under a millisecond, and a file Explorer that works the way Windows users expect.
It's free, open source, a few megabytes, has no dependencies, and everything stays on your Mac.

![Search](docs/search.png)
![Explorer](docs/explorer.png)

- **Instant search** for files, folders, apps and System Settings, with filters (`ext:pdf`, `modified:week`, `size:>1gb`),
  typo tolerance and search *inside* files.
- **Explorer:** real Cut & Paste, Copy Path, tabs, a breadcrumb path bar, a preview pane, folder sizes, icon view with
  thumbnails, batch rename, and Replace / Keep Both / Skip when copying.
- **Windows tab:** every open window, most recent first.
- **Processes tab:** local servers with their ports (`localhost:3000`), apps and processes, with memory and CPU; stop any of them.
- **Clipboard history** (⌃⌘V) for text, images and files.

## Install

**Download:** get the latest `.dmg` from [Releases](../../releases), open it and drag Quarry to Applications.
Current builds are *previews*: they aren't notarized by Apple yet, so macOS asks you to confirm once. Open Quarry,
click **Done**, then go to **System Settings › Privacy & Security** and click **Open Anyway**.

**Build it yourself** (needs Xcode, macOS 14 or later):

```bash
git clone <this repository> && cd <folder>
./build.sh            # builds, installs to ~/Applications/Quarry.app, launches
```

It lives in the menu bar (⚡︎ icon). Turn on **Launch at Login** in that menu so it's always ready.
Quitting from the Dock or with ⌘Q only closes the Explorer windows; search keeps running.
To stop Quarry completely, use ⚡︎ menu › Quit Quarry (or ⌥⌘Q).

Maintainers: [RELEASING.md](RELEASING.md) covers building signed, notarized releases (`scripts/release.sh`).

## One-time setup

The **Setup** window (first launch, or ⚡︎ menu › Setup…) shows a live checklist with one button per step:

1. **Folder access:** add Quarry to **Full Disk Access**, or click Allow on the Desktop/Documents/Downloads prompts.
   The rest of the index works while those prompts are pending; protected folders join as soon as you allow them. Grants survive rebuilds.
2. **Free up ⌘Space:** turn off Spotlight's shortcut. Until then, **⌥Space** also works, and it drops away once ⌘Space is free.
3. **Launch at login.**

## Why it's fast

- **Own index, not Spotlight.** Folders are walked with `getattrlistbulk` (one syscall per few hundred entries) across all CPU cores.
  A full home scan takes ~0.1–0.8 s. Names live in one flat byte buffer, and each keystroke is a parallel `memmem`
  over that buffer: **under 1 ms for about 300k files**.
- **Live:** FSEvents updates the index as files change. A cache in `~/Library/Application Support/Quarry/index.bin` gives instant results at launch.
- **Explorer:** directory listings use the same syscall, icons are cached per file *type* (not per file), and sorting uses a byte-level natural sort.

## Search (⌘Space)

| Key | Action |
|---|---|
| ↩ | open (folders open in Explorer) |
| ⌘↩ / ⌥↩ | show in Explorer / show in Finder |
| ⌘C / ⌥⌘C | copy path / copy name |
| ⌘T | open Terminal at the item |
| ⇥ | browse into a folder; type `~/` or `/` to browse paths |
| ⌘1–9 | open the nth result |
| ⌘K / right-click | actions: Open With, Show in Explorer/Finder, Terminal, editor, Copy Path/Name/File, Quit app, Move to Trash, Properties |
| ⇧⌘C | copy the file itself (paste into Finder, Slack, mail…) |
| ⌘P | toggle the preview pane |
| math | `12*(3+4)/sqrt(16)` shows 21; ↩ copies the result |

The **preview pane** shows thumbnails (images, PDFs, video), the first lines of text and code files, item counts for folders and versions for apps.

**Filters** can be combined with each other and with text:

| Filter | Examples |
|---|---|
| `ext:` | `ext:pdf`, `ext:jpg,png` |
| `kind:` | `image` `video` `audio` `doc` `sheet` `slides` `code` `archive` `app` `folder` `file` |
| `in:` | `in:~/Desktop`, `in:Downloads`, `in:"Python Projects"` (any folder whose name contains it) |
| `modified:` | `today`, `yesterday`, `week`, `month`, `year`, `<3d`, `>6m`; also `after:2026-01-01`, `before:…` |
| `size:` | `size:>100mb`, `size:<10kb` |

For example, `invoice kind:doc modified:month` or `ext:zip size:>1gb`. With only filters, results come newest first.

**Typos are forgiven** when exact matches are scarce: `invioce`, `dissertattion`, `pythn`, and `chorme` (apps) still find what you meant.
Results found this way are marked **≈**.

**Search inside files:** start with a quote, `"quarterly revenue`, or use `content:word`, or pick the *Search inside files* row.
Text and code files are scanned directly (exact phrase, with the matching line shown and highlighted in the preview);
PDFs, Word, Pages and other documents come from Spotlight's content index. Filters still apply: `"TODO" kind:code in:~/Desktop`.
⌘K on a code hit offers **Open in VS Code at line N**.

**System Settings are searchable too:** `bluetooth`, `dark mode`, `full disk access`, `night shift`, `hot corners`, `text replacements`…
↩ opens System Settings right at that pane or section. The list (about 640 panes and sections) is read from System Settings' own
search index when Quarry starts, so it always matches your macOS version and language.

Commands: Clipboard History, Explorer, Reindex, Setup, Settings, Empty Trash, Lock Screen, Sleep, Quit.

Apps match fuzzily (`vsc` finds Visual Studio Code). Things you open often rank higher. Matching ignores case and accents (`muller` finds `Müller`, `resume` finds `Résumé`).

## Tabs: Search · Windows · Processes · Clipboard

The bottom-right of the search bar has four tabs. Click one, press ⌃⇥ / ⌃⇧⇥, or type its command (`switch window`, `processes`).
⌫ on an empty box goes back to Search.

**Windows** lists every open window, most recently used first. ↩ switches to it (the list starts on the second window, so ↩ flips
back like ⌘Tab); ⌘M minimizes, ⌘W closes, ⌘K offers hide/quit the app. Seeing each window by title needs Accessibility
(Setup step 3); without it, each app is one entry.

**Processes** shows what's running, tidy and live (refreshes every 2.5 s):

![Processes](docs/processes.png)

- **Servers:** anything listening on a port that you started from one of your folders, e.g. `localhost:3000`, with its project folder,
  command, memory and CPU, and whether it's reachable from your network. ↩ opens it in the browser, ⌘C copies the URL.
- **Apps:** with memory and CPU totalled over all their helper processes (the same memory figure as Activity Monitor). ↩ switches to the app.
- **Busiest processes:** your other processes, top 40 by CPU (type to search all of them; a port number like `8080` works).

⌘⌫ stops the selected server, app or process; ⌘K adds Force Stop, Open Terminal Here, Show Folder, Copy Command and Copy PID.
System services and the random high ports apps use internally (49152+) stay out of the Servers list.

Optional global shortcuts: set `windowsHotkey` / `processesHotkey` in Settings (e.g. `"ctrl+cmd+w"`).

## Clipboard history (⌃⌘V)

Everything you copy (text, images, files) is kept on this Mac (last 500 items, 100 images), searchable as you type.

| Key | Action |
|---|---|
| ↩ | paste into the app you were using |
| ⌥↩ | paste as plain text |
| ⌘↩ / ⌘C | copy only |
| ⇧⌘P | pin to the top |
| ⌘⌫ | delete the item |
| ⌘K | more: open link, show file, clear history |
| ⌫ on an empty box | back to normal search |

Pasting directly needs Accessibility permission (optional, Setup step 3); without it the item is copied and you press ⌘V.
Copies from password managers (anything marked concealed or transient) are never recorded, nor copies made in the apps listed in `clipboardIgnoreApps`.
Turn it off with `"clipboardHistory": false`, or change the shortcut with `clipboardHotkey`.

## Explorer (⌥⌘E)

Windows-style: **↩ opens**, **F2 renames** (selects the name without the extension), **Backspace goes up**, **real Cut/Paste** (⌘X then ⌘V moves),
**New › Text Document**, and tabs (⌘T).

- **Icon view with thumbnails** (⌘2, or the toolbar toggle; ⌘1 for the list): real previews of photos, videos, PDFs and documents.
  ⌘+ / ⌘−, ⌘-scroll or pinch resizes them. Folders that are mostly photos or videos open in icon view automatically,
  and each folder remembers the view you picked.
- **Batch rename:** select several items and press F2. Find & replace (with regular expressions and $1 groups), numbered patterns
  (`Holiday ###` gives Holiday 001, 002…; `{name}`, `{date}`, `{folder}`), text before/after, or a case change, with a live
  before → after preview that flags duplicates and existing names. Swaps are safe, nothing is ever overwritten, and ⌘Z undoes all of it.
- **Path bar:** a clickable breadcrumb. Click a folder to jump there; click the current folder (or ⌘L) to type a path, and Tab completes it.
- **Copy/move conflicts:** a Replace / Keep Both / Skip dialog, like Windows. Replaced files go to the Trash, so ⌘Z restores them.
- **Preview pane** (toolbar button or ⇧⌘P): a live, scrollable Quick Look preview of the selected document (PDF, Word, Pages,
  Excel, images, video, code) with details such as pages, author, dimensions, size and dates. Selecting several items shows their total.
- **Folder sizes** fill into the Size column in the background (View › Show Folder Sizes); sort by Size to find what's eating space.
- **Progress:** big copies to another drive show a progress bar with Cancel; cancelling removes the partial copy.
  Copies within the same drive are instant APFS clones.

Right-click gives **Copy Path**, Copy As (name / ~ path / shell-quoted / parent / file:// URL), Open With, Open in Terminal / VS Code,
Compress / Extract ZIP, Show Package Contents, Pin to Sidebar, and Properties (recursive folder size).

Other keys: ⌘F filters the current folder, and **↩ in the filter searches all subfolders instantly** via the index (filters like `ext:pdf` work there too).
Type `"some phrase` and press ↩ to find files *containing* it under the current folder, with a Match column showing the line. Space opens Quick Look,
⇧⌘. shows hidden files, ⌘Z undoes trash/rename/move/copy, and Shift+Delete deletes permanently (with confirmation). Drag and drop works with Finder and other apps.

## Settings

`~/Library/Application Support/Quarry/config.json` (menu › Edit Settings) reloads automatically:
hotkeys, index roots, exclusions (`node_modules`, `~/Library`, …), terminal app, folders-first, pinned folders,
icon size and automatic icon view, clipboard history (on/off, size, shortcut, ignored apps).

## Automation

`open "quarry://search?q=report"`, `quarry://open?path=~/Downloads`, `quarry://find?path=~/Desktop&q=swift`,
`quarry://reveal?path=~/Desktop/file.pdf`, `quarry://clipboard`, `quarry://windows`, `quarry://processes`.

## Privacy

Everything runs on your Mac: the file index, clipboard history and settings live in
`~/Library/Application Support/Quarry` and are never uploaded. There is no account, no analytics and no tracking.
The only network request is the optional daily update check against this repository's GitHub releases
(turn it off with `"checkForUpdates": false`). Copies from password managers are never added to the clipboard history.

## Support

Quarry is free. If it saves you time, you can support its development via the **Sponsor** button on this page
(or ⚡︎ menu › Support Quarry). Bug reports and ideas are welcome as GitHub issues.

## License

MIT, see [LICENSE](LICENSE).
