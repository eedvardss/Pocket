# Pocket

A macOS menu bar app with small everyday utilities: **Download**, **Blackout**, **Convert**, **Sketch**, **Lyrics**, **Speed Test** and **Lock Keyboard**.

Native AppKit/SwiftUI for macOS 26, with Liquid Glass windows and controls. Standard Edit-menu shortcuts (copy, paste, undo…) work in every window.

## Features

- **Download**: paste a YouTube, X or Instagram link and press Save. The ⋯ menu chooses **Video** or **Pictures** (post images, or a YouTube video’s thumbnail), the video quality cap (Best, 2160p … 480p) and the save folder. These choices are remembered. The saved file is shown in Finder. No browser cookies or sign-ins are used, so links that need an account may fail.
- **Blackout**: open or paste (⌘V) an image, PDF, copied file or direct image link, drag rectangles over what to hide, then save a copy. Redaction is destructive: every page is flattened to pixels (216 DPI for PDFs) with the boxes burned in, and a new file is written. Text, annotations, links, attachments and metadata are not copied, and the export is re-checked for leftover text before it’s kept. The original is never modified. Exported PDFs have no selectable text.
- **Convert**: choose a file and type or pick an output extension. Images go through ImageIO and audio/video through FFmpeg (hardware H.264). Everything else goes to the bundled [p2r3/convert](https://github.com/p2r3/convert) engine, which knows hundreds of formats. Existing files are never overwritten. A listed format isn’t a guarantee that every input has a path to it.
- **Sketch**: a native infinite canvas. It has:
  - **Pen and highlighter**: pressure from tablets, speed-simulated pressure for mouse and trackpad.
  - **Shapes**: rectangle, ellipse, diamond and triangle, with text inside. Plus sticky notes, rich text (⌘B/⌘I/⌘U) and images (paste, drag in or insert).
  - **Arrows and lines**: they attach to shapes and follow them, with straight, curved (drag the middle) and elbow routing and six arrowhead styles.
  - **Eraser**: whole-shape, or partial (cuts strokes).
  - **Styles**: hand-drawn, solid, dashed and dotted lines, four fills, four fonts, opacity.
  - **Editing**: select, move, resize and rotate with snapping guides, group, lock, align, distribute, flip and reorder.
  - **Canvas**: multiple pages, find (⌘F), dot grid with optional snapping, dark mode.
  - **Export**: PNG, SVG and vector PDF, plus copy as PNG.

  The drawing autosaves to `~/Library/Application Support/Pocket/Sketch/`, with rolling backups. A drawing from the old tldraw-based Sketch is imported automatically on first open, and the old file is left untouched. Press **?** for shortcuts. See `docs/SKETCH.md` for the research behind it.
- **Lyrics**: a floating Spotify lyrics overlay with three sizes, playback controls and ±0.5 s timing. Only song metadata is sent, and only to LRCLIB. See `LYRICS-REVIEW.md`.
- **Speed Test**: measures download, upload, responsiveness (with Apple's Low/Medium/High rating) and idle latency, with live figures while it runs. It uses macOS's built-in `networkQuality` and Apple's servers, so there's no third-party service or account. Choose download and upload together (the default), one at a time, or just one direction. The last 10 results are kept, and each test shows how much data it used.
- **Lock Keyboard**: blocks keyboard and media keys for two minutes so you can clean the keyboard. The mouse keeps working. It unlocks on Unlock, on closing the window, before sleep, when Pocket quits, or if macOS disables the event tap. It’s a cleaning aid, not a security lock. It needs Accessibility permission.

## Requirements

- macOS 26.
- **Download** needs Python 3.10 or newer (Homebrew’s `python3` works; macOS’s built-in 3.9 doesn’t). Its packages are bundled and work with any 3.10+ version, so Python upgrades don’t break it. YouTube also needs Node (`node` anywhere on the usual paths).
- **Convert** uses FFmpeg for audio/video when it’s installed (`brew install ffmpeg`). Without it, those jobs fall back to the bundled converter.

Tools are found in `/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin`, `/usr/bin` and `PATH`.

## Project layout

| Path | What it is |
| --- | --- |
| `Sources/Pocket/` | The app: menu, windows and SwiftUI views, one folder per feature |
| `Sources/PocketCore/` | UI-free logic: redaction, native conversion, download requests, lyrics parsing, tool lookup |
| `Sources/PocketSketch/` | Sketch: document model, perfect-freehand port, renderer, arrows, editor, canvas view, export, tldraw import |
| `Sources/PocketWeb/` | Serves the bundled converter page to WebKit under `pocket://app/…` and drives it |
| `Resources/download.py` | The downloader (yt-dlp / gallery-dl), called with a JSON request on stdin |
| `Resources/Fonts/` | Caveat Brush, Sketch's hand-drawn font (SIL OFL) |
| `ConverterSource/` | The p2r3 converter (GPL-2.0) with Pocket’s bridge in `src/pocket.ts` |
| `Tests/` | Swift unit and integration tests, plus `test_download.py` |
| `requirements.txt` | Pinned Python packages for Download |

How the pieces talk:

- **Python** is used only for downloading. The app sends a typed `DownloadRequest` as JSON and gets back `{"path"}` or `{"error"}`.
- **Sketch** is all native: one AppKit view draws with Core Graphics. The same drawing operations produce the screen, PNG, PDF and SVG, so exports match what you see.
- **The converter** is a web page served from inside the app through a WebKit URL scheme. There’s no local web server. The converter runs in an off-screen web view. It fetches its input from `pocket://app/input/…` and posts results back as raw bytes to `pocket://app/output/…`, so nothing is base64-encoded.

## Building

```bash
scripts/vendor-python.sh                                   # once: pinned Python packages → vendor/python
(cd ConverterSource && bun install && bun node_modules/vite/bin/vite.js build)   # once: converter → ConverterSource/dist
./build.sh                                                 # Swift build + assemble and sign Pocket.app
```

`build.sh` checks that these exist and tells you which step is missing. You can also open `Package.swift` in Xcode.

The converter’s format cache, `ConverterSource/public/cache.json`, is generated with `bun run cache:build` (it needs puppeteer). It’s kept in git so normal builds don’t need that step.

The build is ad-hoc signed for local use, not notarised for distribution.

## Testing

```bash
swift test
```

```bash
python3 -m unittest discover -s Tests
```

The Swift tests cover:
- PDF and PNG redaction (text, annotations and metadata removed; rotated pages; exact pixel edges; originals preserved; locked PDFs)
- Native conversion (never overwrites, alpha flattening, FFmpeg failure cleanup)
- Download link validation
- LRC parsing and lyrics matching
- Clipboard reading
- Subprocess pipe handling
- Speed test progress parsing and results, plus the runner driven by a fake `networkQuality` (no network needed)
- Sketch:
  - the freehand engine matches the original perfect-freehand output to 1e-6
  - tldraw import
  - rendering in every format and theme
  - dashes and the hand-drawn style
  - editing (undo, snapping, resize, rotate, partial erase, arrow binding, duplicate, groups, align, text, find)
  - autosave recovery
  - the canvas view driven by synthesized mouse, keyboard and scroll events

The `PocketWebTests` integration tests load the real built converter through the URL scheme. They run a conversion, check error reporting, and check that files can’t be read from outside the page folder. They skip themselves if the converter isn’t built.

Optional checks against a copy of an old tldraw drawing:

```bash
POCKET_TLDRAW_SAMPLE=/path/to/sketch-copy.json POCKET_RENDER_OUT=/tmp/out swift test --filter MigrationTests
```
