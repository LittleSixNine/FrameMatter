# FrameMatter — the SwiftUI frontend

> **Read §1, §3, §4 and §7 with this one correction.** This document was
> written 2026-09-08, when the app talked to a Python render service over
> stdio. RFC-014 (2026-09-10) deleted that service: the C++ engine is compiled
> into this target and reached through a hand-written C ABI, with no
> subprocess, no `.venv` and no Python at run time. **Wherever this document
> says "the service", read "the engine"; where it says `src/`, read
> `engine/`.** The layout geometry, the buffer system, the white-balance
> redesign and the defect table are all still accurate. The current map is
> `../../ARCHITECTURE.md` §0 and `../../README.md`.

| | |
|---|---|
| **What this is** | The native macOS app: the drawing in `modern_UI/reference_layout/` built to the pixel, rendering through the C++ engine compiled into it. |
| **State** | Builds, runs, renders real RAWs end to end **in the actual app** (`design/snapshots/live-window.png`). 139 Swift tests pass. Layout measured within 2 pt of the drawing at 1920×1080; verified at 1512×982 and 3360×1418. |
| **Governed by** | `../UI-GUIDELINE-swiftui.md` (how), `../../API-SPEC-callable-render-service.md` (the method surface). |
| **Layout of record** | `../frontend_architecture.md` — geometry, tokens, view tree, data path. |
| **Open work** | `../../HANDOFF-OPEN-PATH.md`, `../../HANDOFF-DISTRIBUTION.md` |
| **Date** | 2026-09-08 · annotated 2026-09-11 |

```
open Spektrafilm.xcodeproj                      # or:
xcodebuild -project Spektrafilm.xcodeproj -scheme Spektrafilm -derivedDataPath build/DerivedData build
xcodebuild -project Spektrafilm.xcodeproj -scheme SpektrafilmFrontend -derivedDataPath build/DerivedData test   # the non-rendering subset, ~2 s
xcodebuild -project Spektrafilm.xcodeproj -scheme SpektrafilmTests -derivedDataPath build/DerivedData test      # 139 tests, includes the render
Tools/snapshot.sh [image.NEF]                  # layout captures at three sizes (offscreen)
Tools/capture-live.sh [image.NEF]              # the REAL window, through the window server
swift Tools/measure-layout.swift ../design/snapshots/window-16x9.png 2
SPEKTRAFILM_CANVAS_LOG=1 …                     # one line per draw, and why a render was dropped
```

**Two test schemes.** `SpektrafilmFrontend` runs the non-rendering subset — UI,
layout and behaviour — finishing in about two seconds and generating no pixels.
`SpektrafilmTests` is the full 139, including the classes that open a real
negative and render it. Run the full one when the change touches
`Service/Methods.swift`, `Model/Params.swift`'s wire names, or anything in
`engine/`: a frontend edit can break those silently, and the schema parity
harness is what catches a renamed field.

The app finds the engine's data in its own bundle, at `Resources/engine/`
(`EngineClient.defaultResources()`). The environment override is
`SPEKTRAFILM_ENGINE_RESOURCES`, and a checkout walk-up survives only as a
developer convenience for a build run out of the tree. `engine/build.sh bundle`
is what puts the resources there — a pre-build phase fails the build when they
are missing.

---

## Settings and project portability

The macOS settings window (⌘,) uses a sidebar. ⌘F searches both Chinese and English labels. Editor shortcuts are listed in Settings → Shortcuts. The command menu reads the same bindings.

- **Projects & Import** controls new queues. A drop on Home creates a project. A drop in the editor appends unique photos and preserves the current selection during a batch. A single new photo can open automatically.
- **Editing & Film** seeds new project photos at import. Existing project edits and imported legacy sidecars have priority. The automatic preset overrides only the fields in its saved scope. The optional per-photo crop and digital intermediate flags preserve the previous behavior when absent.
- **Presets & Sync** stores separate default selections. Preset bundles and workflow preferences are separate JSON exports. Move both to retain custom looks. Machine-specific cache and output paths, access permissions and diagnostics settings stay local.
- **Export** sets the initial recipe and defaults for newly created recipes. Existing recipes retain their paths and conflict policies. Interactive prompts apply to manual runs. Metadata options apply to JPEG, TIFF and PNG. GPS is omitted by default. Descriptive text may still identify a place.
- **Storage & Data** can back up one or all projects to a versioned .fmbackup file. It contains references to originals, project state, edits and half-frame definitions. Back up original image files and linked assets separately. Restoring writes new project IDs and rebases pairs. Optional backups on project close are stored under Application Support/FrameMatter/ProjectBackups. Retention is per project. Automatic rotation first verifies a restore in a temporary directory. Missing or invalid required edits block replacement. The manifest records saved edit URLs separately from the queue. Archives containing retained edits for removed photos use version 2 and require an updated reader. Re-adding a removed photo to a restored project recovers its saved edit. Checking project files reads the saved state without updating project recency.
- **Project recovery** checks file size and the recorded first 64 KiB digest when available. If a source at the same path changed, recover the matching original before opening the project. Offline files keep their references and the editor can fall back to a visible online frame.
- **Histogram** samples the cropped and oriented print using the export geometry mapping. The graph is sampled at reduced resolution for large frames.
- **Performance & Cache** can redirect the rebuildable cache on the next launch. The previous cache stays in place. **Automation & Agents** requires master access for local reads and previews, and offers separate controls for edits and writing output files.

## 1. Editor layout

The toolbar spans the window. The filmstrip sits below the canvas beside the full-height inspector.
The six tabs stay visible when the panel is collapsed. Click any tab to open
it, click the active tab or press ⌘B to collapse it, and drag its inner edge
to resize. Each tab retains its own scroll position and section disclosures.
See [the window layout](../../ARCHITECTURE.md#71-the-editor-window) for the
section map. The lower-left canvas controls set zoom and toggle the split comparison.
Hold Original in the lower right to preview the decode. Release to return to the print or split.
⇧⌘F toggles the filmstrip.

---

## 2. What is on screen, and what it talks to

```
Windows/EditorWindow      toolbar, canvas, right inspector and filmstrip
Windows/TopBar            import, export, select, process and status, plus the canvas zoom and split controls
Panels/RightPanel         six tool tabs, collapsible sections and resizable inspector
  Sections/Camera         Input & Latitude · Metering · Film Exposure · Relative white balance
                          RAW temperature · Tint · Lens Correction (decode)
  Sections/Film           film list grouped Positive/Negative · Film Format / Side /
                          Side Length (→ film_format_mm)
                          Grain · Halation (shoot layer) · Glare (print layer)
  Sections/PrintProfile   papers grouped Still/Cine/Positive · EDR ·
                          Developed / Original (a **view** selector; solve is
                          "Process this frame" in the section's •••)
  Sections/Crop           Aspect · Straighten · Rotate
  Sections/Enlarger       Brightness (stops) · Yellow · Magenta — offsets from the solve
                          (not in the drawing; kept, collapsed, last)
  Sections/RightSections  Histogram · White Balance · Exposure · Curve · Color Balance
Panels/Filmstrip          thumbnails, selection frame, chevrons
Canvas/MetalCanvasView    MTKView + gestures     Canvas/Renderer   Metal state, Layer 2, histogram
Model/Session             all state              Service/RenderScheduler   coalesced service calls
```

### Two layers, kept apart

- **Layer 1** (left panel) is the engine: every control maps to one
  `params_delta` field in `Model/Params.swift`, which mirrors
  `service/schema.py` and knows each field's layer. A shoot-layer change
  re-runs the film side (`preview_render layer=shoot`, ~0.6 s at the live
  tier); a print-layer change reprints from the cached negative (~200 ms).
- **Layer 2** (Post-Dev, including Vignetting under Exposure) is `Model/Adjustments.swift`,
  applied in the `layer2` compute kernel in `Shaders.metal` in under a
  millisecond. Nothing in it reaches the service. The bypass switch (dotted
  circle in the right header, `⇧⌘B`) shows the pure simulation.

Pre-Dev **Temperature / Tint** controls the RAW decode (§4).
Post-Dev temperature and tint adjust the finished scan. Vignetting also
acts on the finished scan and is available for single frames.
Pre-Dev **Lens Correction** uses
`CIRAWFilter.isLensCorrectionEnabled` — RAW only, and greyed on a RAW whose
maker wrote no correction, because Core Image is already doing the standard
EXIF thing and there is nothing to switch.

**Film Format / Side / Side Length is one engine field seen from the user's
side.** (`Film Format` is v3's name for what the code still calls
`filmFrame`; the rename is visual only.) `film_format_mm` means the frame's *long edge*, which cannot tell 645
from 6×6; the rail asks for a type, a side and a length, and
`Session.filmFormatMM(side:sideLengthMM:aspect:)` derives the long edge from
that **and the photograph's own aspect**. Whether a crop re-scales it is a
Settings toggle, off by default.

### Renamed from the drawing, with reasons

| drawing | built | why |
|---|---|---|
| Enlarger: Cyan / Magenta | Brightness / Yellow / Magenta | a dichroic head has Y and M; the engine has `y_filter_shift`, `m_filter_shift` and no cyan. Brightness (print exposure, in stops, brighter positive) is the enlarger's main control and was missing. |
| Curve tabs 亮度/红色/… | RGB · Luma · Red · Green · Blue | the rest of the UI is English |
| checkboxes: hollow squares | hollow when off, accent-filled when on | a state, not a decoration |
| Input & Latitude | RAW presets under •••, Auto and picker on the rail | Metering, film exposure and latitude share one section. |
| no Enlarger section | kept, collapsed, last | the only access to `print_exposure` and the two filter axes, and the PRD does not ask for it to go |

---

## 3. The data path

```
select(frame)
  ├─ Core Image decode (CIRAWFilter, boost 0, no gamut map, WB from the sidecar)
  │    ├─ preview texture, Display P3, 1600 px   → canvas immediately, "preview" badge
  │    └─ linear engine input                   → shared MTLBuffer
  ├─ service.open(frame, full params)             → live-tier negative (film side)
  ├─ service.solve(exposure)                     → the auto-exposure baseline, per Metering
  └─ service.reprint(output: rgba16)             → raw 16-bit RGBA → texture → canvas, badge clears

zoom ≥ 100 % / ≥ 200 %
  └─ service.reprint(tier: preview|full)         → a bigger texture for the same frame, swapped in when it lands
```

Opening a *folder* or several files populates the filmstrip with no
decode or service call until a frame is chosen. One file opens directly.
The decoder supplies pixels in memory. Display decodes and finished prints
use the indexed store under ~/Library/Caches/FrameMatter/store/ with the
limit selected in Settings.

**Colour rule, stated once.** Textures hold Display P3 *encoded* values (the
engine's `output_cctf_encoding`; the decoder preview is rendered into P3). The
`CAMetalLayer` colour space is Display P3; the pixel format is `rgba16Unorm`,
never `_srgb`; the shader applies no transfer curve. A washed-out canvas means
a second encode crept in — fix it there, not with a slider.

**Orientation.** Row 0 of every texture is the top of the image. The decoder
preview is rendered with a vertical flip because Core Image's origin is
bottom-left; the service's `rgba16` dump is numpy row-major, top first; the
canvas view is `isFlipped`, so mouse points and shader points share the
top-left origin. `RendererTests.testOffscreenRenderOrientation` and
`testDecoderPreviewOrientation` fail the moment any of this flips.

### The buffer system (why it feels snappy)

`Canvas/TextureStore.swift`:

| what | source | kept |
|---|---|---|
| source preview | Core Image decode | last 8 frames |
| print (live tier) | `reprint` rgba16 | last 8 frames |
| detail (preview/full) | `reprint` at the zoom's tier | one frame — a full-res texture is 360 MB |
| adjusted | Layer 2 kernel output | one, re-run on edit |
| curve table | CPU, 256×5 r32Float | one |

- Switching frames shows the frame's last print instantly (or its decode
  preview), flagged **preview** until the service catches up.
- `Service/RenderScheduler.swift` keeps *sent* vs *wanted* params and one
  loop: debounce (40 ms print / 220 ms shoot), send one delta for the whole
  difference, apply the result only if the generation still matches. A slider
  drag produces a handful of reprints, never one per tick, and a stale reply
  can never overwrite a newer frame.
- Layer 2 is a compute pass on the resident texture: no service, no debounce.
- Zoom and pan are a sampling transform (`ViewportState`), free. At ≥100 % the
  sampler is nearest so grain is grain, not a smear.

### Keyboard and mouse

| | |
|---|---|
| scroll / pinch / ⌘-scroll | pan / zoom about the cursor |
| double-click, `Z` | fit ↔ 100 % |
| `⌘+` `⌘−` `⌘0` `⌘1` | zoom steps, fit, 100 % |
| Space (hold) | show the decode — labelled `original · decode` on the canvas |
| ← → , `⌘[` `⌘]` | previous / next frame (the canvas claims first responder on window entry) |
| `V` `H` `C` | select / hand / crop tool |
| `⌘A` | select all visible photos for sync or export |
| `⌘Z` | undo |
| `⌘\` | fold both side panels |
| `⇧⌘B` | bypass Layer 2 |
| `⌥⌘R` | restart the render service |
| `⌘O` `⌘E` | open, export |

### Crop a single photo

Press `C` for Crop. Select a ratio or save a custom one. With Film Edge
active, the gate sets the ratio. The orientation button swaps the gate's
sides, while the rotate and mirror buttons transform the photo.

Use **Draw line** along a horizon or an upright edge. **Guided** takes two
to four lines on edges that should be parallel. **Auto level** and **Auto**
look for reliable edges locally and leave uncertain photos alone. The
Perspective controls work on RAW, JPEG, HEIC, PNG and TIFF. Constrain Crop
fills empty corners automatically. Turning it off can leave black areas.

Double-click to check detail and again to return. Arrow keys nudge one
pixel, or ten with Shift. Lock Frame moves the photo under the selection.
Preview hides the grid and allows dragging and scrolling or pinching to
reframe. Film Edge Preview uses the current film gate. A date inside the
photo is an approximate placement guide. Confirm to develop the final image.
Return accepts the draft in one undo step. Escape discards it.

---

### 3.1 Versioned RAW input and adaptive defaults (2.0 branch)

New photographs use **Direct exposure** and **Neutral Shadows** RAW input.
With Simulate Capture off, eight input sliders are available immediately.
Manual input includes ±5 EV, contrast, brightness, highlights, shadows and
saturation. Reset returns all eight controls to zero. Capture mode keeps
the manual values dormant until direct mode returns.
Sync can include both sets of color corrections.
The Simulate Capture switch at the top of Pre-Dev restores metering
(Adaptive by default), compensation, scene placement and the scene curve.
Direct mode uses decoded exposure and leaves film, paper and grading active.
Sync includes this mode by default. Older files without the
field keep simulation enabled.
Existing sidecars retain their saved meter and missing RAW input versions decode
as **Legacy**. Input & Latitude exposes both choices independently; changing the
meter does not change the RAW interpretation. Neutral Shadows changes only
`CIRAWFilter.shadowBias = 0`; it does not add exposure or change baseline/WB.
Reset Film Settings selects direct exposure and preserves RAW input. To reproduce a
previous photograph, retain its saved meter and Legacy interpretation.

Vision revision 3 sees the actual display decode corresponding to the linear
engine input. It detects full-frame at a 1600-pixel long edge; only a successful
empty full-frame result triggers four overlapping 60% tiles. The engine owns
face eligibility, face brightness and the global exposure decision. No local
retouching or material-profile edits are involved. A detected face can trade
highlight detail for subject brightness; missing faces remain a limitation.

Detection evidence stays in memory. Returning to a photo in the same project
can reuse the boxes when the source, decode and framing still match. The engine
still measures the current pixels. Closing the project discards the cache.
Switching away stops pending preparation between detection stages and before
the full-resolution buffer is allocated. Crop/rotation baked into
film/date framing and pair holes is applied to display and linear input together.
Adaptive pair exposure is measured once from each independently framed source,
before pair placement. Moving/scaling the frame reuses its EV; source WB, RAW
interpretation and source geometry invalidate it. The legacy meters retain their
previous composed-hole path. Canonical linear/display CI recipes reuse source
filters, but their first render can still trigger demosaicing.
The **RAW Input** sync option starts unchecked. Syncing metering alone retains the target’s decode version.
Agent clients enable `params.simulateCapture` to use `params.autoExposureMethod = "adaptive"` and the separate
`decode.rawInterpretation = "shadowNeutralV1" | "legacy"` field. Other meter
methods and legacy cache identities retain their previous behavior.

### Post-print detail and point color

Exposure includes Clarity for midtone contrast and Texture for finer detail.
In HSL, choose Pick and click the image. The sampled swatch selects a ninth
set of sliders. Adjust the three half-widths to narrow the selection. Show
Range displays more strongly affected pixels in white on the canvas. Escape
clears the preview. A second pick replaces the sample and keeps its sliders.
Picking and range preview are available on single frames.

Output sharpening belongs to the export recipe and defaults to zero. It
applies after sizing and is skipped for decorated frames (film edge, date
or paper border). A digital intermediate bypasses the print grade.

## 4. Input & Latitude

With Simulate Capture on, the panel combines the current film/paper measurement, metering, film exposure
and input correction. The visible card automatically starts the first
print and measurement for the selected frame after browsing pauses.
The separate canvas overlay retains its exposure drag and collapse behaviour.

RAW only: the Temperature and Tint rows use the camera readouts as their reset
points. The section menu holds the RAW presets. Relative warmth and tint also
work on rendered images. They apply linear Display P3 channel gains to the
engine input and the display decode. Auto takes the median log ratios among
midtones with moderate chroma. The eyedropper samples a small neighbourhood
in the linear decode. The result is a pair of editable values, saved and
copied as measured. Neither control re-estimates on export. Automatic and
point sampling require a single frame. Hide the film edge for point sampling.

Post-Dev has independent global, shadow and highlight adjustments. Exposure
also controls the canvas clipping overlay and vignette. The amount slider
in Color Balance scales all wheels together without changing their settings.

---

## 5. Export

Choose Current, Selection or All in the export window. Click a photo to preview it and use the checkmark to change the export list. Changes to a recipe stay in this window until Update or Save As. Metadata switches start from Settings and apply locally. The footer shows the destination and actual photo count. Retry failed photos or continue pending photos before dismissing the result.

Fit uses a reduced display copy. Actual Pixels maps one output pixel to one screen pixel. Shift-Command-P switches between the edit view (Display P3 at original size without output sharpening) and output simulation. JPEG preview simulates compression at the current preview resolution. Use Actual Pixels for detail checks.

`Export/Exporter.swift`, `⌘E`, into `<source dir>/_prints/<name>_<film>_<paper>.<ext>`:

| route | what |
|---|---|
| JPEG | Display P3, q 0.95, Layer 2 baked, cropped |
| PNG 8-bit | same, lossless |
| TIFF 16-bit | same, 16-bit; headroom is only the scan margin |
| **DI package** | `<name>_DI.tif` (16-bit: the negative's CMY density normalised 0…1 by the print LUT's own axes) + `<name>_<paper>.cube` (33³, domain 0…1, red fastest) + `<name>_print.tif` check image |

The DI route is the DI-suite workflow: grade the flat negative while viewing
it through the print LUT, bake at delivery. What the LUT carries is the print
stock's colour response only — the print+scan chain is pointwise; grain,
halation and glare are spatial and stay out of it (HANDOFF-PRINT-LUT §2). In
**Photoshop**: open the DI TIFF, add *Layer › New Adjustment Layer › Color
Lookup*, load the `.cube`, grade underneath it in 16-bit. **Capture One**
cannot load `.cube` (verified 2026-09-08); convert to ICC with
`ociobakelut --format icc` and load it under *Base Characteristics › ICC
Profile › Other*. The `.cube` is deliberately plain (no `DOMAIN_MIN/MAX`, no
1D shaper) because Photoshop's support for either is unverified.

Finished routes go: service `export` at full resolution → raw rgba16 → Layer 2
in Metal at full size → crop → ImageIO with a Display P3 tag.

---

## 6. Service changes made for this client (all additive)

In `src/spektrafilm/service/service.py`, marked `[client-added]`:

- `output: "rgba16"` on `reprint`, `preview_render`, `preview_stock_lut`,
  `export`: writes uint16 RGBA (top row first) and returns `raw_path`,
  `width`, `height`. The client deletes the file after upload.
- Output filenames carry a per-process serial; nothing is overwritten.
- `export_di {session_id, out_dir, base_name}` → `{di_path, cube_path,
  print_preview_path, warning?}`.

Tests: `tests/test_service.py::test_rgba16_output_is_raw_top_row_first`,
`::test_export_di_writes_density_tiff_and_cube`. The smoke image the suite
needs is generated by `Tools/make-smoke.py` into `tests/Test_image/`.

---

## 7. Tests — what each one protects

| file | protects |
|---|---|
| `ViewportStateTests` | fit, zoom-about-cursor, the pan clamp, 100 % = one device pixel |
| `CurveMathTests` | monotone spline (no overshoot), point insert/move/remove rules, table layout |
| `ParamsTests` | wire names match `schema.py`, layer routing, stops → `print_exposure`, sidecar round-trip |
| `FrontendPolicyTests` | the tier the zoom asks for, sidecar names that cannot collide, LRU eviction order |
| `RendererTests` | Layer 2 passthrough / bypass / exposure / curves on a 4×2 card; **canvas orientation**; ground outside the image; decoder orientation through Core Image |
| `LayoutTests` | tokens equal SVG ÷ 2; the canvas keeps ≥ 500 pt at all three sizes |
| `ServiceIntegrationTests` | the real Python service over stdio: open, reprint (rgba16), refusal of shoot deltas on reprint, preview_render, export_di. **Skipped by the `SpektrafilmFrontend` scheme** — it is the only class that renders |
| `CanvasViewTests` | drawable pixel format, the view builds and draws, a redraw reaches the delegate, the zoom readout follows the image |
| `Tools/measure-layout.swift` | region geometry, the bar and the hairlines of a capture, against the drawing |
| `Tools/capture-live.sh` | the only check that the canvas actually puts pixels on screen |

The test bundle compiles the app's sources directly (no test host): hosting
tests in the app crashed SwiftUI's environment root on macOS 26.

### 7.1 What running the app found that none of this caught

Four defects, all in the ten lines between "the render is correct" and "the
render is on screen", all invisible to every test and to `snapshot.sh`:

| defect | symptom | why nothing caught it |
|---|---|---|
| `colorPixelFormat = .rgba16Unorm` | **crash on launch**, `CAMetalLayer: invalid pixel format 110` | a valid *texture* format, not a valid *drawable* format. No `MTKView` is ever built offscreen, so no test constructed one. Now: `Renderer.drawableFormat` (rgba16Float) for the drawable, `offscreenFormat` (rgba16Unorm) for captures and export, and two pipeline states. |
| `needsDisplay = true` on a paused `MTKView` | **blank canvas** while the status bar said "reprint 435 ms" | the documented on-demand recipe does not fire the delegate in the running app. Measured: view in a window, visible, correctly sized, closure firing, zero draws. Now `scheduleDraw()` calls `MTKView.draw()`, coalesced per runloop turn. |
| the zoom readout | "Fit · 158,000 %" | computed against a 1×1 placeholder before any image, and never recomputed when one arrived. `Renderer.onViewportChanged` now fires when `setBase` refits. |
| unprefixed `UserDefaults` keys | panels and filmstrip opened folded | the **previous** version of this app shipped under the same bundle id and left `leftCollapsed`, `filmstripCollapsed`, `dock.*`, `panel.*` behind. UI-state keys are now `ui2.`-prefixed. |

The lesson is written into `Tools/capture-live.sh`: `cacheDisplay` cannot see a
`CAMetalLayer` at all, so the offscreen harness substitutes a render of the
canvas and is blind to everything between the renderer and the screen. Only a
window-server capture of the real window closes that gap. Run it before
believing the canvas works.

**`CanvasViewTests` is honest about its limit.** It asserts the drawable
format is one `CAMetalLayer` accepts, that the view builds and draws, that a
redraw request reaches the delegate (this caught a missing `MTKViewDelegate`),
and that the zoom readout follows the image. It does **not** reproduce the
`needsDisplay` failure: in-process, bare or inside `NSHostingView`, it fires
correctly and the test passes against the broken code. That one is guarded by
the live capture, not by a test.

---

## 8. Adding, removing, moving a control

Every section is one view in `Panels/Sections/`. The panel is a list:

```swift
CameraSection(session: session)
Hairline()
FilmSection(session: session)        // ← delete these two lines to remove the section
Hairline()
PrintProfileSection(session: session)
```

A section is `PanelSection(title, key:) { RailRows { … } }`, and its controls
bind to `session.params` (Layer 1) or `session.adjustments` (Layer 2) through
`ScrubSlider`, `ToggleRow`, `PillMenu`, `UnitField`. `RailRows` carries the
rail's inset and row spacing, so a row that forgot it would not look wrong on
its own — only out of line with the four above it. A `Well` is now only for a
*choice from a set*: there are two in the whole interface, and both are lists. Sections do not reference each
other; if two need to agree, that belongs in `Session`.

- **A new engine parameter:** add the field to `FilmParams`, one line in
  `wire` with its layer, one slider in a section. `ParamsTests.
  testWireNamesMatchTheServiceSchema` will remind you to add the wire name.
- **A new Layer 2 control:** add the field to `Adjustments`, map it in
  `uniforms`, add the uniform to *both* `Layer2Uniforms` (Swift and Metal, same
  order), apply it in the `layer2` kernel, add a slider.
- **A new film stock:** drop the profile in the engine, run
  `Tools/gen-catalog.py` (covers go in `Resources/FilmCovers/<id>.jpg`).
- **A new file:** run `Tools/gen-project.py`; the project lists files
  explicitly and the generator is deterministic.

### 8.1 Rebuilding a panel

§8 is about moving *a control*. This is about moving *all of them* — the left
column is being reorganised from the engine's parameter categories into the
user's flow (`handoff/HANDOFF-SPEKTRALAB-FRONTEND-RECONSTRUCTION.md`), and a
rework of that size is exactly where a load-bearing line gets dropped without
anything going red.

A section is safe to move, split, merge or delete. It takes `session` and
nothing else, it owns no state another section reads, and the panel is a list
of them. **What is not safe to drop is the short list below.** Each one fails
*silently* — the app still builds, still opens a frame and still renders, and
the only symptom is that the picture or the timing is quietly different from
the build before it. Each is pinned by a named test, so the way to find out
you have broken one is to run the suite, not to look at the canvas.

| Contract | Where it lives | What breaks if a rework drops it | Pinned by |
|---|---|---|---|
| The open delta carries the frame's sidecar, `preview_long_edge` **and** `product_defaults` | `Session.openDelta` | Without the second, the live tier renders at the engine's default rather than the user's resolution. Without the third, the engine keeps the reference's `print_exposure_compensation` and Camera Film Exposure stops moving the finished print's brightness — every print comes out at a different brightness | `FrontendPolicyTests.testTheOpenDeltaCarriesTheSessionSettingsAndTheProductDefaults` |
| Cache keys are built only after warm-up has published the engine version | `Session.awaitBoot`, called at the top of `load` | Keys built from the literal `"unknown"`, so every disk-cache lookup misses and every open pays for a decode it had already cached | `SessionDisplayCacheTests`, `PrintCacheTests` |
| Layer 1 (engine parameters) and Layer 2 (canvas adjustments) stay apart | `session.params` vs `session.adjustments` | A "grade" that needs a film render to preview, or an engine parameter applied twice | §2, "Two layers, kept apart" |
| Export renders from the same session as the canvas | `Exporter.filePixels(session:recipe:sessionID:)` | Export and canvas drift, which is the one bar the user set as hard | `ExportPreviewChainTests` |
| Colours come from `Theme`, never literals | `Theme/` | A section that does not follow the theme, found by eye months later | `LayoutTests` |
| Re-deriving `film_format_mm` when a decode lands does **not** go through the `params` setter | `Session.recomputeFilmFormat(beforeOpen:)` | That setter `requestPrint()`s, and an open is contracted to stop at the decode. The frame still renders — it just develops twice on every open, and nothing says so | `OpenPathTests.testAnOpenStopsAtTheDecode` |
| A non-selectable control greys as a **row**, through one modifier | `View.rowEnabled(_:)` | Half a row greys and the other half looks live, differently in each section, which is the state the PRD wrote the rule to stop | by eye; `Tools/snapshot.sh` with and without a frame open |

Two habits that made the last rework cheap and are worth keeping:

- **Give a contract a name and a test before you move it.** `openDelta` was six
  lines in the middle of `load` and the engine inferred the product's defaults
  from whether one of them was present. Both facts were true, documented and
  impossible to notice from the panel that fed them.
- **A guard that cannot fail is not a guard.** Two cache tests here passed for
  months by winning a race against warm-up; they only failed once enough
  earlier tests had warmed the engine. If a test would pass with the code it
  covers deleted, it is not protecting the rework.

---

## 9. Known limits, stated

- `cancel` cannot arrive mid-render on stdio; the scheduler supersedes by
  generation instead. A film-side change while one is running waits its turn.
  A detail render waits for the scheduler to be idle for the same reason.
- The live tier's long edge is the user's `Session.previewLongEdge` — one of
  3840, 2560 (the default), 1920 or 1080, set on the Settings page and sent
  with the open. Zooming past 100 % asks for a
  higher tier (preview at 100 %, full at 200 %) and swaps it in when it lands,
  but that is a **whole-frame** render, not the ROI render frontend SPEC §5.0
  specifies: the service has no crop parameter, so a full-resolution film side
  runs and 360 MB crosses the workspace. First full render on a 45 MP frame:
  17 s cold, 6 s warm.
- The service cannot report progress. `reprint` does not return until the
  render is finished and the transport is single-flight, so `progress` cannot
  be polled while a render runs. The top bar shows elapsed time instead.
- The decode cache is bounded at 4 GB (about eleven 45 MP frames). Frames
  evicted from it re-decode in a few seconds. The handoff's §3.1.3 proposal —
  a 1600 px live-tier TIFF — was not taken, because the service derives every
  tier including export from the file it opens; see the handoff for why.
- `preview_stock_lut` is wired in the client types but not used: a reprint at
  ~200 ms is exact where the LUT is an approximation, and fast enough.
  Recorded, not changed.
- Grain is unseeded in the engine; reopening a frame re-draws it. Reproducible
  exports need `grain_seed` in the shoot layer — a service change.
- Crop is a one-shot drag; no handles, aspect lock or thirds overlay.
- Masks (dodge and burn) are not built; the sidecar has no field for them yet.
- The macOS home screen lists local projects. Open or drop files to start one.
  In the editor, ⌘O and drops append to the queue, ⌘N starts another project,
  and ⇧⌘P returns home. Right-click a thumbnail to set the project cover.
  The home background uses a fixed-seed Metal kernel in Resources/ProjectEmulsion.msl.
  Its 5120 × 2560 sRGB image is generated once on first use and reused across resizes.
- Per-project sidecars, pair files and queue metadata live in Application Support
  (`FrameMatter/Projects/<UUID>`). Originals stay in place. The CLI and MCP retain
  the per-photo store in `FrameMatter/Sidecars`. Importing an edited photo seeds
  a private copy of its settings. Export recipes live in `FrameMatter/export-recipes.json`.
  The disk cache uses `~/Library/Caches/FrameMatter/store/` and sessions log
  to `~/Library/Logs/FrameMatter/` by default.
- A frame switch can reuse a display preview while the original file, decode
  settings, preview size and engine version match. A resident preview also
  carries the shooting readout. A click or arrow key can submit the pending
  draw once the selection is installed. Layout and slider updates still
  coalesce on the main queue. Only Cineon inputs load the 65³ decode table.
  Developing and exporting still require the linear decode. The disk store keeps display previews and
  live prints. The full-resolution print stays in memory for the current
  frame. Older full-size disk entries expire under the existing size limit.
  Closing a project releases its engine session, Metal pool and canvas targets.
- The zoom pill's `Fit · N %` and the histogram are correct only once a print
  has landed; before that the decode preview is on screen.
- Interactive gestures (slider scrub, curve drag, wheels) are exercised by
  hand, not by tests; the geometry math beneath them is.
- `capture-live.sh` needs Screen Recording permission for the terminal, and
  drives the real app, so it is slower and less deterministic than
  `snapshot.sh`. It is the acceptance check, not the inner loop.
- The canvas draws on demand. If a future change makes some state fail to
  reach the screen, `SPEKTRAFILM_CANVAS_LOG=1` prints one line per draw with
  the base texture, the viewport and whether a drawable was available, and one
  line for any render dropped before upload.


## Grain card

Grain is a collapsible card in the Film tab, below the film and paper selectors.
Its header enables grain, resets only grain settings, and offers the existing
sub-layer model (disabled for monochrome film, which uses one layer).
Strength, Particle Area (µm²) and Softness (Gaussian sigma in output pixels)
are always available when expanded; Settings → Decouple effects only controls
the remaining effect strengths on the Pre-Dev rail. Off preserves the values.
Double-click a slider to restore its default. Larger area also changes grain
strength; softness also affects density detail. Inspect at native 1:1 before
judging an export. The existing Spektrafilm grain model is unchanged; source,
units and product ranges are recorded in API-SPEC §16.


Grain verification (test-only probe of the existing density stage):

```bash
engine/build.sh dylib
clang++ -std=c++20 -O2 -Iengine/src -Iengine/src/core -Iengine/include \
  -Iengine/third_party/metal-cpp engine/tests/grain_probe.cpp engine/build/*.o \
  -framework Metal -framework Foundation -framework QuartzCore \
  -framework CoreText -framework CoreGraphics -framework Accelerate \
  -o engine/build/grain_probe
python engine/tests/parity_grain_controls.py --reference /path/to/spektrafilm
```

Run from the repository root with Spektrafilm's runtime dependencies installed
in a separate test environment. The pinned reference above has no service
package, so this test calls its unmodified `model.grain.apply_grain` directly.
It checks both grain paths at three densities, changed/default particle areas
and blur sigmas, per-channel moments and lag-one spatial correlation. Means
use a six-standard-error bound estimated from 30×30-pixel blocks (with the
existing 0.004 floor); standard-deviation ratios, skewness and correlation
use 8%, 0.25 and 0.05 bars. This is density-stage statistical parity, not
pixel-identical random draws or full print-pipeline parity.


## Date Back controls

LCD lists DSEG7 Classic Regular, DSEG7 Classic Mini Regular,
DSEG7 Classic Mini Italic, and DSEG7 Classic Mini Bold Italic, in that order,
with Classic Regular as the new-settings default. The original LCD face is
no longer selectable; existing saved edits retain it. Chinese labels use the form
`DSEG7（经典 迷你 粗 斜）`, with the applicable descriptors for each font. The four unmodified v0.46 fonts are by
Keshikan (OFL-1.1; source and license in `engine/resources/fonts/`). They change
only the exposure mask and keep the existing optical/film processing. Stored
style IDs are retained, so existing edits keep their selected glyphs. The new
day/hour/minute order prints `15 12 : 37`; Manual Time overrides EXIF with a
date-and-time picker.
The 0–100 Margin slider (new settings: 20) is available only for 135 full/half
frames, inside the picture: 0 near its selected corner, 100 centered. Film
borders are excluded. It is disabled for between-frame printing; 120 retains
its camera-defined margin. Existing saved insets stay active until Margin
is moved. Date-light randomness is not changed.

Date-back render checks (after `engine/build.sh dylib`):
`python3 engine/tests/date_back_controls.py`. Uses synthetic frames and checks
all LCD styles, all corners, 135 full/half frames, portrait/landscape, the
content gate with film borders, preview/full resolution, export reprint, 120
and between-frame placement, and invalid inputs.

All four DSEG fonts omit the apostrophe before the year (including both half-frame dates); Legacy LCD edits and the dot-matrix face retain their existing date text.


All four DSEG fonts share a Field Spacing slider, 0.20–3.00H, default 1.20H (H is the
digit height). Extra tracking within each numeric field is fixed at +0.20H.
Hour/minute spacing follows Field Spacing, with the colon centered between their visible glyphs. Other faces are unchanged.


All date faces share `size`: range 0.2–3, default/reset 0.5. Explicitly saved
sizes remain unchanged; only new or missing settings receive the new default.
The engine's default and validation range match the app. H is the actual digit height before
optical softness; for a 135 in-picture LCD imprint the existing reference
height is 1.3 mm × size. At size 0.5, H is 0.65 mm. Spacing scales with H,
and raster pixel counts follow image resolution and the film-format pixel
pitch. These are typography controls, not universal camera calibrations.


### Preset library

The Presets tab is a full-height library with one header, inset search and independent favorite/category filters, a compact current-preset row and a two-column candidate grid filling the remaining height. The candidate grid is the page's only scroll area. It uses the editor's existing dark palette. Thumbnails render the current photograph with the saved adjustments only. Borders and date imprints require their own checkboxes. Visible cards render first, followed by one row of preloading. A bounded in-memory cache survives panel switches; names, categories and favorites do not invalidate render results. A previous image can be reused while rendering only within the same saved scope. Switching photographs never reuses the previous photograph as a placeholder.

The preset grid renders at an 800 px long edge and draws 360 × 270 cards. Cards use the same normalized face detections as the canvas when the source decode and crop match. Each engine input keeps its own dimensions. Ordinary preset prints skip loading the Cineon view LUT. Scrolling updates the pending order without restarting the in-flight card. A panel-local renderer reads pixels asynchronously after GPU completion. For the current photo the grid borrows a matching single-photo decode when available and keeps up to four small linear inputs keyed by decode settings, frame cut, face evidence requirements and double exposure. The grid releases its full-size decode reference when the queue drains.

When the main engine already holds the same whole RAW, preset cards can read its linear RGB buffer on a separate Metal queue. Power-of-two block averages reduce it before the final Core Image resize. The 800 px tier, face evidence and 360 × 270 output remain unchanged. Floating-point rounding can differ from a fresh Core Image render. No session is started for this shortcut. A missing or incompatible source, frame cut, perspective correction, pair, double exposure, unsuitable dimensions or unavailable Metal path uses the original Core Image route.

Finished preset cards have a shared 128 MiB memory budget. The previous-card placeholder points to the same entry. A separate SQLite index in `preset-cards` beside the main cache stores the original 16-bit working-space pixels with a checksum. The disk key includes the app build, card format, source file state and effective preview inputs. Bump the card format when changing rendering within a build. Disk hits skip the preview engine. Settings → Performance & Cache → Disk cache sets a 1–10 GB ceiling (default 2 GB). Every 30 seconds of active use the budget is capped at 10% of free space plus reclaimable card storage taken together. Clearing disk cache clears both stores.

Search and category/favorite filters select the library entries. The plus button saves
an edit with a name, category and explicit parameter groups. Applying a preset replaces
only its saved scope. Exposure, white balance and a double-exposure source photograph
are optional. The active preset can be updated in place or saved as a new entry.
Multi-selection enables applying the preset to the selected photographs through the
existing sidecar write path, reporting any write failures.
New presets directly expose the scope checklist with film format, film, paper, printing,
grain and the grade selected. The second exposure source requires explicit selection.
The tabs follow the inspector order. Both input modes are listed, while
crop stays with the destination. Cards with multiple controls start collapsed.
The film format card includes optical effects and remains part of Film Style.
Perspective applies to single photos. RAW interpretation and lens correction
skip non-RAW targets.
Paper borders and date back settings are selectable. Automatic dates resolve
from each target photograph. Legacy presets retain their original
groups and effect flags until the user changes their scope.


### Selection sync

Command-click to add or remove photos. Click a selected thumbnail to change
the source while retaining the batch. The editing inspector footer shows the
source and the number of other selected photos. Save New Preset opens a separate draft with the same scope. The scope popover uses the
same checklist as presets and saves its own selection. The first sync excludes
RAW interpretation, lens correction, perspective and the second exposure file.
The source and target crops remain untouched. Click × to keep just the source.
