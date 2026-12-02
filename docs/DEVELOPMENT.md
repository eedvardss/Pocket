# Developing Pocket

## Requirements

| Needed for | Requirement |
| --- | --- |
| Everything | macOS 26, Xcode 26 |
| First build | Python 3.10 or newer and [Bun](https://bun.sh) |
| Download | Python 3.10 or newer, such as Homebrew's `python3` (the built-in 3.9 is too old). Its packages are bundled. |
| Download (YouTube) | Node.js on the usual paths |
| Convert and Compress (audio and video) | FFmpeg, if installed (`brew install ffmpeg`). Without it, these jobs fall back to macOS's encoders or the bundled converter. |

Tools are looked up in `/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin`, `/usr/bin` and `PATH`.

## Building

**Quick start** (from a fresh clone, with Python 3.10+, [Bun](https://bun.sh) and Xcode 26 installed):

```bash
scripts/vendor-python.sh
(cd ConverterSource && bun install && bun node_modules/vite/bin/vite.js build)
./build.sh
```

Then move `Pocket.app` to `/Applications` and open it. The icon appears in the menu bar.

The steps in more detail. First-time setup:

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

Pocket is a Swift package with five modules.

| Path | Responsibility |
| --- | --- |
| `Sources/Pocket/` | The app: the menu bar item, windows and SwiftUI views, with one folder per feature |
| `Sources/PocketCore/` | UI-free logic: redaction, native conversion, compression, download requests, lyrics parsing, speed testing, clipboard cleaning, tool lookup |
| `Sources/PocketSketch/` | Sketch: the document model, a perfect-freehand port, the renderer, arrows, the editor, the canvas view, export |
| `Sources/PocketPhoto/` | Photo Editor: the document, the Core Image pipeline, layer drawing, the canvas, its panels and export |
| `Sources/PocketMCPServer/`, `Sources/PocketMCP/` | The MCP server (`pocket-mcp`): the protocol and Pocket's tools for AI assistants, and its command |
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
- **Compress:** every level makes JPEG, HEIC, PDF, video and sound smaller in order, originals untouched and nothing overwritten, screenshot PNGs exact to the byte, photo PNGs close on average, Smallest's size cap, PDF text kept as text, videos already lean left alone, HEVC that macOS can't read re-encoded through FFmpeg into a file QuickTime plays, cancelling mid-encode, files already small left alone, zips of one folder or several items holding the real contents, and the window's rows and results.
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
- **Photo Editor:** turns and flips carry the crop and every layer with the photo, straighten and perspective never leave gaps, each slider moves the picture the right way, every filter renders, frames, rounded corners and layers land where expected in the export, every writable format encodes, redactions cover, highlights tint without covering, pixelation blocks the photo and the layers below, groups keep together and pass blend modes through, merging and rasterizing keep the picture in place, align and distribute, copy and paste of grouped layers, cancelling a crop, older projects still opening, undo groups slider drags, projects round-trip, and the canvas driven by synthesized mouse and key events (drawing, resizing, rotating, brushing, erasing, cropping, nudging, typing on the photo, selecting several, snapping, ⌥-drag copies).
- **PDF:** scanned pages made searchable (Swedish and English text found where it is drawn, the page unchanged, pages with text left alone), merging, reordering and turning without touching the opened files, page numbers and watermarks stamped as text (turned pages redrawn upright), open and permissions passwords, title and author, ranges and splitting, pictures and text exported, pictures placed on paper.
- **Remove Background:** a real photo's subject lifted with transparent corners, ink on paper kept while the paper goes, and busy pictures refused.
- **Color Picker:** every code format read and written (round-tripping), contrast ratios, and the copied-colour history (no duplicates, Pocket's own copies skipped, kept between launches).
- **Time Zones:** places by city, nickname and abbreviation, times like "tomorrow noon in New York", offsets including half hours, and saved cities.
- **Clean Copied Links:** trackers removed and everything else kept, site-specific share codes, redirects unwrapped, links inside text, and only plain, non-private copies touched.
- **MCP server:** the handshake and tool list (every tool's arguments described), mistakes returned as readable errors, Beautify writing a new picture and never overwriting, PDFs merged, split and read, text read from a picture, pictures converted, links, colours and times, compressing and zipping.
- **Window layout:** every window fits its content at its minimum size.

`PocketWebTests` loads the real built converter through the URL scheme. These tests skip themselves if the converter hasn't been built.


## README pictures

The pictures in `docs/images` are rendered offscreen from made-up content, on a backdrop drawn in code, so no window
appears and nothing personal can end up in them:

```bash
TZ=America/Los_Angeles POCKET_README_OUT=/tmp/readme POCKET_README_CAPTURES=/tmp/captures swift test
```

Each tool's chosen state is written to `/tmp/readme/<tool>.png` (see `readme:` in the design renders and
`Tests/PocketAppTests/ReadmeShots.swift`). Sketch writes its window to `/tmp/captures`. Photo Editor and PDF are
real windows: open the debug build with `--photo <picture>` (and `POCKET_PHOTO_TOOL=filters`) or `--pdf <file>`,
capture the window with `screencapture -o -l <window id>` into `/tmp/captures/photo-editor.png` or `pdf.png`, and run
the tests again to put them on the backdrop. The pictures are then saved as JPEG, at most 1600 pixels wide.
