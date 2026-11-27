<div align="center">

# Pocket

**A native macOS menu bar app with small everyday utilities.**

Download media, redact documents, convert files, sketch ideas, follow lyrics, test your connection and copy text without its formatting, all from one icon in the menu bar.

![macOS 26](https://img.shields.io/badge/macOS-26-black?logo=apple)
![Swift 6.2](https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white)
![SwiftUI + AppKit](https://img.shields.io/badge/UI-SwiftUI%20%2B%20AppKit-0A84FF)

<img src="docs/images/speed-test.png" width="360" alt="Pocket's Speed Test window: a speedometer showing 239 Mbps download, with download, upload, ping and responsiveness below">

</div>

---

## Contents

- [Features](#features)
- [Requirements](#requirements)
- [Building](#building)
- [Architecture](#architecture)
- [Testing](#testing)
- [Privacy](#privacy)
- [Third-party software](#third-party-software)

## Features

| Tool | What it does |
| --- | --- |
| **Download** | Saves video or pictures from YouTube, X and Instagram links |
| **Blackout** | Redacts images and PDFs by burning boxes into a flattened copy |
| **Convert** | Converts between hundreds of file formats |
| **Sketch** | An infinite canvas for freehand drawing, diagrams and notes |
| **Lyrics** | A floating, synced lyrics overlay for Spotify |
| **Speed Test** | Measures download, upload, latency and responsiveness |
| **Mac Check** | Says in one sentence why your Mac is hot, slow or noisy, and what fills the disk |
| **Screenshots** | Reads the text in new screenshots, suggests short names and finds any screenshot by the words in it |
| **Lock Keyboard** | Blocks the keyboard for two minutes while you clean it |
| **Clean Copied Text** | Strips fonts, sizes, colours and links from text the moment you copy it |

Every window uses native Liquid Glass controls. The standard editing shortcuts (⌘C, ⌘V, ⌘Z and so on) work throughout.

### Download

Paste a link and press **Save**. The ⋯ menu chooses **Video** or **Pictures**, a quality cap (Best, 2160p … 480p) and the save folder, and these choices are remembered. The saved file is revealed in Finder.

No browser cookies or sign-ins are used, so links that need an account may fail.

### Blackout

Open or paste (⌘V) an image, a PDF, a copied file or a direct image link. Then drag rectangles over what to hide and save a copy.

Redaction is destructive by design:
- Every page is flattened to pixels (216 DPI for PDFs) with the boxes burned in.
- Text, annotations, links, attachments and metadata are not carried over.
- The export is re-checked for leftover text before it is kept.

The original file is never modified.

### Convert

Choose a file, then type or pick the output extension. Each kind of file goes to a different engine:
- **Images:** ImageIO.
- **Audio and video:** FFmpeg, with hardware H.264 encoding.
- **Everything else:** the bundled [p2r3/convert](https://github.com/p2r3/convert) engine.

Existing files are never overwritten.

### Sketch

A fully native infinite canvas that draws on the best ideas from tldraw, Excalidraw and perfect-freehand.

- **Pen and highlighter.** Pressure comes from tablets, and is simulated from speed with a mouse or trackpad.
- **Shapes.** Rectangle, ellipse, diamond and triangle, with text inside. There are also sticky notes, rich text and images.
- **Arrows and lines.** They bind to shapes and follow them. Routing can be straight, curved or elbow, with six arrowhead styles.
- **Styles.** Hand-drawn, solid, dashed or dotted strokes, four fills, four fonts and opacity.
- **Editing.** Snapping guides, grouping, locking, align and distribute, flip, reorder, and partial erase.
- **Canvas.** Multiple pages, a background colour per page, find (⌘F), a dot grid, and dark mode.
- **Export.** PNG, SVG and vector PDF, plus copy as PNG.

Drawings autosave to `~/Library/Application Support/Pocket/Sketch/` with rolling backups. Press **?** in Sketch to see every shortcut. The design research is in [`docs/SKETCH.md`](docs/SKETCH.md).

### Lyrics

A floating overlay that shows synced lyrics for whatever Spotify is playing. It has three sizes, playback controls and ±0.5 s timing adjustment. See [`LYRICS-REVIEW.md`](LYRICS-REVIEW.md).

### Speed Test

An animated speedometer for download speed, with an inner arc for upload. Live figures update while the test runs.

When it finishes, it shows:
- download and upload speed
- idle latency
- responsiveness under load, with Apple's High, Medium or Low rating

It uses macOS's built-in `networkQuality` against Apple's servers, so there is no third-party service or account. The last result is kept between launches.

### Mac Check

Pocket watches every running program for five seconds, then answers in one sentence: nothing unusual, which app is working hard, routine housekeeping such as Spotlight indexing or a Time Machine backup, heat, low memory, a nearly full disk or a worn battery.

- **Busiest right now.** The top three, with each app's helper processes counted together and system services named in plain words. Ordinary apps get a **Quit** button, which asks the app to quit normally so it can still offer to save.
- **Details.** Heat, memory, battery (charge, time left, health, cycles), free disk space and the background helpers that start by themselves.
- **Find Big Stuff.** Measures the usual space hogs: Xcode build files and simulators, app and developer caches, Ollama models, Applications and the other folders in your home folder. Desktop, Documents, Downloads and media libraries are skipped, so macOS never asks for permission. Each row opens in Finder.

Mac Check only reads. It never deletes, force-quits or asks for an admin password, and nothing leaves the Mac.

### Screenshots

Turn it on once and Pocket reads each new screenshot or screen recording macOS saves (to the folder chosen in the Screenshot app, the Desktop by default), recognises its text on the Mac, and suggests a short name such as `xcode-no-such-module-alamofire-error`. On macOS 27, Apple's on-device model also looks at the picture itself, so screenshots without words get a name and a one-line description too (`red-circle-on-blue`, `bar-chart-five-bars`), and searching "red circle" or "bar chart" finds them. Names the model suggests must use words from the text or from its own description; numbers and people's names must appear in the screenshot's text, and the description has email addresses, links, long numbers and names taken out. Without the model, names come from the text (an error message, the window's title, a heading), then the app that was in front when the screenshot was taken plus the time, and only as a last resort the date.

- **Clipboard screenshots get a name too.** If you take screenshots to the clipboard (⌃⇧⌘4, or the clipboard as the Screenshot app's destination), within a tenth of a second Pocket adds a file to the clipboard next to the untouched image, under an instant name such as `screenshot-16.10.03.png`, and names it on the Mac a moment later (about 0.75 s) by what it shows, the way a person would put it: `youtube-video-of-bunnies.png`, `plan-for-screenshot-app.png`. Pasting into Finder, a chat or a web upload gives that file; apps that only take images still get the image. Copies pasted into folders before the name was ready are found by that instant name and their exact content and renamed in place for two minutes (a file already there is never overwritten; Library, app containers, the Trash and iCloud placeholders are skipped). Uploads to chats and websites can't be renamed afterwards: they keep the name they were pasted with. The app in front is passed to the model only as a hint, never added to the name; names never just repeat a file name or a quoted line shown on screen. Screenshots are recognised by the "Screenshot" tag macOS writes into them, so other copied images are left alone, and the clipboard is only updated if nothing else was copied in the meantime. The named copies live in `~/Library/Caches/Pocket/Clipboard Screenshots` for a day (the newest 100 at most). This needs no folder access. Turn it off with **Name clipboard screenshots**.
- **Renaming is off by default.** Files keep the names macOS gave them and the suggestion is shown instead, because a rename breaks anything that already points at the file. Turn on **Rename new screenshots** to rename them within seconds of being taken: only screenshots under ten minutes old that still have their macOS name, never older ones, never files outside that folder, never over an existing file. **Restore Original Names** undoes every rename.
- **Search** the words inside screenshots, what they show and their names, accents optional (`kluda` finds `kļūda`). Grid or list, newest first, with Quick Look (Space), Copy Image, Copy Text, Show in Finder, drag and drop, and Move to Trash after asking.
- **Black Out…** opens a screenshot in Blackout and **Mark Up in Sketch** puts it on a new Sketch page. Both leave the screenshot itself unchanged.
- Screenshots that were already there are read only if you say so, and keep their names. **Pause** stops everything; the index (in Application Support, readable only by you) can be rebuilt or cleared at any time.

Vision has no Latvian model, so Latvian text is read with the closest Latin-script models: words are found, though some accents may be lost. Search ignores accents either way. If your screenshots go to the clipboard instead of a folder, there's nothing to read: Pocket says so and how to change it.

### Lock Keyboard

Blocks keyboard and media keys for two minutes while the mouse keeps working. It unlocks when any of these happens:
- you press **Unlock** or close the window
- the Mac goes to sleep
- Pocket quits
- macOS disables the event tap

It is a cleaning aid, not a security lock, and needs Accessibility permission.

### Clean Copied Text

A menu toggle that removes formatting in the background. Copy styled text from a web page, email or document, and it pastes as plain text everywhere. It also removes invisible clutter: non-breaking spaces become normal spaces, and zero-width spaces and soft hyphens are dropped.

It only acts on copies that carry formatting, and leaves these alone:
- copies that include files or images
- password managers' copies (anything marked private, per [nspasteboard.org](http://nspasteboard.org))
- copies from apps whose content needs its structure: Numbers, Keynote, Excel, PowerPoint, Figma, Sketch and Passwords

Whatever is on the clipboard when you turn it on is left as it is. If macOS asks whether Pocket may paste from other apps, allow it. You can change this later in System Settings › Privacy & Security › Paste from Other Apps.

## Requirements

| Needed for | Requirement |
| --- | --- |
| Everything | macOS 26 |
| Download | Python 3.10 or newer, such as Homebrew's `python3` (the built-in 3.9 is too old). Its packages are bundled. |
| Download (YouTube) | Node.js on the usual paths |
| Convert (audio and video) | FFmpeg, if installed (`brew install ffmpeg`). Without it, these jobs fall back to the bundled converter. |

Tools are looked up in `/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin`, `/usr/bin` and `PATH`.

## Building

First-time setup:

```bash
scripts/vendor-python.sh
```

```bash
(cd ConverterSource && bun install && bun node_modules/vite/bin/vite.js build)
```

These install the pinned Python packages into `vendor/python` and build the converter into `ConverterSource/dist`.

Then build and sign `Pocket.app`:

```bash
./build.sh
```

`build.sh` checks its inputs and names any missing step. You can also open `Package.swift` in Xcode.

The app is ad-hoc signed for local use and is not notarised for distribution.

To regenerate the converter's format cache, `ConverterSource/public/cache.json`, run `bun run cache:build` (this needs puppeteer). The file is committed, so normal builds don't need it.

## Architecture

Pocket is a Swift package with four modules.

| Path | Responsibility |
| --- | --- |
| `Sources/Pocket/` | The app: the menu bar item, windows and SwiftUI views, with one folder per feature |
| `Sources/PocketCore/` | UI-free logic: redaction, native conversion, download requests, lyrics parsing, speed testing, clipboard cleaning, tool lookup |
| `Sources/PocketSketch/` | Sketch: the document model, a perfect-freehand port, the renderer, arrows, the editor, the canvas view, export |
| `Sources/PocketWeb/` | Serves the bundled converter to WebKit under `pocket://app/…` and drives it |
| `Resources/download.py` | The downloader (yt-dlp and gallery-dl), driven by a JSON request on stdin |
| `ConverterSource/` | The p2r3 converter, with Pocket's bridge in `src/pocket.ts` |
| `Tests/` | Swift unit and integration tests, plus `test_download.py` |

How the pieces fit together:

- **Sketch is fully native.** A single AppKit view renders with Core Graphics. The same display list produces the screen image, PNG, PDF and SVG, so exports match what you see exactly.
- **The converter runs in an off-screen web view, with no local server.** Pages load through a custom WebKit URL scheme. Input is fetched from `pocket://app/input/…`, and results are posted back as raw bytes to `pocket://app/output/…`.
- **Python is used only for downloading.** The app sends a typed `DownloadRequest` as JSON and receives `{"path"}` or `{"error"}`.
- **Speed Test runs `networkQuality` in a pseudo-terminal.** The tool only prints live progress to a terminal. Final figures are read from its JSON output.

## Testing

```bash
swift test
```

```bash
python3 -m unittest discover -s Tests
```

The Swift suite covers:
- **Redaction:** text, annotation and metadata removal, rotated pages, exact pixel edges, preserved originals, locked PDFs.
- **Conversion:** no overwrites, alpha flattening, cleanup after FFmpeg failures.
- **Download:** link validation and subprocess pipe handling.
- **Lyrics:** LRC parsing and track matching.
- **Clean Copied Text:** formatting removal on a private pasteboard, invisible-character cleanup, and every skip rule (images, files, password managers, excluded apps).
- **Speed Test:** progress parsing and result building, plus the runner driven by a fake `networkQuality` (no network needed).
- **Screenshots:** clipboard screenshots (recognised only by macOS's screenshot tag, image data kept byte for byte, a named file added, never replacing a later copy, cleanup by age and count, and a live run that pastes a real `screencapture -c` into WebKit when `POCKET_LIVE_CLIPBOARD` is set), pictures without text (shapes, an unlabelled chart, a made-up window) named from what they show with the model and from the app or date without it, model names checked against the text and description, descriptions cleaned of identifiers, older indexes gaining searchable descriptions, name slugs (Latvian accents, Cyrillic), the naming fallbacks, grounding of model names, macOS screenshot names and dates, collisions, waiting for a file to finish writing, renaming and restoring, the search index, the folder watcher service with fake readers, and the window driven against synthetic screenshots.
- **Mac Check:** `ps` parsing, helper-to-app grouping, the one-sentence rules, battery health, startup items, folder sizing (including folders it can't read), and the window in every state.
- **Sketch:**
  - the freehand engine matches the reference perfect-freehand output to 1e-6
  - rendering in every format and theme
  - editing: undo, snapping, resize, rotate, partial erase, arrow binding, groups, align, text, find
  - autosave recovery
  - the canvas driven by synthesized mouse, keyboard and scroll events
- **Window layout:** every window fits its content at its minimum size.

`PocketWebTests` loads the real built converter through the URL scheme. These tests skip themselves if the converter hasn't been built.

## Privacy

Pocket has no accounts, analytics or telemetry. It talks to the network only when you use a feature that needs it:

| Feature | What is sent, and where |
| --- | --- |
| Download | The link you paste, to the site it points to |
| Lyrics | Song metadata only, to [LRCLIB](https://lrclib.net) |
| Speed Test | Test traffic to Apple's `networkQuality` servers |
| Mac Check | Nothing: it reads processes, sensors and folder sizes locally |
| Screenshots | Nothing: text recognition and naming run on the Mac |
| Convert, Blackout, Sketch, Clean Copied Text | Nothing: all processing is local |

## Third-party software

| Component | Licence | Used for |
| --- | --- | --- |
| [p2r3/convert](https://github.com/p2r3/convert) | GPL-2.0 | Convert's general-purpose engine |
| [perfect-freehand](https://github.com/steveruizok/perfect-freehand) | MIT | Ported to Swift for Sketch's strokes |
| [Caveat Brush](https://fonts.google.com/specimen/Caveat+Brush) | SIL OFL 1.1 | Sketch's hand-drawn font |
| [Lyrisland](https://github.com/EurFelux/Lyrisland) | GPL-3.0 | The Lyrics integration |
| [yt-dlp](https://github.com/yt-dlp/yt-dlp), [gallery-dl](https://github.com/mikf/gallery-dl) | Unlicense, GPL-2.0 | Downloading |

Licence texts are in [`Licenses/`](Licenses) and [`ConverterSource/LICENSE`](ConverterSource/LICENSE).
