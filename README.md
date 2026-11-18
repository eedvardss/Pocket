# Pocket

Open `Pocket.app`. Its menu bar icon contains **Download**, **Blackout**, **Convert**, **Organise Downloads**, and **Sort Notes**.

Native AppKit interface for macOS 26, using `NSGlassEffectView` and `.glass` button bezels. Standard Edit-menu shortcuts support paste, copy, cut, select all, undo, and redo.

## Behaviour

- Download: YouTube video/thumbnail; X and Instagram video/images. Paste a link and press Save. The ellipsis menu holds quality (Best, 2160p, 1440p, 1080p, 720p, 480p) and the save folder; preferences persist. Resolution choices cap the downloaded height at the selected value, choosing the best available stream within that limit. No browser sign-in or cookies are used. Links requiring authentication may fail.
- Blackout: a SwiftUI glass interface shows only Open when empty. Open or paste an image, PDF data, or copied file with Command-V. The window fits the loaded page; navigation appears for multipage PDFs. Draw rectangles, undo if needed, save a copy. Images export as clean PNGs. PDFs export as new, image-only PDFs at 216 DPI: covered pixels are replaced and original text, annotations, attachments and metadata are not copied. Original files remain intact. Exported PDFs lose selectable text.
- Convert: choose a file and type/select the output extension. Native image tools and hardware-assisted FFmpeg cover common jobs. The locally bundled p2r3 engine handles additional formats. A listed format is not a guarantee that every input has a meaningful conversion path to it.
- Organisers: each action saves and resumes its own Codex session without opening a Codex window. Existing Codex sign-in is used. These sessions may appear in Codex history. Downloads moves new top-level files into categories, skips recent/partial files, and never replaces existing files. Notes moves notes within the same account, leaves body/attachments unchanged, and excludes locked/shared notes and shared destinations. macOS may request Notes automation permission on first use.
- Organiser session IDs, results and move journals live in `~/Library/Application Support/Pocket/{downloads,notes}`. Notes text is sent to Codex to classify it. The app applies a validated plan; Codex itself runs read-only with unrelated plugins disabled.

## This Mac's dependencies

Python at `/opt/homebrew/bin/python3`, FFmpeg at `/opt/homebrew/bin/ffmpeg`, Node at `~/.local/bin/node`, and the Codex binary in `/Applications/ChatGPT.app/Contents/Resources/codex`. Python packages and converter assets are bundled. This development build is ad-hoc signed for local use, not notarised for distribution.

## Sources and rebuilding

`Sources/` is the Swift app, `Resources/` contains local workers, and `ConverterSource/` contains the modified converter and its GPL-2.0 license. Changes add the native bridge, compact fallback page, cached format loading, and background-compatible conversion scheduling. Upstream: https://github.com/p2r3/convert

`build.sh` rebuilds against the dependency staging folders in this task's `work/` directory. To rebuild the converter independently: install Bun, run `bun install` in `ConverterSource`, then `bun node_modules/vite/bin/vite.js build`. Its submodule sources are included.

Tests cover destructive redaction, rotated PDF pages, metadata removal, original preservation, conversion filename collisions, and organiser plan validation. The persistent Codex resume path was checked with synthetic filenames. No real Downloads or Notes organisation was triggered during development.

### Sketch

Sketch embeds the MIT-licensed `@tldraw/tldraw` 1.29.2 in a native WebKit window. All editor assets ship in Pocket. Drawing changes are saved atomically to `~/Library/Application Support/Pocket/sketch.json` and restored when Sketch opens. Native SwiftUI Liquid Glass toolbars control the embedded tldraw canvas. The web toolbars, multiplayer menu, and help/promotional menus are hidden. File import and export use macOS file panels. No account or current-SDK license key is needed for this pinned version. Its license is bundled as `TLDRAW-LICENSE`.

Rebuild the editor with `cd SketchSource && npm ci && npm run build`, then run `../build.sh`.

### Lock Keyboard

Choose **Lock Keyboard** from Pocket’s menu. Enable Pocket in macOS Accessibility settings when prompted, then choose the command again. Keyboard and media-key events are suppressed through a session event tap; mouse/trackpad input remains available. Click the floating **Unlock** button or close its window to unlock. It also unlocks after two minutes, before sleep, or when Pocket exits. A disabled event tap fails open. Hardware power/Touch ID actions and system-reserved keys may still work; this is a cleaning utility, not a security lock.

### Lyrics

Choose **Lyrics** to toggle the floating Spotify lyrics overlay. Allow Pocket to control Spotify in macOS Automation when prompted. Playback information is read locally; song metadata is sent only to LRCLIB to find synced lyrics. Closing the overlay stops polling. Playback controls and ±0.5-second timing adjustment are included. The feature uses Apple frameworks directly, without the upstream app or shortcut dependency. See `LYRICS-REVIEW.md` for provenance, network boundaries, licensing and verification limits.
