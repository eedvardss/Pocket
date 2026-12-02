<div align="center">

# Pocket

**A native macOS menu bar app with small everyday utilities.**

Download media, redact documents, convert and compress files, sketch ideas, edit photos, follow lyrics, test your connection and copy text without its formatting, all from one icon in the menu bar.

![macOS 26](https://img.shields.io/badge/macOS-26-black?logo=apple)
![Swift 6.2](https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white)
![SwiftUI + AppKit](https://img.shields.io/badge/UI-SwiftUI%20%2B%20AppKit-0A84FF)

<img src="docs/images/speed-test.png" width="360" alt="Pocket's Speed Test window: a speedometer showing 239 Mbps download, with download, upload, ping and responsiveness below">

</div>

---

## Contents

- [Using Pocket](#using-pocket)
- [Features](#features)
- [Requirements](#requirements)
- [Building](#building)
- [Architecture](#architecture)
- [Testing](#testing)
- [Privacy](#privacy)
- [Third-party software](#third-party-software)

## Using Pocket

Pocket lives only in the menu bar. There's no Dock icon and no main window. Click its icon to open the menu:

```text
 Download
 Blackout
 Convert
 Sketch
 Lyrics
 Speed Test
 ──────────────────
 Lock Keyboard
 Clean Copied Text   ✓
 ──────────────────
 Quit Pocket      ⌘Q
```

Each tool opens in its own small window. Close it when you're done, and Pocket goes back to staying out of the way. **Clean Copied Text** is a toggle: the checkmark shows when it's on.

## Features

| Tool | What it does |
| --- | --- |
| **Download** | Saves video or pictures from YouTube, X and Instagram links |
| **Blackout** | Redacts images and PDFs by burning boxes into a flattened copy |
| **Convert** | Converts between hundreds of file formats |
| **Compress** | Makes smaller copies of photos, PDFs, videos and sound, or zips anything |
| **Sketch** | An infinite canvas for freehand drawing, diagrams and notes |
| **Lyrics** | A floating, synced lyrics overlay for Spotify |
| **Speed Test** | Measures download, upload, latency and responsiveness |
| **Mac Check** | Says in one sentence why your Mac is hot, slow or noisy, and what fills the disk |
| **Screenshots** | Reads the text in new screenshots, suggests short names and finds any screenshot by the words in it |
| **PDF** | Merges, splits, reorders, turns, numbers, watermarks, protects, compresses and exports PDFs, all in one window |
| **Remove Background** | Cuts the subject out of a picture, leaving the background transparent |
| **Color Picker** | Picks colours from the screen, copies them as HEX, RGB, HSL, OKLCH or SwiftUI, and keeps every colour picked or copied |
| **Time Zones** | Your cities' times now, or at any time you type ("3pm tokyo") |
| **Photo Editor** | Crops, straightens, adjusts and filters photos; adds text, shapes, arrows, drawings and pictures; redacts, pixelates and highlights |
| **Lock Keyboard** | Blocks the keyboard for two minutes while you clean it |
| **Clean Copied Text** | Strips fonts, sizes, colours and links from text the moment you copy it |
| **Clean Copied Links** | Takes tracking (utm_, fbclid, share codes) out of links the moment you copy them |

Click the menu bar icon and start typing to find a tool by its name or by what it's for: "zip" finds Compress, "colour" Color Picker, "clock" Time Zones, "cutout" Remove Background. ↩ opens the best match, Delete takes back a letter and Esc clears the search before it closes the menu. The first nine rows keep their ⌘1…⌘9 shortcuts while you search.

Every window uses native Liquid Glass controls. The standard editing shortcuts (⌘C, ⌘V, ⌘Z and so on) work throughout.

<p align="center">
  <img src="docs/images/tools.jpg" width="900" alt="Three Pocket tools: Blackout with black boxes burned over the name, address and bank details on a sample invoice; the Lyrics overlay highlighting the current line; and the Keyboard locked window with an Unlock button">
</p>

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

### Compress

Choose files or folders (or drop them, or paste them with ⌘V after copying them in Finder), then pick how hard to squeeze: **Balanced**, **Smallest** or **Best Quality**. Each file gets a smaller copy next to it, named `photo-compressed.jpg` and so on; the original is never changed and nothing is overwritten. A copy that wouldn't be smaller isn't kept, and the window says so.

- **Photos** stay in their format (JPEG, HEIC, PNG) at a lower quality; Smallest also scales them to 2560 px on the long side. PNGs (screenshots) are reduced to a 256-colour palette, exactly when they have that few colours already, with gentle dithering otherwise; Best Quality never changes a pixel. Dates and camera details are kept, the location is removed.
- **PDFs** go through macOS's own Reduce File Size filter (Preview's), tuned per level: pictures inside are scaled to 300, 200 or 120 dpi and saved as JPEG, while text stays text.
- **Videos** are first checked: one that's already as lean as the chosen level would make it (a film at 2 Mbps HEVC, say) is left alone straight away, rather than re-encoded for hours for nothing. Otherwise they're re-encoded as HEVC with the Mac's hardware encoder: Best Quality at full size, Balanced up to 1080p, Smallest up to 720p (measured on the short side). With FFmpeg installed this reads nearly any video, MKV, WebM, AVI and HEVC that macOS won't open included, keeps AAC sound as it is, and tags the result so QuickTime and iPhones play it; without it, macOS's own export is used. Hover over the progress ring to cancel; nothing half-made is kept. **Sound** becomes AAC (M4A).
- **Zip** puts one item, or everything chosen, into a single .zip (as Finder's Compress does). Documents and other files can only be zipped.

Each result shows the size before and after; click it to show it in Finder or drag it out.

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

### Photo Editor

Open (⌘O), paste (⌘V) or drop a photo; any picture macOS can read opens, such as JPEG, PNG, HEIC, WebP or GIF. Screenshots' **Edit in Photo Editor** opens one straight away. The tools sit on the left, their settings on the right:

- **Crop & Rotate (C).** Free, Original, 1:1, 4:3, 3:2, 16:9, 4:5 and 9:16; rotate 90° either way, flip either way, straighten ±45° and correct perspective vertically and horizontally. The photo is enlarged just enough to keep filling the frame.
- **Adjust.** Exposure, brightness, contrast, highlights, shadows, saturation, vibrance, temperature, tint, sharpness, blur, vignette and grain. Double-click a slider's name to reset it.
- **Filters.** Cinematic, Warm, Cool, Vintage, Noir, Fade, Dramatic, Mono, Sepia, Film and Matte, previewed on your photo, each with an intensity slider.
- **Layers.** Text (T: six fonts, four weights, colour, alignment, italic, shadow, background and outline), rectangles (R) and ellipses (O) with fill and stroke, arrows (A), lines (L), brush (B) and an eraser (E) that rubs out brush strokes, and pictures added on top. **Redact (X)** covers part of the picture with a solid box, **Pixelate (P)** turns what's under it into blocks (the photo and any layers below) and **Highlight (H)** marks it like a highlighter pen; the three share one button on the rail. Every layer has opacity and rotation, and can be moved, resized, reordered, renamed, hidden, locked, duplicated (⌘D) and deleted. ⇧ keeps proportions and snaps lines to 45°; the arrow keys nudge.
- **Working with layers.** ⇧- or ⌘-click (in the list or on the photo) or drag out a box to select several; ⌘A selects all. Group them (⌘G, ⇧⌘G to ungroup): a group moves, hides, locks and fades as one, and ⌘-click picks one layer inside it. Merge layers into one picture (⌥⌘E, or Merge Down with one selected), rasterize text or shapes, set a blend mode (Multiply, Screen, Overlay and 13 more), align to each other or to the photo, and space three or more evenly. ⌘C and ⌘V copy and paste layers, ⌥-drag leaves a copy behind, ⌘] and ⌘[ move up and down the stack (⇧ to the front or back), 1 … 0 set opacity, and ⌥-clicking an eye shows only that layer. Moving snaps to the photo's edges and centre and to other layers, with guides (hold ⌘ to move freely). Layers rotate from the handle above them (⇧ for 15° steps) and stretch from their sides. Dropping a picture on the photo adds it as a layer.
- **Text and shapes.** Double-click text (or press Return) to type straight on the photo. Text has letter spacing and line height; rectangles can have rounded corners; lines and arrows can be dashed, and arrows can point both ways. Every colour has an eyedropper that picks from anywhere on screen.
- **Frame & Border.** A border or a Polaroid frame in any colour, and rounded corners.
- **View.** Zoom with ⌘+ and ⌘−, a pinch or ⌘-scroll, ⌘1 for actual size, ⌘0 to fit; hold Space to pan. Hold \\ (or the compare button) to see the photo without its adjustments and filter, and Tab hides the panels. In Crop, Esc puts everything back and the crop's size is shown; ratios can be turned portrait or landscape. Undo and redo cover every change.
- **Export (⌘E).** PNG, JPEG, HEIC, AVIF or TIFF, with quality, width and height and an estimated file size; save or copy. ⇧⌘C copies the finished picture straight away. macOS can read WebP but not write it.

Edits are saved as you go in `~/Library/Application Support/Pocket/Photo Editor/` (the newest 20 projects; the original file is copied there and never changed), and **Recent** in the start window carries on where you left off. Everything runs on the Mac with Core Image.

### PDF

Open (or drop, or paste from Finder) PDFs and pictures; more dropped in are added. Pictures become pages on A4 (US Letter where that's used).

- **Pages and Read.** Pages shows every page to arrange; **double-click a page** (or press Space) to read the document as one continuous scroll with selectable text, like any PDF viewer, and Esc to come back.
- **Arranging.** Click, ⇧-click for a run, ⌘-click to add, ⌘A for all; drag to reorder. Selecting pages brings up a small bar with what can be done to them: rotate (⌘L, ⌘R), duplicate (⌘D), insert a blank page, save them as their own PDF, read from there, delete (⌫). Undo covers everything.
- **Scanned PDFs.** When pages are only pictures of text, a banner offers **Make Text Selectable**: macOS reads each page (Swedish, English and 30 other languages, detected automatically) and lays the text over it invisibly, so it can be selected, copied and searched while the page looks exactly the same. The first time after Pocket is installed or updated, macOS takes a little while to get ready; Pocket starts that as soon as a scan is opened.
- **When Saving**, a short list on the side, each row saying how it's set: page numbers (five styles, six places, optional unnumbered cover; previewed on the thumbnails), a text watermark, a password to open or one that stops printing and copying (AES), compression, and the title and author.
- **Export menu:** Save Selected Pages, Split into Files (every N pages, or ranges such as `1-3, 5, 8-`), pages as PNG or JPEG at 150 or 300 dpi, and the text to a file or the clipboard.

Saving always makes a new file; the files you opened are never changed.

### Remove Background

Choose, drop or paste a picture: macOS's own subject lifting (the same as Photos' "lift subject") cuts out people, pets and objects; a logo or signature on a plain background has that colour taken away instead. Save it as a transparent PNG next to the original, copy it, crop it to the subject, or open it in Photo Editor. Photo Editor can also remove the background of any picture layer, or lift the photo's subject onto a layer of its own so the background behind it can be changed.

### Color Picker

**Pick from Screen** (or the eyedropper in the bar, ⌘P) samples any pixel and copies its HEX. The colour's HEX, RGB, HSL, OKLCH and SwiftUI codes are each one click (or ⌘1…) to copy, with its contrast on white and on black (WCAG AA/AAA). Type or paste any code into the bar to convert it. Every colour you pick is kept under **Picked**, and colour codes you copy anywhere (`#0A84FF`, `rgb(…)`, `hsl(…)`, `oklch(…)`) are collected under **Copied** with their swatches, newest first; click one to load it. Collecting copied colours needs Pocket to be allowed in System Settings › Privacy & Security › Paste from Other Apps; Pocket never reads a copy silently otherwise, and never keeps anything but colour codes.

### Time Zones

Your cities with their time now, the day and the difference from here. Type a time to see it everywhere: `3pm`, `9:30 tokyo`, `tomorrow noon in NYC` (nicknames and zones like SF, PST, CET and JST work). Type a place to add it. Click a city to copy "15:30 Tokyo, Wed 3 Dec"; right-click to reorder or remove.

### Clean Copied Links

A menu switch, like Clean Copied Text: links you copy lose their tracking (`utm_` tags, `fbclid`, `gclid` and other click IDs, YouTube and Spotify `si`, X share codes, Amazon `ref` paths, LinkedIn `trk`), and redirect links (Google, Facebook, Reddit) are unwrapped to where they go. Anything a page needs, such as a video's start time or a search, stays. Only plain copies (a link, or text with links) are touched, and only the tracking is cut out: every other character of the link stays exactly as it was. Formatted text, files and password managers' copies are left alone. Pocket reads copies only when it's allowed in System Settings › Privacy & Security › Paste from Other Apps, so macOS never asks on every copy.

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
| Convert, Compress, PDF, Remove Background, Color Picker, Time Zones, Blackout, Sketch, Photo Editor, Clean Copied Text, Clean Copied Links | Nothing: all processing is local |

## Third-party software

| Component | Licence | Used for |
| --- | --- | --- |
| [p2r3/convert](https://github.com/p2r3/convert) | GPL-2.0 | Convert's general-purpose engine |
| [perfect-freehand](https://github.com/steveruizok/perfect-freehand) | MIT | Ported to Swift for Sketch's strokes |
| [Caveat Brush](https://fonts.google.com/specimen/Caveat+Brush) | SIL OFL 1.1 | Sketch's hand-drawn font |
| [Lyrisland](https://github.com/EurFelux/Lyrisland) | GPL-3.0 | The Lyrics integration |
| [yt-dlp](https://github.com/yt-dlp/yt-dlp), [gallery-dl](https://github.com/mikf/gallery-dl) | Unlicense, GPL-2.0 | Downloading |

Licence texts are in [`Licenses/`](Licenses) and [`ConverterSource/LICENSE`](ConverterSource/LICENSE).
