# Renamer

A small Mac app that renames files after what is in them, using the on-device Apple
Intelligence model. `IMG_4417.heic` becomes `King Penguin.heic`, `scan0042.pdf` becomes
`Invoice for Water Heater Replacement.pdf`. Nothing leaves the Mac.

**[beard.fm/app/renamer](https://beard.fm/app/renamer/)** · free, MIT licensed · a direct
download with automatic updates, and a Mac App Store version.

One window, four panes:

- **Rename Folder.** Choose a folder (or drop one on the window or the Dock icon). With
  *Preview names before renaming* on, Renamer suggests a name for every file and waits: uncheck
  the ones to leave alone, edit any name, then rename. With it off, files are renamed as their
  names arrive, after one confirmation. Either way **Undo** puts the whole run back.
  *Include subfolders* goes into the folders inside the chosen one.
  *Number files in sequence* adds 001, 002, 003… at either end of the name, by current name, date
  created or date taken, restarting in each folder. The app does the counting, not the model,
  which only ever sees one file. *Include Them* lists files Renamer has named before, once.
- **Watch Folders.** Add folders (Downloads, a screenshots folder) and every file that arrives
  in them is renamed automatically, including files that turned up while Renamer wasn't running,
  with an optional notification and a Recent Activity list where each rename can be undone. Each
  folder has its own *Subfolders* checkbox, and can have its own naming (the sliders button):
  until it does, it follows the Naming pane.
- **Naming.** Style (Title Case, Sentence case, lowercase-with-hyphens,
  lowercase_with_underscores), length, an optional `yyyy-MM-dd` or `yyyyMMdd` date at the start or
  end, free text instructions (up to 4,000 characters) passed to the model with every file, and which kinds of file to rename.

- **Settings.** *Open Renamer at login*, *Show Renamer in the Dock*, the menu bar icon (eight to
  choose from) and, in the direct download, update checks.

Renamer also sits in the menu bar (what it is doing, the last few renames, the way back to the
window and to Settings) and keeps running when its window is closed. With the Dock icon switched
off, it appears in the Dock only while the window is open.

Requires macOS 26 on Apple silicon with Apple Intelligence turned on. On macOS 27 the model
is shown images directly; on macOS 26 it is told what Vision's text recognition and classifier
found in them.

## What gets renamed

| Kind | Read from |
| --- | --- |
| Images | The picture itself, plus any text in it (Vision OCR). EXIF capture date for the date option. |
| PDFs | The text of the first pages; for a scan, the first page as a picture plus OCR. |
| Documents | Text, Markdown and other markup (`rst` `adoc` `org` `tex` …), RTF, Word, CSV and HTML as text; subtitles, captions and lyrics (`srt` `vtt` `sbv` `ass` `sub` `lrc` …) from their words, without the timings; saved emails, calendar and contact files from their headers and fields; Pages, Numbers, Keynote, PowerPoint, Excel, EPUB and web archives from their Quick Look preview. The full list is in `FileKind.swift`. |
| Audio & Video | What is said in the first 90 seconds (on-device speech recognition), embedded title/artist/album tags, and for video a frame from a little way in. A file with a title tag is not listened to. |

Everything else is left alone, on purpose: apps, archives, source code and configuration files
are named by what refers to them. Hidden files, package contents and in-flight downloads
(`.crdownload`, `.part`, `.download`, …) are skipped. A file is also left alone when there is
nothing to base a name on (a recording with no speech and no tags, say) rather than given an
invented name.

The file extension is never changed and nothing is ever overwritten: a clash becomes
`Name 2`, `Name 3`. Files Renamer has named carry an extended attribute
(`fm.beard.renamer.named`) so they are skipped next time; that can be switched off in Naming.

## How watching decides what is new

`FolderWatcher` uses FSEvents and renames a file only if neither its path nor its identity
(device + inode) was known before. Everything in the folder when it is first watched is known.
That is what keeps it from renaming a document again when an app saves over it (same path, new
inode) or when you rename a file yourself (same inode, new path). A new file is picked up once
its size and modification time have held still for two seconds.

What is known is also saved (`KnownStore`: a hash of each file's path within the folder and its
inode number, in Application Support, never the names themselves) a couple of seconds after
every change and at quit. At the next launch the folder is listed and compared with that, so
files that arrived while Renamer was closed are told apart by the same rule and renamed then.
Files waiting for the model are left out of what is saved, so quitting mid-queue loses nothing.
Switching a folder off, removing it or changing its Subfolders option discards the saved state:
the next start is a fresh one.

## Code

- `Model/ContentExtractor.swift`: reads a file into text, an image and a few metadata hints.
- `Model/NameGenerator.swift`: the prompt and the `FoundationModels` call (greedy sampling, so
  the same file gets the same name; permissive content-transformation guardrails).
- `Model/NameStyle.swift`: turns the model's reply into a file name. Separators, capitals,
  length and date are applied in code, not left to the model.
- `Model/RenameEngine.swift`, `RenameHistory.swift`: unique names, the rename, undo.
- `Model/BatchRenamer.swift`, `FolderWatcher.swift`: the two ways in.
- `Model/SpeechReader.swift`: hears the opening of a recording with `SpeechAnalyzer`.
- `Model/AppUpdater.swift`: Sparkle in the direct build, a stub in the App Store build.
- `FolderRules` (in `NameStyle.swift`): one set of naming choices. The Naming pane edits the
  app-wide set (`AppSettings.standardRules`); a `WatchedFolder` may carry its own, and
  `FolderWatcher.rules(for:)` picks between them. Folders saved before 1.1 have none and so
  follow the Naming pane, with no migration step.
- `Views/`: the four panes. `RenamerApp.swift`: the window, the menu bar item, menu commands,
  the Dock icon policy and the app delegate.

## Two builds

One codebase, two targets, both `fm.beard.Renamer`:

- **Renamer App Store** (scheme of the same name): sandboxed, no Sparkle (`APPSTORE` compilation
  condition), `Config/AppStore-Info.plist` and `Config/Renamer-AppStore.entitlements`
  (user-selected read/write plus security-scoped bookmarks for watched folders).
  `Tools/archive-appstore.sh` archives and uploads it; run it only when asked. The listing draft
  is in `AppStore/metadata.md`.
- **Renamer** (scheme `Renamer`): the direct download. Not sandboxed, hardened runtime, Sparkle
  updates from `https://beardfm.app/renamer/appcast.xml` (`Config/Info.plist`; the EdDSA key is in
  the login keychain under the account `renamer`). `Tools/release.sh` builds, signs and packages
  `dist/Renamer <version>.dmg`; `--notarize` and `--upload` do what they say, and release notes
  come from `release-notes/<version>.html`.

One difference in behaviour: macOS stamps `com.apple.quarantine` (flags `0082`, "touched by a
sandboxed app") on every file a sandboxed app renames, and the app cannot remove it. The App
Store build therefore leaves that attribute on renamed files; the direct build does not.

## Building

```
xcodebuild -project Renamer.xcodeproj -scheme Renamer -configuration Debug -derivedDataPath build/DerivedData build
xcodebuild -project Renamer.xcodeproj -scheme "Renamer App Store" -configuration Debug -derivedDataPath build/dd-appstore build
```

Both products are called `Renamer.app`, so give each its own derived data folder.

The icon is drawn by `swift Tools/make-icon.swift Renamer/Assets.xcassets/AppIcon.appiconset`.
The App Store screenshots and the site's hero image are composed by `swift Tools/make-art.swift`
from the window pictures in `AppStore/windows/`.

Debug builds take launch flags for testing without clicking through open panels; see
`Renamer/DebugSupport.swift`. `Renamer.app/Contents/MacOS/Renamer --self-test` runs the logic
checks (saved data from older versions, rule resolution, name formatting) and exits with the
number of failures. For example, to preview names for a folder and write a picture of
the window and a dump of the app's state every second:

```
open -a Renamer.app ~/Test ~/Shots --args --run --snapshot ~/Shots
```
