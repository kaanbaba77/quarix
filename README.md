<p align="center">
  <img src="docs/icon.png" width="128" alt="Quarix icon (light)">
  <img src="docs/icon-dark.png" width="128" alt="Quarix icon (dark)">
</p>

# Quarix

**Instant file search and a Windows-style file Explorer for the Mac, in one small native app.**

Spotlight can be slow to find files, and Finder hides the things Windows users rely on: there's no real Cut,
Copy Path is tucked behind the ⌥ key, and folder sizes are off by default. Quarix gives you a ⌘Space search bar that
answers in under a millisecond (like *Everything* on Windows) and an Explorer that works the way Windows users expect.
It's free, open source, a few megabytes, and everything stays on your Mac.

![Search](docs/search.png)
![Explorer](docs/explorer.png)

## Quick start

| Shortcut | Opens |
|---|---|
| **⌘Space** | Search: files, folders, apps, System Settings, calculator |
| **⌥⌘E** | Explorer, the file manager |
| **⌃⌘V** | Clipboard history |

Quarix lives in the menu bar (the ⚡︎ icon). Everything else is in that menu: Setup, Settings, Launch at Login, Quit.

## What it does

- **Instant search** for files, folders, apps and System Settings, with filters (`ext:pdf`, `modified:week`, `size:>1gb`),
  typo tolerance and search *inside* files.
- **Explorer:** real Cut & Paste, Copy Path, tabs, a clickable path bar, a preview pane, folder sizes, icon view with
  thumbnails, batch rename, and Replace / Keep Both / Skip when copying.
- **Windows tab:** every open window, most recent first.
- **Processes tab:** local servers with their ports (`localhost:3000`), apps and processes, with memory and CPU; stop any of them.
- **Clipboard history** for text, images and files.

## Install

**Download** the latest `.dmg` from [Releases](https://github.com/kaanbaba77/quarix/releases), open it and drag
Quarix to Applications. Current builds are *previews*: they aren't notarized by Apple yet, so macOS asks you to
confirm once:

1. Open Quarix. macOS says it can't check it for malware; close that message.
2. Open **System Settings › Privacy & Security**, scroll down and click **Open Anyway** next to Quarix.

**Or build it yourself** (needs macOS 14 or later and Xcode 26 or later):

```bash
git clone https://github.com/kaanbaba77/quarix && cd quarix
./build.sh            # builds, installs to ~/Applications/Quarix.app and launches it
```

Quitting from the Dock or with ⌘Q only closes the Explorer windows; search keeps running.
To stop Quarix completely, use ⚡︎ menu › Quit Quarix.

## One-time setup

The **Setup** window opens on first launch (later: ⚡︎ menu › Setup…). It's a live checklist with one button per step:

1. **Let Quarix see your files:** add Quarix to **Full Disk Access**, or click Allow on the Desktop / Documents /
   Downloads prompts. Search works while those prompts are pending; protected folders join as soon as you allow them.
2. **Use ⌘Space for Quarix:** turn off Spotlight's shortcut. Until you do, **⌥Space** opens Quarix instead.
3. **Paste from clipboard history** (optional): allow Quarix under **Accessibility**, so picking a clipboard item pastes
   it straight into your app. The same permission shows window titles in the Windows tab.

Below the steps, tick **Start Quarix automatically when you log in**.

Preview builds aren't signed by Apple, so after each update macOS asks for Full Disk Access again.
Builds you make yourself with `./build.sh` keep their permissions.

## Search (⌘Space)

| Key | Action |
|---|---|
| ↩ | open (folders open in the Explorer) |
| ⌘↩ / ⌥↩ | show in Explorer / show in Finder |
| ⌘C / ⌥⌘C | copy path / copy name |
| ⇧⌘C | copy the file itself (paste into Finder, Slack, mail…) |
| ⌘T | open Terminal at the item |
| ⇥ | browse into a folder; type `~/` or `/` to browse paths |
| ⌘1–9 | open the 1st–9th result |
| ⌘K or right-click | more actions: Open With, Show in Explorer/Finder, Terminal, editor, Copy, Quit app, Move to Trash, Properties |
| ⌘P | show or hide the preview pane |
| esc | close |

Type math like `12*(3+4)/sqrt(16)` to get `21`; ↩ copies the result.

The **preview pane** shows thumbnails of images, PDFs and videos, the first lines of text and code files,
how many items a folder has, and app versions.

**Filters** combine with each other and with text:

| Filter | Examples |
|---|---|
| `ext:` | `ext:pdf`, `ext:jpg,png` |
| `kind:` | `image`, `video`, `audio`, `doc`, `sheet`, `slides`, `code`, `archive`, `app`, `folder`, `file` |
| `in:` | `in:~/Desktop`, `in:Downloads`, `in:"Python Projects"` (any folder whose name contains it) |
| `modified:` | `today`, `yesterday`, `week`, `month`, `year`, `<3d`, `>6m`; also `after:2026-01-01`, `before:…` |
| `size:` | `size:>100mb`, `size:<10kb` |

For example `invoice kind:doc modified:month` or `ext:zip size:>1gb`. With only filters, the newest files come first.

**Typos are forgiven** when exact matches are scarce: `invioce`, `pythn` and `chorme` (for Chrome) still find what you
meant. Those results are marked **≈**.

**Search inside files:** start with a quote (`"quarterly revenue`), use `content:word`, or pick the
*Search inside files* row. Text and code files are scanned directly, and the preview shows the matching line
highlighted; PDFs, Word and Pages documents come from Spotlight's index. Filters still apply:
`"TODO" kind:code in:~/Desktop`. On a code result, ⌘K offers **Open in VS Code at line N** (if VS Code is installed).

**System Settings are searchable too:** `bluetooth`, `dark mode`, `full disk access`, `night shift`, `hot corners`,
`text replacements`… ↩ opens System Settings right at that page or section. Quarix reads the list (hundreds of pages and
sections) from System Settings' own search index, so it matches your macOS version and language.

**Commands** show up as you type their names: Explorer, Clipboard History, Switch Window, Processes and Ports, Reindex
Files, Setup, Settings, Empty Trash, Lock Screen, Sleep, Quit.

Apps match loosely (`vsc` finds Visual Studio Code), things you open often rank higher, and matching ignores case and
accents (`muller` finds `Müller`, `resume` finds `Résumé`).

## Tabs: Search · Windows · Processes · Clipboard

The search bar has four tabs at the bottom right. Click one, press **⌃⇥** (⌃⇧⇥ goes back), or type its command
(`switch window`, `processes`). Pressing ⌫ in an empty search box returns to Search.

**Windows** lists every open window, most recently used first. ↩ switches to it. The list starts on the *second*
window, so ↩ flips back to the window you were just in, like ⌘Tab. ⌘M minimizes, ⌘W closes, ⌘K can hide or quit the
app. Window titles need the Accessibility permission (Setup step 3); without it, each app is listed once.

**Processes** shows what's running and updates itself every few seconds:

![Processes](docs/processes.png)

- **Servers:** programs listening on a port that you started from one of your folders, like `localhost:3000`, with
  their project folder, command, memory and CPU, and whether other computers on your network can reach them.
  ↩ opens one in your browser; ⌘C copies its address.
- **Apps:** memory and CPU counted across all their helper processes (the same memory figure as Activity Monitor).
  ↩ switches to the app.
- **Busiest processes:** your other processes, the top 40 by CPU. Type to search all of them; a port number like
  `8080` works too.

⌘⌫ stops the selected server, app or process. ⌘K adds Force Stop, Open Terminal Here, Show Folder, Copy Command and
Copy PID. macOS's own services and the random high ports apps use internally (49152 and up) stay out of the Servers list.

To give these two tabs their own global shortcuts, set `windowsHotkey` and `processesHotkey` in Settings
(for example `"ctrl+cmd+w"`).

## Clipboard history (⌃⌘V)

Quarix keeps what you copy (text, images and files), on this Mac only: the last 500 items, including up to 100
images. Type to search them.

| Key | Action |
|---|---|
| ↩ | paste into the app you were using |
| ⌥↩ | paste as plain text |
| ⌘↩ or ⌘C | copy only |
| ⇧⌘P | pin to the top |
| ⌘⌫ | delete the item |
| ⌘K | more: open a link, show a file, clear the history |
| ⌫ in an empty box | back to Search |

Pasting straight into the app needs the Accessibility permission (Setup step 3); without it the item is copied and you
press ⌘V yourself. Copies from password managers (anything marked as concealed) are never recorded, and neither are
copies from the apps listed in `clipboardIgnoreApps`. Turn the history off with `"clipboardHistory": false`, or change
its shortcut with `clipboardHotkey`.

## Explorer (⌥⌘E)

It works like Windows Explorer: ↩ opens, F2 renames, Backspace goes up a folder, and ⌘X then ⌘V really moves files.

| Key | Action |
|---|---|
| ↩ / Backspace | open / go up a folder |
| ⌘X, ⌘C, ⌘V | cut, copy, paste (⌥⌘V moves what you copied) |
| F2 | rename (selects the name without the extension); with several items selected, batch rename |
| ⌘⌫ | move to Trash |
| ⌥⌘⌫ | delete permanently (asks first) |
| ⌘Z | undo trash, rename, move or copy |
| Space | Quick Look |
| ⌘F | filter this folder; ↩ in the filter searches all subfolders |
| ⌘L | type a path (Tab completes it) |
| ⌘T / ⌘N | new tab / new window |
| ⇧⌘N / ⌥⌘N | new folder / new text file |
| ⌘1 / ⌘2 | list / icons |
| ⇧⌘P | show or hide the preview pane |
| ⇧⌘. | show hidden files |
| ⌥⌘C | copy the path of the selected items (or of the folder, if nothing is selected) |

- **Icon view with thumbnails** (⌘2, or the toolbar toggle): real previews of photos, videos, PDFs and documents.
  ⌘+ / ⌘−, ⌘-scroll or pinching resizes them. Folders that are mostly photos or videos open in icon view by themselves,
  and each folder remembers the view you picked.
- **Batch rename:** select several items and press F2. Find & replace (regular expressions and `$1` groups work),
  numbered names (`Holiday ###` gives Holiday 001, 002…; `{name}`, `{date}`, `{folder}` insert the old name, the date
  modified or the folder name), text before or after, or a case change. A live before → after list flags duplicates
  and names that already exist. Swapping names is safe, nothing is overwritten, and ⌘Z undoes the whole batch.
- **Path bar:** click a folder to jump there; click the current folder to type a path.
- **Copy and move conflicts:** a Replace / Keep Both / Skip dialog, like Windows. Replaced files go to the Trash, so
  ⌘Z brings them back.
- **Preview pane:** a scrollable preview of the selected document (PDF, Word, Pages, Excel, images, video, code) with
  details such as pages, author, dimensions, size and dates. Selecting several items shows their total size.
- **Folder sizes** fill into the Size column in the background (View › Show Folder Sizes). Sort by Size to find what's
  taking up space.
- **Big copies** to another drive show a progress bar with Cancel; cancelling removes the partial copy. Copies on the
  same drive are instant.
- **Search in a folder:** type in the filter and press ↩ to search all subfolders (filters like `ext:pdf` work). Type
  `"some phrase` and press ↩ to find files that *contain* it, with a Match column showing the line.

Right-click gives **Copy Path**, Copy As (name, `~` path, shell-quoted, parent folder, `file://` URL), Open With,
Open in Terminal or your code editor, Compress / Extract ZIP, Show Package Contents, Pin to Sidebar, and Properties
(including folder size). Drag and drop works with Finder and other apps.

## Settings

⚡︎ menu › Edit Settings opens `~/Library/Application Support/Quarix/config.json`, a text file that Quarix reloads
within a few seconds of saving. It holds the shortcuts, which folders are indexed and which are skipped (`node_modules`,
`~/Library`, …), the terminal app, folders-first sorting, pinned folders, icon sizes, the clipboard history options and
the update check.

## Automation

Open these links (for example with `open "quarix://search?q=report"` in Terminal):
`quarix://search?q=…`, `quarix://open?path=~/Downloads`, `quarix://find?path=~/Desktop&q=swift`,
`quarix://reveal?path=~/Desktop/file.pdf`, `quarix://clipboard`, `quarix://windows`, `quarix://processes`
(add `?q=…` to the last two to start with a filter).

## Privacy

Everything stays on your Mac: the file index, clipboard history and settings live in
`~/Library/Application Support/Quarix` and are never uploaded. There's no account, no analytics and no tracking.
The only network request is a daily check for new versions on this repository's Releases page
(turn it off with `"checkForUpdates": false`).

## Why it's fast

- **Its own index, not Spotlight's.** Folders are read with `getattrlistbulk` (one system call returns hundreds of
  entries) on all CPU cores; a full scan of a home folder takes about a second or less. File names live in one flat
  block of memory, and each keystroke scans it in parallel: under 1 ms for about 300,000 files.
- **Always current:** macOS's file-change events (FSEvents) keep the index up to date, and a cache on disk gives instant
  results right after launch.
- **A fast Explorer:** folder listings use the same system call, icons are looked up once per file type instead of per
  file, and sorting compares raw bytes.

## Support

Quarix is free. For now, the best ways to help are a ⭐ on GitHub and reporting bugs or ideas as
[issues](https://github.com/kaanbaba77/quarix/issues).


## License

The code is MIT-licensed, see [LICENSE](LICENSE). The Quarix name and icon aren't covered by that license:
forks and your own builds are welcome, but please give them a different name and icon. See [TRADEMARKS.md](TRADEMARKS.md).
