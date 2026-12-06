<p align="center"><img src="docs/icon.png" width="128" alt="Everywhere icon"></p>

# Everywhere

I wanted [Everything](https://www.voidtools.com/) but for Mac, so here it is.

Everywhere indexes the name of every file and folder on your Mac and finds
them as fast as you can type.

![Searching for "report"](docs/screenshots/search-light.png)

## What it does

- **Instant search by name.** Results update on every keystroke.
- **Everything-style syntax.** `report !draft`, `*.pdf`, `ext:jpg;png`,
  `size:>100mb`, `dm:thisweek`, `path:projects`, `regex:^IMG_\d+`.
- **Stays current.** New, renamed, and deleted files show up within a second,
  and changes made while the app was closed are picked up at the next launch.
- **A proper Mac file list.** Sort by any column, Quick Look with Space, drag
  files out, reveal in Finder, copy paths, move to Trash.
- **Out of the way.** Lives in the menu bar: click the icon to show or hide the
  window. Optional global shortcut and open at login.

On one Apple silicon Mac with 2.9 million files, the first index took about
20 seconds, searches took 2–10 ms, and the app used about 230 MB of memory.

![A filtered search in dark mode](docs/screenshots/search-dark.png)

## Install

Requires macOS 13 or later. Runs natively on Apple silicon and Intel.

1. Download `Everywhere-<version>.dmg` from the
   [Releases](https://github.com/Liam0nster/everywhere-macos/releases) page.
2. Open it and drag **Everywhere** into **Applications**.
3. Open Everywhere. The app is not notarized by Apple, so the first time macOS
   will refuse. Go to **System Settings → Privacy & Security**, scroll down, and
   click **Open Anyway**. You only do this once.
4. On the welcome screen, click **Open System Settings** and turn on
   **Full Disk Access** for Everywhere, then let macOS reopen the app.

Full Disk Access is what lets Everywhere see the whole disk. Without it, macOS
asks about folders one at a time and hides some (Mail, Messages, Safari, other
apps' data) completely.

After installing an update you may need to turn Full Disk Access off and on
again, because macOS ties the permission to the exact build.

### Build it yourself

You need the Xcode Command Line Tools (`xcode-select --install`). Full Xcode is
not required.

```sh
git clone https://github.com/Liam0nster/everywhere-macos.git
cd everywhere-macos
scripts/install.sh        # builds and copies Everywhere.app to /Applications
```

An app you build yourself skips the "Open Anyway" step.

Other commands: `make test`, `make app` (builds `build/Everywhere.app`),
`make dmg`.

### Uninstall

Quit Everywhere, delete it from Applications, then remove its index and settings:

```sh
rm -rf ~/Library/Application\ Support/Everywhere
defaults delete app.everywhere.Everywhere
```

## Search syntax

| Type this | To find |
| --- | --- |
| `report` | Names containing "report", in any case |
| `report 2026` | Names containing both words |
| `report \| invoice` | Names containing either word |
| `report !draft` | "report" but not "draft" |
| `"annual report"` | The exact phrase |
| `*.pdf` | Wildcards match the whole name: `*` is anything, `?` is one character |
| `Documents/ report` | A slash searches the full path instead of the name |
| `path:work` | Full paths containing "work" |
| `ext:jpg;png` | Files with one of these extensions |
| `folder:` `file:` | Only folders, or only files |
| `size:>10mb` | By size: `<`, `>=`, ranges like `1mb..5mb`, or `empty`, `tiny`, `large`, `huge` |
| `dm:today` | By date modified: `yesterday`, `thisweek`, `lastmonth`, `2026-03`, `>2026-01-01` |
| `audio:` `video:` `pic:` `doc:` `zip:` `exe:` | Common file types |
| `case:README` | Match upper and lower case exactly |
| `regex:^IMG_\d+` | A regular expression |

The full list is in [docs/EVERYWHERE_USAGE.md](docs/EVERYWHERE_USAGE.md) and
under **Help → Search Syntax** in the app.

## Keyboard

| Key | Action |
| --- | --- |
| ⌘F | Jump to the search field |
| ↓ or Return (in the search field) | Move into the results |
| Return / ⌘O | Open |
| ⌘Return | Reveal in Finder |
| Space / ⌘Y | Quick Look |
| ⌘C · ⌥⌘C · ⇧⌘C | Copy the file · its path · its name |
| ⌘⌫ | Move to Trash |
| ⌘1 – ⌘4 | Sort by name, path, size, date |
| ⌘I · ⌘U · ⌘R | Match case · match path · regular expression |

## Good to know

- Everywhere searches names, not file contents.
- Folder sizes are not calculated; the Size column is blank for folders.
- External and network drives are skipped by default. Add one under
  **Settings → Index → Folders to index**.
- The index is kept in `~/Library/Application Support/Everywhere/` so the next
  launch is instant. You can turn that off in Settings.
- Everywhere makes no network connections.

## How it works

See [docs/EVERYWHERE_ARCHITECTURE.md](docs/EVERYWHERE_ARCHITECTURE.md).

## Credits

Inspired by [Everything](https://www.voidtools.com/) by voidtools. Everywhere
is an independent project and is not affiliated with or endorsed by voidtools.

## License

[MIT](LICENSE)
