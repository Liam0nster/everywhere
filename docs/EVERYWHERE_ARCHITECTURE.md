# Everywhere architecture

Swift, AppKit for the main window, SwiftUI for settings and the welcome screen.
No third-party dependencies. Builds with SwiftPM and the Command Line Tools.

```
Package.swift
Sources/
  EverywhereCore/          index, scanner, query language, cache, file watcher (no UI)
    FileIndex.swift          in-memory index: storage, search, live updates
    ChildLinks.swift         which entries sit in which folder, for live updates
    DiskScanner.swift        parallel disk walk and name sorting
    DirectoryReader.swift    bulk directory reads (getattrlistbulk)
    Query.swift              search syntax parser and matcher
    IndexCache.swift         save/load the index
    FileWatcher.swift        FSEvents wrapper
    Bytes.swift              case folding, wildcard matching, path helpers
    DoubleTap.swift          timing rules for the press-⌘-twice shortcut
  Everywhere/              the app
    main.swift, AppDelegate.swift     menus, windows, menu bar item, shortcut
    IndexController.swift             index lifecycle
    MainWindowController.swift        search field, results table, file actions
    SettingsView.swift                settings, welcome, syntax help
    Preferences.swift, HotKey.swift
Tests/EverywhereCoreTests/
Resources/                 Info.plist template, AppIcon.icns
scripts/                   build-app.sh, make-dmg.sh, install.sh, make-icon.swift
```

## The index

`FileIndex` stores one entry per file or folder in parallel arrays
(`EntryColumns`), about 29 bytes per entry plus the name:

| Column | Type | Notes |
| --- | --- | --- |
| name offset, length | UInt32, UInt16 | into one shared byte blob (UTF-8) |
| folded-name offset, length | UInt32, UInt16 | lowercased, NFC; points at the name itself when identical |
| parent | Int32 | entry number of the containing folder; -1 for a root |
| size | Int64 | data length; 0 for folders |
| modified | UInt32 | seconds since 1970 |
| flags | UInt8 | folder, symlink, deleted |

A root entry's name is its full path. Every other path is rebuilt on demand by
walking parents, so paths cost no memory.

**Entry numbers never change** while the app runs. Deleting marks a tombstone;
new files are appended. The first `sortedCount` entries are in name order, so a
name-sorted search needs no sorting at all: matches from the sorted region come
out in order, and the few appended matches are merged in. Tombstones and the
unsorted tail are compacted away the next time the index is loaded from disk
(when they exceed 10%).

## Building it

`DiskScanner` runs one thread per core. Workers pull folders off a shared stack,
read each with `getattrlistbulk` (names, types, sizes, dates for a whole folder
in one system call, no `stat` per file), and push subfolders back. Each worker
writes to its own store; entries refer to parents as (worker, number) until the
stores are merged and sorted by folded name.

The scanner never follows symlinks, does not cross mount points, skips the
configured folders, and does not descend into cloud folders that are not
downloaded (and sets the thread I/O policy so nothing is downloaded on its
behalf).

## Searching

`CompiledQuery` parses the search text into AND-of-OR groups of terms, then
flattens them into plain C-style buffers. The match loop reads only raw
pointers: no reference counting, no allocation. That matters, because
`FileIndex.search` splits the index into up to 64 chunks and scans them on all
cores; shared reference counts would make the cores fight over one cache line.

Substring terms use `memmem` on the folded name. Path terms build the path into
a per-thread scratch buffer, only for entries that pass the cheaper terms first.
Regular expressions use `NSRegularExpression` and are the slow path.

Sorting by size or date sorts the result list. Sorting by path numbers every
folder in depth-first order once, then sorts on (folder rank, entry number).

Each keystroke cancels the previous search and starts a new one off the main
thread.

## Staying current

`FileWatcher` wraps FSEvents with per-file events. `FileIndex.apply` handles
each changed path by comparing the disk with the index: add it (and anything
under it), update its size and date, or tombstone it and its descendants.
Lookups walk a parent → children map that is built the first time it is needed.

The index remembers the FSEvents event number it is current to. On the next
launch the watcher replays everything after that number, so changes made while
the app was closed are applied without a rescan. If the system says the event
history is unusable (volume history reset, events dropped at a root), the app
rebuilds the index.

## Saving and loading

`IndexCache` writes `~/Library/Application Support/Everywhere/index.bin`: a
magic number, a small JSON header (counts, event number, folder lists, volume
history IDs), then the raw columns. It writes to a temporary file and renames
it into place. The file is owner-read/write only and its folder owner-only.

It is written after a scan, on quit, and every 30 minutes if something changed.
The whole file is rewritten each time, so the interval is kept long; anything
newer than the last save is replayed from FSEvents at the next launch.

Loading checks every offset and parent number before using the data and
discards the file on any mismatch, falling back to a rescan. The cache is also
discarded when the folder lists or a volume's history ID changed.

## Threads and locking

| Thread | Does |
| --- | --- |
| Main | UI, `IndexController` state |
| `index.work` queue | scanning, cache load and save |
| `index.watch` queue | FSEvents callbacks, `FileIndex.apply` |
| Global concurrent queue | searches |

`FileIndex` has one read-write lock. Searches and row lookups hold it for
reading; `apply` holds it for writing. Saving takes a copy-on-write snapshot
under the read lock and writes it without holding any lock.

## Permissions

The app is not sandboxed (a sandboxed app cannot read the whole disk) and is
signed with the hardened runtime and no entitlements. It relies on the user
granting Full Disk Access. It links no networking code.

## Trade-offs and limits

- **Memory for speed.** The whole index lives in RAM.
- **Spare room.** The columns are allocated about 6% larger than needed, so new
  files do not force every column to be copied.
- **Hidden window.** Hiding empties the results list and icon cache to free
  graphics memory; showing it runs the search again.
- **Capacity.** Entry numbers are Int32 and name offsets UInt32: about 2 billion
  entries and 4 GB of names. The scanner stops adding entries at those limits.
- **Names only.** No content search, no folder sizes.
- **Ordering is by bytes** of the folded name, not locale-aware and not
  "natural" (so `file10` sorts before `file2`).
- **Memory is not reclaimed** for deleted or renamed names until the next load.
- **Heavy churn** (large builds, package installs) costs one `lstat` per changed
  path while the app is running.
- **Regular expressions** are tested against one name at a time and take about
  a second per few million files.

Places to extend: new search functions go in `Parser.term` and `Test` in
`Query.swift`; new columns go in `EntryColumns`, `DirectoryReader`, and the
cache version.

## Testing

`swift test` runs the core tests against real temporary folders: scanning,
every piece of search syntax, sorting, live updates (create, delete, rename,
case-only rename, replace file with folder, rescan), cache round-trip and
rejection of damaged files, and the file watcher. The UI has no automated tests.

## Releasing

1. Update `VERSION` and `CHANGELOG.md`.
2. `make test`, then `make dmg` to check the build locally.
3. Tag `v<version>` and push the tag. The release workflow builds the DMG and
   attaches it to a GitHub release.

Builds are ad-hoc signed by default. To sign with a Developer ID, set
`SIGN_IDENTITY` when running `scripts/build-app.sh`; notarization is a separate
step (`xcrun notarytool`) that this repository does not automate.

Debug builds accept `-screenshot <file.png>` (with `-query`, `-dark`, `-shot`)
to render a window to a PNG; that code is compiled out of release builds.
