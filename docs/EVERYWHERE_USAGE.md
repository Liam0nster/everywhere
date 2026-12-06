# Using Everywhere

## First launch

<img src="screenshots/welcome.png" width="500" alt="Welcome screen">

1. The welcome screen asks for **Full Disk Access**. Click **Open System
   Settings**, switch Everywhere on, and let macOS reopen the app.
2. Click **Start Indexing**. The status bar shows progress; a disk with a few
   million files takes well under a minute.
3. Type in the search field. Results appear as you type.

You can skip Full Disk Access. macOS will then ask about Desktop, Documents,
Downloads and similar folders one at a time, and anything you decline, plus
folders macOS protects outright, will be missing from results.

## Search syntax

Searches look at file and folder **names** and ignore upper and lower case
unless you say otherwise.

### Combining words

| Syntax | Meaning | Example |
| --- | --- | --- |
| space | AND | `tax 2026` |
| `\|` | OR | `jpg \| png` |
| `!` | NOT | `report !draft` |
| `"..."` | Keep spaces together | `"annual report"` |

OR binds tighter than AND: `budget 2025 | 2026` means "budget" and either year.

### Wildcards

A term with `*` or `?` must match the **whole** name.

| Syntax | Meaning |
| --- | --- |
| `*` | Any run of characters, including none |
| `?` | Exactly one character |

`*.pdf` finds every PDF. `IMG_????.jpg` finds four-character image numbers.
Without wildcards a term matches anywhere in the name.

### Paths

A term containing `/` is matched against the full path instead of the name.

| Syntax | Meaning |
| --- | --- |
| `Documents/` | Anything with `Documents/` in its path |
| `path:work` | Full path contains "work" |
| `nopath:` | Force a term back to name-only when Match Path is on |

### Functions

| Syntax | Meaning |
| --- | --- |
| `ext:pdf` or `ext:jpg;png;gif` | Has one of these extensions |
| `file:` | Files only. `file:notes` also filters by name |
| `folder:` | Folders only. `folder:src` also filters by name |
| `startwith:img` | Name starts with the text |
| `endwith:.bak` | Name ends with the text |
| `case:README` | Match case exactly |
| `nocase:` | Ignore case for this term when Match Case is on |
| `regex:^IMG_\d+$` | Regular expression (ICU syntax). Quote it if it contains spaces or `\|` |

### Size

`size:` applies to files only.

| Syntax | Meaning |
| --- | --- |
| `size:>10mb` `size:>=10mb` `size:<1kb` `size:<=1kb` | Comparisons |
| `size:1mb..5mb` | A range, inclusive |
| `size:5mb` | Anything from 5 MB up to (not including) 6 MB |
| `size:=1024` | Exactly this many bytes |
| `size:empty` | 0 bytes |
| `size:tiny` | up to 10 KB |
| `size:small` | 10 KB – 100 KB |
| `size:medium` | 100 KB – 1 MB |
| `size:large` | 1 MB – 16 MB |
| `size:huge` | 16 MB – 128 MB |
| `size:gigantic` | over 128 MB |

Units are `b`, `kb`, `mb`, `gb`, `tb` (1 kb = 1024 bytes). The Size column uses
the same decimal units as Finder, so the two can differ slightly.

### Date modified

`dm:` (or `datemodified:`).

| Syntax | Meaning |
| --- | --- |
| `dm:today` `dm:yesterday` | A day |
| `dm:thisweek` `dm:lastweek` | A week |
| `dm:thismonth` `dm:lastmonth` | A month |
| `dm:thisyear` `dm:lastyear` | A year |
| `dm:2026` `dm:2026-03` `dm:2026-03-14` | A specific year, month, or day |
| `dm:>2026-01-01` `dm:<2025` `dm:>=2026-03` | Before or after |
| `dm:2025..2026-06` | From the start of the first to the end of the second |

### File types

| Syntax | Extensions |
| --- | --- |
| `audio:` | aac aif aiff flac m4a mid midi mp3 ogg opus wav wma |
| `video:` | avi flv m4v mkv mov mp4 mpeg mpg webm wmv |
| `pic:` | avif bmp gif heic ico jpeg jpg png psd raw svg tif tiff webp |
| `doc:` | csv doc docx epub key md numbers odt pages pdf ppt pptx rtf txt xls xlsx |
| `zip:` | 7z bz2 dmg gz iso pkg rar tar tgz xz zip zst |
| `exe:` | app command pkg sh workflow |

Add a name to filter further: `pic:holiday`.

### Search menu options

| Option | Shortcut | Effect |
| --- | --- | --- |
| Match Case | ⌘I | Every term is case-sensitive |
| Match Path | ⌘U | Every term is matched against the full path |
| Regular Expression | ⌘R | The whole search box is one regular expression |

## Working with results

| Action | How |
| --- | --- |
| Open | Double-click, Return, or ⌘O |
| Reveal in Finder | ⌘Return |
| Quick Look | Space or ⌘Y; arrow keys move through results while it is open |
| Copy the file | ⌘C (paste into Finder, Mail, etc.) |
| Copy the path / name | ⌥⌘C / ⇧⌘C |
| Move to Trash | ⌘⌫ |
| Drag | Drag rows into any app or Finder window |
| Sort | Click a column header, or ⌘1–⌘4 |
| Start a new search | Just type; the keys go to the search field |

Right-click a row for the same actions.

## Settings

**General**

- **Show Everywhere in the menu bar** – on by default. Click the icon to show or
  hide the window; right-click it for Settings and Quit.
- **Show the window by pressing ⌘ twice** – on by default. Tap ⌘ twice quickly,
  in any app, to show or hide the window. If macOS also opens Type to Siri,
  click **Open Siri Settings…** and set Siri's **Keyboard shortcut** to Off or
  to different keys. Everywhere points this out once after the first launch.
- **Show the window with a keyboard shortcut** – click the shortcut button and
  press a new combination to change it. It needs ⌘, ⌃, or ⌥.
- **Open Everywhere when you log in.**
- **Keep the index between launches** – on by default. Off means a full
  re-index every launch and no index file on disk.

With any of these three on, closing the window leaves Everywhere running so the
index stays current. With all of them off, closing the window quits.

**Index**

- **Folders to index** – `/` by default.
- **Folders to skip** – other volumes and system mount points by default.
- **Rebuild Index** – start over from scratch.

### Indexing an external or network drive

Add the drive (for example `/Volumes/Backup`) under **Folders to index** and
leave `/Volumes` in **Folders to skip**. The drive is indexed as its own root.

## Troubleshooting

| Problem | Fix |
| --- | --- |
| "Everywhere can't be opened" on first launch | System Settings → Privacy & Security → **Open Anyway** |
| Files in Mail, Messages, Safari, or other apps are missing | Turn on Full Disk Access (Settings → Index shows the current state) |
| Full Disk Access is on but the app says it is off after an update | Switch it off and on again in System Settings, then reopen Everywhere |
| Results look out of date | Everywhere menu → **Rebuild Index** |
| Pressing ⌘ twice also opens Siri | System Settings → Apple Intelligence & Siri → **Keyboard shortcut** → Off, or another key |
| The global shortcut does nothing | Another app owns that combination; pick a different one |
| "Open at login" shows an error | Move Everywhere into /Applications first |

## Where things are stored

| What | Where |
| --- | --- |
| Index | `~/Library/Application Support/Everywhere/index.bin` |
| Settings | `~/Library/Preferences/app.everywhere.Everywhere.plist` |

Everywhere writes nothing else.
