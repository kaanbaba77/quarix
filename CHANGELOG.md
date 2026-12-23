# Changelog

## 1.0.2 — much lower memory use

- **Much lower memory use.** The index kept every deleted or rescanned file forever, so memory and the index file grew
  for as long as Quarix ran (gigabytes after a few weeks). Old entries are now cleaned up as it runs, and an
  already bloated index shrinks by itself on the next launch.
- "Search inside files" returns its memory right away, the thumbnail cache has a size limit, and images in the
  clipboard history load at preview size.

## 1.0.1 — now called Quarix

- **New name: Quarix** (it was Quarry in 1.0.0, a name too close to an existing game and app). Your settings, index,
  clipboard history and preferences move over by themselves. The first time Quarix opens, it stops the old Quarry app
  and offers to move it to the Trash. Full Disk Access needs granting once more for the renamed app.
- Update check also sees preview releases.
- Opening the search bar from a `quarix://` link puts the cursor after the text; `quarix://windows` and
  `quarix://processes` accept `?q=` to start with a filter. Old `quarry://` and `macsearch://` links keep working.

## 1.0.0 — first public preview (as Quarry)

**Search (⌘Space)**
- Own file index: a full home-folder scan in about a second, results in under a millisecond, live updates as files change.
- Apps, files, folders, commands, calculator and System Settings (panes and sections, e.g. "night shift", "full disk access").
- Filters: `ext:`, `kind:`, `in:`, `modified:`, `size:`; typo tolerance; search inside files with `"phrase`.
- Preview pane, ⌘K actions (Open With, Copy Path, Terminal, editors, Trash, Properties).
- Tabs: **Windows** (every open window, most recent first), **Processes** (local servers with ports, apps, busiest
  processes; stop any of them) and **Clipboard** history (⌃⌘V).

**Explorer (⌥⌘E)**
- Windows-style keys: ↩ opens, F2 renames, Backspace goes up, real Cut & Paste, Copy Path and Copy As.
- Tabs, breadcrumb path bar, preview pane, folder sizes in the Size column, icon view with thumbnails.
- Batch rename with live preview (find & replace with regex, numbered patterns, prefix/suffix, case).
- Copy/move conflicts dialog (Replace / Keep Both / Skip), progress with Cancel, undo for trash, rename, move and copy.

**Everything else**
- New app icon: a glass Q-lens with a crystal tail on indigo. On macOS 26+ it follows light/dark mode and supports the clear and tinted icon styles.
- Setup window for permissions, Launch at Login, Intel and Apple Silicon.
