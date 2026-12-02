<div align="center">

# Pocket

**Small everyday tools for macOS, one click away in the menu bar.**

I made Pocket as my personal toolbox: the tools I reach for regularly, in one place.<br>
I didn't want to hand my files and data to sketchy third-party websites, so everything runs locally on the Mac.

![macOS 26](https://img.shields.io/badge/macOS-26-black?logo=apple)
![Swift 6.2](https://img.shields.io/badge/Swift-6.2-F05138?logo=swift&logoColor=white)
![SwiftUI + AppKit](https://img.shields.io/badge/UI-SwiftUI%20%2B%20AppKit-0A84FF)

<img src="docs/images/menu.jpg" width="300" alt="Pocket's menu: Download, Blackout, Convert, Compress, Sketch, Lyrics, Speed Test, Mac Check, Screenshots, Photo Editor, Beautify, PDF, Remove Background, Color Picker and Time Zones, then Lock Keyboard, Clean Copied Text, Clean Copied Links and Quit Pocket">

No Dock icon and no main window: click the icon, pick a tool, and it opens in its own small window.<br>
Start typing to find one. "zip" finds Compress, "colour" Color Picker, "clock" Time Zones.

</div>

---

## Tools

<table>
<tr>
<td width="50%" valign="top">
<img src="docs/images/download.jpg" alt="Download with a YouTube link pasted, offering Download Video, Download Thumbnail and Save To"><br>
<b>Download</b>: save videos and pictures from YouTube, X and Instagram links.
</td>
<td width="50%" valign="top">
<img src="docs/images/convert.jpg" alt="Convert with a .mov file chosen and formats suggested as you type"><br>
<b>Convert</b>: turn a file into hundreds of other formats.
</td>
</tr>
<tr>
<td valign="top">
<img src="docs/images/compress.jpg" alt="Compress after a run: a photo and a clip each 74% smaller, a PDF already as small as it gets"><br>
<b>Compress</b>: smaller copies of photos, PDFs, videos and sound, or one zip.
</td>
<td valign="top">
<img src="docs/images/screenshots.jpg" alt="Screenshots listing four screenshots by their new names, such as lemon-pasta-two and boarding-pass"><br>
<b>Screenshots</b>: names your screenshots by what's in them and finds any of them by its words.
</td>
</tr>
<tr>
<td valign="top">
<img src="docs/images/beautify.jpg" alt="Beautify with a screenshot previewed on a dark glowing backdrop, backdrop swatches and Padding, Size, Corners and Shadow underneath, then Copy and Save"><br>
<b>Beautify</b>: put a screenshot on a backdrop with room around it, rounded corners and a soft shadow, ready to share.
</td>
<td valign="top">
<img src="docs/images/beautify-result.jpg" alt="A screenshot of a calendar app, beautified: rounded corners and a shadow on a dark purple and blue backdrop"><br>
What it makes: copy it straight into a chat, a post or a slide, or save it as a PNG.
</td>
</tr>
</table>

<img src="docs/images/photo-editor.jpg" alt="Photo Editor with a landscape open and the Filters panel showing previews such as Cinematic, Warm, Noir and Film">

**Photo Editor**: crop, straighten, adjust and filter photos; add text, shapes, arrows and drawings; redact, pixelate and highlight; work in layers.

<img src="docs/images/pdf.jpg" alt="PDF showing a six-page report as page thumbnails, with the When Saving options for page numbers, watermark, password and compression">

**PDF**: merge, split, reorder, turn, number, watermark, protect and compress PDFs in one window, read them like a viewer, and make scanned pages' text selectable.

<img src="docs/images/sketch.jpg" alt="Sketch with a hand-drawn Saturday plan: boxes, a decision diamond, arrows labelled yes and no, a sticky note and a doodled sun">

**Sketch**: an infinite canvas for drawings, diagrams and notes.

<table>
<tr>
<td width="50%" valign="top">
<img src="docs/images/remove-background.jpg" alt="Remove Background showing a parrot cut out on a transparent background, with Save as PNG, Copy and Edit in Photo Editor"><br>
<b>Remove Background</b>: cut the subject out of any picture.
</td>
<td width="50%" valign="top">
<img src="docs/images/color-picker.jpg" alt="Color Picker showing #FF3366 with its HEX, RGB, HSL, OKLCH and SwiftUI codes, its contrast, and lists of copied and picked colours"><br>
<b>Color Picker</b>: pick colours from the screen, copy them in any format, and keep every colour picked or copied.
</td>
</tr>
<tr>
<td valign="top">
<img src="docs/images/time-zones.jpg" alt="Time Zones with 3pm tokyo typed, showing that time in Los Angeles, London, New York and Tokyo"><br>
<b>Time Zones</b>: your cities' times now, or at any time you type, like "3pm tokyo".
</td>
<td valign="top">
<img src="docs/images/mac-check.jpg" alt="Mac Check saying Xcode is using about 2.9 cores, with the busiest apps and Find Big Stuff below"><br>
<b>Mac Check</b>: why your Mac is hot, slow or noisy, in one sentence, and what fills the disk.
</td>
</tr>
<tr>
<td valign="top">
<img src="docs/images/blackout.jpg" alt="Blackout with an invoice open and the customer's name covered by a black box"><br>
<b>Blackout</b>: black out parts of images and PDFs, saved as a flattened copy with nothing left underneath.
</td>
<td valign="top">
<img src="docs/images/lyrics.jpg" alt="The Lyrics overlay hanging from the top of the screen, highlighting the current line of a song"><br>
<b>Lyrics</b>: synced lyrics for whatever Spotify is playing, hanging from the top of the screen.
<br><br>
<img src="docs/images/speed-test.jpg" alt="Speed Test result: 239 Mbps down, 59.9 Mbps up, 31 ms"><br>
<b>Speed Test</b>: download, upload and responsiveness, with Apple's own test.
<br><br>
<img src="docs/images/lock-keyboard.jpg" alt="The Keyboard locked bar with an Unlock button"><br>
<b>Lock Keyboard</b>: blocks the keyboard for two minutes while you clean it.
</td>
</tr>
</table>

**Clean Copied Text** and **Clean Copied Links** are switches in the menu. One strips fonts, colours and formatting from text as you copy it; the other takes tracking (`utm_`, `fbclid`, share codes) out of links.

Every option and shortcut is in **[docs/TOOLS.md](docs/TOOLS.md)**.

## Use Pocket from AI assistants

Pocket comes with an [MCP](https://modelcontextprotocol.io) server, so Claude Code, Codex, Cursor and other assistants can use its
tools too, on your Mac, without Pocket even being open:

| Tool | What it does |
| --- | --- |
| `beautify` | A screenshot on a backdrop with padding, rounded corners and a shadow (every option of the window) |
| `remove_background` | Cuts out the subject, as a transparent PNG |
| `compress`, `zip` | Smaller photos, PDFs, videos and sound; a zip of anything |
| `convert` | Pictures between formats; video and sound with FFmpeg |
| `pdf_merge`, `pdf_split`, `pdf_text`, `pdf_make_searchable` | Join, split and read PDFs; make scans' text selectable |
| `recognize_text` | The text in a picture |
| `search_screenshots` | Your screenshots, found by the words in them |
| `clean_links`, `convert_color`, `convert_time` | Tracking out of links; colours in every format; a time in your cities |
| `mac_check` | Why your Mac is hot, slow or noisy |

Tools only ever add new files next to the originals and never overwrite anything. To connect it:

```bash
claude mcp add --scope user pocket -- /Applications/Pocket.app/Contents/MacOS/pocket-mcp   # Claude Code
codex mcp add pocket -- /Applications/Pocket.app/Contents/MacOS/pocket-mcp                  # Codex
```

Other assistants take the same command, `Pocket.app/Contents/MacOS/pocket-mcp`, as a stdio server.

## Install

You'll need macOS 26 and Xcode 26, plus Python 3.10 or newer and [Bun](https://bun.sh) for the first build:

```bash
scripts/vendor-python.sh
(cd ConverterSource && bun install && bun node_modules/vite/bin/vite.js build)
./build.sh
```

Move `Pocket.app` to `/Applications` and open it. The icon appears in the menu bar. The app is ad-hoc signed for your own Mac, not notarised.

Some tools use what's already on your Mac:

| Tool | Needs |
| --- | --- |
| Download | Python 3.10 or newer (Homebrew's `python3`; the built-in 3.9 is too old), and Node.js for YouTube |
| Convert, Compress (audio and video) | FFmpeg if installed (`brew install ffmpeg`); otherwise macOS's own encoders or the bundled converter |

Building, the code's layout and the tests are in **[docs/DEVELOPMENT.md](docs/DEVELOPMENT.md)**.

## Privacy

No accounts, analytics or telemetry. Pocket only goes online when a tool needs to:

| Tool | What's sent, and where |
| --- | --- |
| Download | The link you paste, to the site it points to |
| Lyrics | The song's name and artist, to [LRCLIB](https://lrclib.net) |
| Speed Test | Test traffic to Apple's `networkQuality` servers |
| Everything else | Nothing: it all runs on your Mac |

## Licence

Pocket is free software under the [GNU General Public License v3.0](LICENSE): you can use, change and share it, and
anything you share that's built from it must be shared under the same licence, with its source.

## Third-party software

| Component | Licence | Used for |
| --- | --- | --- |
| [p2r3/convert](https://github.com/p2r3/convert) | GPL-2.0 | Convert's general-purpose engine |
| [perfect-freehand](https://github.com/steveruizok/perfect-freehand) | MIT | Ported to Swift for Sketch's strokes |
| [Caveat Brush](https://fonts.google.com/specimen/Caveat+Brush) | SIL OFL 1.1 | Sketch's hand-drawn font |
| [Lyrisland](https://github.com/EurFelux/Lyrisland) | GPL-3.0 | The Lyrics integration |
| [yt-dlp](https://github.com/yt-dlp/yt-dlp), [gallery-dl](https://github.com/mikf/gallery-dl) | Unlicense, GPL-2.0 | Downloading |
| Their Python dependencies (requests, urllib3, certifi, mutagen and others) | MIT, BSD, Apache-2.0, MPL-2.0, GPL-2.0+ | Downloading |

Licence texts are in [`Licenses/`](Licenses) and [`ConverterSource/LICENSE`](ConverterSource/LICENSE). The app carries all of them,
including each bundled Python package's own licence files.
