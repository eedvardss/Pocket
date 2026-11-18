# Sketch: native design brief

Sketch replaces the embedded tldraw 1.x web app with a native AppKit canvas. This brief records what the native version does and why. It draws on four sources:
- the source code of tldraw (current main), Excalidraw, perfect-freehand and rough.js
- the native Mac apps Pangea, ItsPaint, Napkin and ExcalidrawZ
- user feedback from about 1,000 GitHub issues and discussions across tldraw, Excalidraw and ExcalidrawZ
- Hacker News threads and Apple Freeform reviews

## What users ask for most (and what Sketch does about it)

| Demand (evidence) | Sketch |
| --- | --- |
| Thinner pens; stroke width that scales with the shape (EX #3693, 99 reactions) | Extra-small size; resizing a stroke scales its width |
| Partial erasing, not whole strokes (EX #5166, #2052, #9199) | Eraser has *Whole* and *Partial* modes; partial splits strokes. Neither tldraw nor Excalidraw does this |
| Predictable arrow binding that can be overridden (EX #4797, Freeform connectors) | Arrows attach when released over a shape; ⌘ while dragging stops attaching; ⌥ attaches to the exact point |
| Elbow and curved arrows, arrowhead choice (TL #4305, EX #616, #6712) | Straight, curved (drag the middle handle) and elbow arrows; arrow, triangle, dot, bar and diamond heads at both ends |
| Type into shapes, labels on arrows (EX #1010, #5010) | Double-click any shape or arrow to type a label |
| Rich text (EX #5138, #1126) | Text is rich: ⌘B, ⌘I, ⌘U and strikethrough on selected words |
| Grid without forced snapping (EX #6773, #4945) | Dot grid and grid snapping are separate toggles |
| Snapping with guides (EX #263) | Alignment guides to other shapes' edges and centres; hold ⌘ to suspend |
| Export: PNG, SVG, PDF (EX #1800) | PNG (1×/2×/3×, optional transparency), SVG and true vector PDF; copy a selection as PNG |
| Never lose work (EX #2733, XZ #39) | Atomic autosave on every change plus rolling backups, corrupt-file recovery |
| Fast with big drawings (EX #7280, Freeform hangs) | Cached paths per shape, only on-screen shapes drawn, live stroke redraws only its own area |
| Trackpad pan, pinch zoom, wheel zoom at cursor (EX #5515) | Two-finger scroll pans, pinch zooms around the pointer, mouse wheel zooms, Space-drag pans |
| Tools that stay selected (EX #1976) | Pen tools always stay; a lock button keeps shape tools selected too |
| Dark mode done right (EX #4616, #6516) | Follows the system; colours use a tuned dark palette; images are never inverted |
| Search on the canvas (EX #2310) | ⌘F finds text and zooms to it |
| Readable fonts (HN 29116526) | Hand-drawn, system sans (SF), serif (New York) and mono (SF Mono) |
| Tablet pens and the eraser end (Freeform/Wacom, 67 votes) | Real pressure from tablets; flipping the pen to its eraser switches to the eraser |

Requests deliberately left out: collaboration, cloud and accounts (single-user local app); tables, LaTeX, icon libraries and Mermaid (large features that need their own design).

## How it draws (from the source code)

- **Freehand**: a line-for-line Swift port of perfect-freehand 1.2.3, verified against the original library's output to 1e-6. Mouse strokes simulate pressure from speed, and pen strokes use real pressure; the settings follow tldraw.
- **Hand-drawn shapes**: tldraw's "draw" style. Each outline is drawn in two passes, with its corners jittered by up to a third of the stroke width and rounded. The jitter is seeded from the shape id, so it never shimmers.
- **Dashes**: tldraw's "perfect dash" maths. Each side gets a whole number of dashes and every corner gets one.
- **Arrows**: ends are recomputed from the target each frame, so arrows follow shapes. A bound end stops 10pt plus half the stroke widths outside the target. Curved arrows are true circular arcs through three points. Arrowheads follow tldraw's geometry.
- **Rendering**: one layer-backed `NSView`. Committed shapes are cached `CGPath`s keyed by the shape value, and drawing is culled to the dirty rect. Mouse coalescing is off while drawing, so every tablet sample is used.
- **Undo**: whole-document snapshots, which are cheap because Swift arrays are copy-on-write. They're bridged to `NSUndoManager`, so ⌘Z and the Edit menu always agree. One drag is one undo step.

## Numbers used (tldraw unless noted)

| Setting | Value |
| --- | --- |
| Stroke widths | xs 1, s 2, m 3.5, l 5, xl 10 |
| Text sizes | 18 / 24 / 36 / 44 |
| Hit tolerance | 4.5 screen pt |
| Handles | 8 pt, hit area 6 pt |
| Snap threshold | 8 screen pt |
| Nudge | 1 pt (⇧ 10 pt) |
| Rotation snap with ⇧ | 15° |
| Zoom | 5%–800% in steps 0.05, 0.1, 0.25, 0.5, 1, 2, 4, 8; pinch and wheel zoom are continuous |
| Zoom to fit inset | min(128, 28% of the view) |
| Drag start | 4 pt |
| Double-click window | 450 ms |
