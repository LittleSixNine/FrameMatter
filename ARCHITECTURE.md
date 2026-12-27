# ARCHITECTURE.md

How FrameMatter is put together: a SwiftUI app with a C++ Metal render engine
compiled into it. Written for someone about to change the pipeline, the app or
the release. Current as of **1.3.0, 2026-10-04**.

§0 is the map. §1 is the physical model, §2–§4 the engine's runtime, §5 build
and release, §6 cost, §7 the macOS app, §8 the engine in detail, §9 how the app
is verified. Other documents cite these numbers (§3, §7.3, §7.5, §8.2–§8.8), so
they stay put; new material goes in new subsections.

---

## 0. The product, end to end

```
  ┌─ FrameMatter.app ── Apple silicon, macOS 15+ ──────────────────────────┐
  │  SwiftUI + AppKit + Metal · English / 简体中文                         │
  │                                                                       │
  │  Import/      Core Image or LibRaw helper → linear ProPhoto float     │
  │  Session      all state · @Observable · @MainActor                    │
  │  Renderer     the canvas: Layer 2, geometry, histogram                │
  │  Export/      recipes · soft proof · batch · ImageIO writers          │
  │  Agent/       CLI + MCP front doors onto the same Session (RFC-026)   │
  │  Diagnostics/ log · memory arena · SQLite-indexed disk cache          │
  │  EngineClient ── actor · JSON params in · MTLTexture out              │
  │        │  spk_engine.h, a hand-written extern "C" surface             │
  │        ▼                                                              │
  │  ┌─ engine/ ── C++20, compiled into this target ──────────────────┐   │
  │  │  core/      setup maths: colour, profiles, curves, couplers,   │   │
  │  │             CAM16, the Hanatos LUT, print LUTs                  │   │
  │  │  gpu/       a five-verb interface + its Metal backend           │   │
  │  │  shaders/   MSL → spektrafilm.metallib (built by build.sh)      │   │
  │  │  pipeline/  the node sequence, the session, the C ABI           │   │
  │  └─────────────────────────────────────────────────────────────────┘   │
  │  Resources/engine/    baked constants, 28 profiles, 8 print LUTs      │
  │  Resources/Licenses/  bundled licences and source notices             │
  └───────────────────────────────────────────────────────────────────────┘
```

- **In-process render engine.** RAW import can launch a bundled LibRaw decoder if Core Image cannot open the file. The engine
  takes pixels and returns an `MTLTexture` the canvas draws, zero-copy
  (RFC-014). The Python implementation it was ported from lives upstream and
  is only the oracle for the parity harnesses (§8.6).
- **Parameters cross as JSON; pixels do not.** `EngineClient.call` takes a
  `Method` and Codable types (`transport_version` and `schema_version` are
  both 1). Renders go through `EngineClient.render`, because a texture cannot
  travel through a `Decodable`.
- **The engine returns pixels, never files.** `Exporter.swift` writes every
  file through ImageIO (§8.8).
- **Three front doors, one implementation.** The window, `FrameMatter cli`
  and `FrameMatter mcp` drive the same `Session`. The interactive window uses
  project-local edits. CLI and MCP share the legacy per-file store (§7.9).

**Who owns what.** `CONTRACT-frontend-backend.md` §1 governs the wire: a field
name, tier name, file layout or version number is a wire change even when it
looks like a refactor.

| topic | read |
|---|---|
| the engine: what was built, what parity measures | `rfc/RFC-014-native-cpp-engine.md` §8 |
| the wire and version negotiation | `CONTRACT-frontend-backend.md`, `API-SPEC-callable-render-service.md` |
| the colour chain | §7.5, `rfc/RFC-018` |
| memory | §4, `rfc/RFC-019`, `rfc/RFC-020` |
| scene latitude · contrast mask · effect strengths | `rfc/RFC-023`, `RFC-024`, `RFC-025` |
| agents | §7.9, `rfc/RFC-026` |
| traps that cost real debugging time | `AGENTS.md` |

---

## 1. The physical model

```
scene light → [camera+film] → latent image → [development] → negative dye densities
            → [enlarger+paper] → latent print → [development] → print dye densities
            → [scanner/viewing] → output RGB
```

One rule governs changes to this model:

> 不要为了修 rendering problem 去污染 material model。
>
> **Do not pollute the material model to fix a rendering problem.** Profiles
> describe what film and paper can do; they are not where scene placement,
> output headroom or grading live. A scene wider than the materials can
> separate is mapped before it reaches them (RFC-023); a print that needs
> headroom uses the output-side EDR stage; a final look is Layer 2. Fix the
> stage that owns the decision.

Colour is **spectral**: 380–780 nm in 5 nm steps, 81 wavelengths. Density
curves are 256 samples of log exposure from −3 to 4. Three transforms carry it:

**(a) RGB → film exposure.** Hanatos 2025 spectral upsampling
(`core/hanatos.cpp`). RGB → XYZ (CAT16 to the film's illuminant) → brightness
`b = X+Y+Z` and chromaticity `xy` → a triangle-to-square warp into a unit
square. A 192×192×81 table of spectra is collapsed **at setup** against the
film's sensitivity into a 192×192×3 `tc_lut`; per pixel it is a bicubic lookup
times `b`. The 81-wavelength axis never touches the image here.

**(b) Exposure → density.** Characteristic curves, then DIR couplers (a 3×3
donor→receiver inhibition matrix on silver density, spatially diffused,
subtracted from log exposure, re-interpolated against back-solved curves),
then grain.

**(c) Density → light → response.**

$$\text{out}_m = \sum_{\lambda} I(\lambda)\,S_m(\lambda)\;10^{-\left(\sum_k c_k D_k(\lambda) + D_{\text{base}}(\lambda)\right)}$$

Run twice: printing (S = paper sensitivity, I = enlarger) and scanning
(S = CIE 1931 CMFs, I = viewing illuminant). The kernel keeps the spectral
axis in registers — 3 values in, 3 out — and never materialises a per-pixel
spectrum.

---

## 2. Runtime structure

`engine/src/pipeline/pipeline.cpp` runs a **sequence of named nodes**, one per
physically distinct effect (RFC-003). The labels are the reference's, because
they are what timings and bisections report. A node whose parameters make it
the identity is skipped.

```
preprocess  decode_input · input_cast · geometry · crop_rescale · auto_exposure
filming     expose.scene_latitude (RFC-023) · expose.upsample · expose.exposure
            · expose.boost · expose.overscan (RFC-032) · expose.lens_blur
            · expose.halation · expose.log
            · develop.curves · develop.dir_couplers · develop.grain
printing    expose.enlarger_spectral · expose.contrast_mask (RFC-024)
            · expose.print_exposure (incl. pre-flash) · develop.print_curves
            · overscan.film_present
scanning    scan_spectral · xyz_to_rgb · gamut_compress · cctf · edr · glare
            · scanner_blur · unsharp · bw_correction · overscan.light
```

- **The film edge is three nodes** (§8.10): the exposure of the film outside
  the gate (edge print, fog, leaks, the date) before halation, so it blooms and
  develops with the picture; the film's presence in the print; and the scan's
  own light through the holes and past the film, last of all, after the
  scanner's blur and unsharp mask.

- Three entry/exit pairs are used: RGB → densities (`run_film`), densities →
  RGB (`run_print`), and both for a full render.
- `preprocess.decode_input` is dormant: Core Image decodes first (§7.5).
- A slide film (`scan_film`) has no print stage.
- **Print Effects** (`FilmParams.printEffects`) is a wire gate over every
  print-side effect except the colour transform: glare, pre-flash, the
  contrast mask.

A **session** holds one opened frame and its last negative. A `print`-layer
edit reprints from the cached negative; a `shoot`-layer edit rebuilds it
(§8.5). Tiers are `live` (the user's preview long edge), `preview` and `full`
(the frame's own pixels); the names are wire (contract §1.2.3).

---

## 3. Stage classification

| class | stages | shape |
|---|---|---|
| **pointwise** | upsampling, scene latitude, boost, curves, both spectral integrals, gamut compression, XYZ→RGB, CCTF | fused elementwise; no halo; LUT-able |
| **spatial** | lens blur, halation, DIR diffusion, contrast mask, scanner blur, unsharp | separable convolutions; tiling needs halos |
| **stochastic** | grain, **glare** | counter-based RNG for reproducibility |

Glare being stochastic is the source of the default nondeterminism
(`AGENTS.md` trap 1). Halation's unbounded support is what stops the full
render from being tiled.

**Gamut compression is a look.** `gamut_compress` is a CAM16-UCS roll-off — a
Reinhard shoulder on lightness (identity below 70) and a chroma knee against
the destination's `C_max`, hue preserved. The lightness half touches real
highlights; changing it changes the picture.

---

## 4. Memory model

- **Buffers are reused only when free *and* idle**: last handle dropped, and
  the command buffer that last named it completed (§8.3). The pipeline flushes
  at node boundaries.
- **Dead buffers are disposed, not just pooled** (RFC-020). Buffer classes
  P/F/R are released as the graph passes them; a 102 MP Hasselblad frame
  peaks at 13.7 GB in 1.0.3, from 23 GB. The render is the peak, not Core
  Image.
- **One full-resolution render at a time.** Interactive renders are at the
  preview edge; the native render runs once after edits settle (§7.3).
- **Exports run one frame at a time** (§7.8) for the same reason: two full
  renders at 100 MP do not fit.
- **The arena accounts, it does not own** (RFC-019). `Diagnostics/MemoryArena`
  registers every large holding with an evict closure against two settings:
  a reserve left for the machine and a working-set cap for the app.
- **A disk cache below RAM** (RFC-019 §8). `DiskCacheStore` keeps decodes and
  finished prints under `~/Library/Caches/FrameMatter/store/`: payload
  files in hashed folders, one SQLite index (`index.sqlite`, system
  `libsqlite3`) ranking entries GDSF-style by recompute cost, hits and age.
  The file is complete before its row is written; a row without a file is
  garbage, a file without a row is swept at launch. Default cap **8 GB**,
  settable. Finished prints reach it through `PrintWriteback`, a bounded
  FIFO that drops the oldest past ~500 MB — a dropped entry only costs a
  re-render.
- **Export never enlarges.** `OutputSize.pixels(for:)` returns no resample at
  or above the frame's own long edge.

RSS cannot see the Metal pool. Measure with `footprint -p <pid>`: on a live
session ~75 % of the app's footprint is `IOAccelerator` — pixels on the GPU —
and the code is ~8 MB of it.

---

## 5. Build and release

```
engine/build.sh bundle     compile the kernels, rsync engine/resources into the app
Tools/gen-project.py       generate the Xcode project (run after adding any file)
xcodebuild …               the app, with the engine's C++ compiled into it
Tools/package.sh           archive → export → verify → floor → DMG → notarise → spctl
```

- **Kernels are compiled by `engine/build.sh`, not Xcode**, with safe math and
  `-mmacos-version-min=15.0` (§8.4). A metallib stamped for any other macOS is
  refused; one built for the host shipped once in 0.3.
- **`engine/resources/` is tracked** (15 MB of baked output). Regenerating it
  needs the Python reference upstream. The metallib is the one untracked file.
- **The floor is checked on the artefact**: `LSMinimumSystemVersion` 15.0,
  every Mach-O arm64 with `minos` ≤ 15, every metallib ≤ 15.
- **Versions** live once, in `Tools/gen-project.py` (`MARKETING_VERSION`,
  `BUILD_NUMBER`).
- **Signing.** Hardened runtime, empty entitlements, ad-hoc signed. Releases
  are GitHub prereleases as zips; the notes carry the `xattr` quarantine
  command. `package.sh` exits 1 without a Developer ID, by design.
- **Updates.** Settings ▸ General checks GitHub's latest release on request
  (RFC-021). The app contacts nothing else, ever.
- **Licences.** `Tools/bundle-licenses.sh` copies GPL-3.0, CC BY-SA 4.0 and
  Apache-2.0 into the bundle; `LicensingTests` and the pre-build phase check
  they are readable where About reads them.

---

## 6. Where the time goes

At 45 MP on an M3 Max a live reprint is ~0.01 s and a full render ~0.87 s
(§8.7). The largest cost on the open path is Core Image rendering the RAW to a
float bitmap, not the engine.

The model is **spatial-dominated**: halation and DIR diffusion were the two
largest nodes in the reference's 12.9 s 45 MP profile, and neither fuses.
Per-node engine timings need `SPEKTRAFILM_NODE_TIMINGS=1` (§8.9).

---

## 7. The app (`modern_UI/Spektrafilm`)

SwiftUI for panels, AppKit for windows and keys, Metal for the canvas.

```
Model/        Session · Params (Layer 1, the wire) · Adjustments (Layer 2) ·
              Geometry · Sidecar · StockCatalog · Latitude · ToneMask
Import/       Library · ImageDecoder (Core Image) · FramePipeline · ThumbnailCache
Canvas/       Renderer · Shaders.metal (layer2 · geometryResample · histogram ·
              canvasFragment) · ColourManagement · overlays
Service/      EngineClient (§8) · RenderScheduler (sent-vs-wanted coalescing) ·
              EngineMessage (engine errors in words a user can act on)
Export/       ExportPage · ExportRecipe · Exporter · SoftProof
Agent/        AgentTools (the one tool table) · AgentWorkspace · AgentCLI · MCPServer
Panels/ Controls/ Windows/ Theme/   the interface, drawn to the v4 layout
Localization/ English · 简体中文 (enum display names stay English; tests pin them)
Diagnostics/  Log · JobLog · MemoryArena · MemorySampler · DiskCacheStore
```

### 7.1 The editor window

The toolbar and filmstrip span the window. The canvas shares the middle row with one
resizable inspector and a permanent tab strip on the far right. Open a tab to
switch in place, or press the active tab again to give its width back to the canvas.
Each visited page retains its scroll position and its sections use their existing layout keys.

| tab | controls |
|---|---|
| Presets | Searchable thumbnail presets, categories and favorites, selectable save scope, updates, batch application |
| Pre-Dev | Simulate Capture switch, input balance, RAW controls, film format and optional tone mask. Simulation adds latitude, metering, film exposure, scene placement and scene curve. |
| Film | Film and paper stocks, grain, enlarger |
| Post-Dev | Global, shadow and highlight white balance, exposure (clipping warning, clarity, texture and single-frame vignette), HSL with point color, channel mixer, curves, colour wheels and strength, local masks when enabled |
| Effects | Film edge, light leaks, date back, scratches, dust and aging textures |
| Crop | Framing, rotation, flips, perspective, automatic and guided alignment, composition aids and gate preview for one photo, or placement and pair controls on a half-frame pair |

When the photo outgrows the canvas, its navigator appears in the upper left. Returning to fit or below fit fades it out.

Costs, precisely:

| change | costs |
|---|---|
| Camera Temperature · Tint · Lens Correction | a re-decode (`CIRAWFilter`), then a render |
| other film, print and Pre-Dev parameters | a `params_delta` and a render |
| Post-Dev | one draw |
| Crop · Straighten · turns · flips | One draw per edit. Confirming a film gate or a cropped date back rebuilds the negative. Otherwise the exporter applies geometry to the print. |
| Original (⎵ held) | one draw — shows the decode instead of the print |

- **Film Format is not metadata.** Format, side and length become one number
  — the frame's long edge in mm — and the engine divides its µm quantities by
  it. Call the same photograph 35 mm and its grain is coarser, correctly.
  Cropping does not change it unless `recalculateEffectsAfterCrop` is on.
- **White balance.** RAW temperature and tint are native decode settings.
  Input & Latitude adds relative corrections to flat and RAW inputs alike.
  Auto estimates a one-shot correction from linear P3 midtones. The picker
  maps from the cropped output to the decoded image. Both store the same
  two numbers and leave RAW temperature, film profiles and filter packs alone.
  The enlarger controls paper filtration. Post-Dev adjusts the scan globally
  or by tonal range. See API-SPEC §22.1 for ranges and defaults.
- **Clipping warning.** The canvas fragment shader flags zero RGB and
  any channel at the upper limit after preview gain and before paper.
  It skips original/before pixels and the crop editor. The export geometry
  pass shares that shader and leaves the flag zero. The view setting is
  independent of soft proof statistics, the sidecar and the edit history.
- **Latitude** reads the scene histogram *after* Scene Placement's curve
  (`spk_scene_latitude`'s `placed_fractions`) and says why when it cannot
  measure, rather than going blank. On a single photo, dragging between its
  dashed boundaries moves both together and adjusts Film Exposure. Input & Latitude
  shows a highlight or shadow protection hint without changing the selected
  automatic meter. The first developed print opens this control at the lower
  left once latitude has been measured. An untouched overlay folds after six
  seconds into the exposure icon next to zoom. Hover, focus and adjustment
  keep it open. Subsequent prints update the readout without reopening it.
- **The interface scales** (`ui2.interfaceScale`); label columns scale with
  the type.

### 7.2 The two layers

| | Layer 1 | Layer 2 |
|---|---|---|
| what | film, paper, camera, enlarger, placement, mask | exposure, curves, colour balance, WB on the scan |
| where | the **engine** | a **Metal kernel in the app** |
| cost | ~14 ms at the 2560 default, ~0.12 s native | sub-millisecond |

A Layer 1 edit sends a `params_delta` and waits for pixels; a Layer 2 edit
never leaves the app. Putting a control on the wrong side is the difference
between a slider that tracks the mouse and one that does not.

`FilmParams.wire` is the one place Layer 1 field names live, each tagged
`shoot` or `print`. `ParamsTests.testWireNamesMatchTheServiceSchema` and
`parity_schema.py` pin them: **a rename fails a test instead of silently
rejecting every delta.**

Clarity and texture operate on encoded print luminance before the global tone
pass. The two edge-aware neighbourhoods scale with the image's long edge.
Point Color samples a 3×3 region after vibrance, immediately before HSL.
The eight bands and the sampled color use the same input. The range mask is
canvas-only. The optional output sharpening pass runs on resampled pixels
in `Exporter.filePixels` for both proof and file, before profile conversion.
Film edges, dates and paper borders disable sharpening for that frame.

Post-Dev also offers eight cyclic hue ranges (red, orange, yellow, green,
aqua, blue, purple, magenta), with hue, saturation and lightness in encoded
ProPhoto RGB. The global HSL pass follows tone/colour balance and precedes
curves; neutral settings bypass it exactly, grey is untouched, and values
outside the working cube are preserved until the existing final clamp.
Its independent uniform block also carries opt-in vibrance and a 3×3 channel
mixer; it does not enlarge local masks. New neutral controls bypass exactly
and keep the existing CB/HSL order. A separate pre-film Scene Curve follows
Scene Placement on a ±8-stop log exposure axis, before spectral upsampling;
it is not Layer 2. See API-SPEC §22 for the wire, pair scope and defaults. Large local-mask
arrays bind a Metal buffer instead of exceeding `setBytes`' 4 KiB limit.
Saturation scales the existing saturation with a smooth roll-off near the
gamut boundary. Lightness scales with the original RGB channel spread, fading
out for near-neutrals. Tone masks clamp their weights before squaring them,
leaving RGB headroom intact for later stages. Stored HSL values retain their
ranges. Non-neutral edits use the corrected response on the next draw.
Older sidecars without HSL load neutral. The Post-Dev clipboard group copies
the complete grade and is included in a fresh selection. Shared CLI/MCP
schema exposes all 24 values; undo/redo restores the grade without a film render.

The Crop inspector edits perspective for single RAW and ordinary photos.
`decode.perspective` holds both tilt angles, aspect, scale, shifts and the fill
constraint in upright source coordinates (API-SPEC §22). The sliders follow
quarter turns and reflections on screen. Both the scene-linear and original-display
images use the same correction at the source dimensions before any film cut.
Neutral mappings skip resampling and preserve historical cache keys. Earlier
two-angle edits default to constrained fill. Pairs ignore perspective while
retaining each source's settings. Clipboard and presets can opt into
perspective independently of RAW interpretation and lens correction.

`CropWorkspace` holds one photo's geometry and perspective draft. The canvas
and pointer use the same oriented edit space. The draft samples the inverse
projection in Metal, including the histogram. An uncut, uncorrected print can
keep its grade. A film cut or a changed prior correction needs an uncut decode.
The analysis runs off the main actor and discards results after further edits.
Return commits both fields in one history step. Escape abandons them. Changing
photos or entering export finishes the current draft first.

### 7.3 Resolution: two states, not a ladder

- **Preview:** interactive renders use the preview long edge — 3840,
  2560 (default), 1920 or 1080 — the engine's `live` tier.
- **Original:** the first live print of a single RAW in the project editor
  schedules a native render after 120 ms. Later edits, exposure gestures,
  pairs, double exposures and batch jobs keep the 400 ms delay. A superseding
  edit or selection invalidates the pending result. One alive at a time.
- **Zoom selects neither** (2026-09-12). The canvas is soft above the preview
  edge until the original lands — the `preview` badge — and `full` means the
  frame is on the canvas at its own size, at any zoom.

With Simulate Capture enabled, the open Input & Latitude card automatically prepares the selected frame
after a short browsing pause. Hidden cards do not initiate development.
The latitude plot and film exposure sliders share a live-tier exposure draft.
One synchronous EngineClient actor call renders and restores the original EV.
Only the canvas grades the draft texture. The print store, history and export
keep the committed image. Release uses a native render when the draft matches,
or a live print followed by normal resolution escalation when the slider moved
ahead. Input re-decodes hold the prior print through the new develop.

45 MP, grain and glare off: a live reprint is 6.2 ms at 1600, 13.7 ms at 2560,
121.7 ms at 8192.

### 7.4 What the app does not do

- **No display transform.** The canvas layer is tagged ProPhoto RGB and
  ColorSync converts for the display (§7.5).
- **No post-print editing beyond Layer 2.** The product edits the physical
  process; retouching belongs to other software.
- **No masks, for now.** Built, withdrawn behind `FeatureFlags.masks = false`
  pending a redesign; the flag also stops sidecar masks reaching the kernel.

### 7.5 The colour chain, end to end

RFC-018. One working space, exactly one conversion per destination.

| # | stage | space |
|---|---|---|
| 1 | RAW decode (Core Image first, bundled LibRaw on unsupported RAW) | linear ProPhoto float32 |
| 2 | engine ingest | `io.input_color_space = "ProPhoto RGB"`, no decode |
| 3 | engine interior | **no RGB space** — spectra → log exposure → density → print density → scan |
| 4 | gamut compression | CAM16-UCS into ProPhoto RGB |
| 5 | engine output | **ProPhoto RGB, CCTF encoded** — the working space |
| 6 | Layer 2, curves, geometry | ProPhoto RGB encoded |
| 7a | canvas | layer tagged ProPhoto RGB; **ColorSync** converts to the display |
| 7b | export | one output transform: CAM16 into the recipe's gamut, then its TRC; tagged, written, **no Core Graphics conversion** |
| 7c | soft proof | the same transform, at the file's own resolution |

- **No RGB working space inside the engine.** ProPhoto is the ingest and output
  colorimetry, not an intermediate.
- **Whatever goes in, ProPhoto comes out**, so every other space is a
  compression of the output — which is why the gamut mapping belongs to the
  export, not the display.
- **The app reads the resolved output space** from the `open` reply
  (`Session.workingSpaceName`) and never assumes it (`AGENTS.md` trap 28).
- **The one trade:** the canvas clips out-of-display colour (ColorSync, matrix
  profile) where the export rolls it off — 0.0012 % of a neutral frame. The
  file is the thing that does not move.
- **The TIFF default is Display P3**, which costs ~11 % chroma irreversibly
  before grading starts. Choose ProPhoto in the recipe for a file you will
  grade further.

**Versioned input and adaptive metering (2.0 branch).** A photograph without an
existing sidecar starts with `params.simulateCapture = false`, a dormant
`adaptive` meter and `decode.rawInterpretation = shadowNeutralV1`.
In direct mode, `Sidecar.renderDecode` uses as-shot white balance and
bypasses capture-mode color correction. Eight zero-default sliders apply
a uniform linear gain of 2^EV and normalized warmth/tint gains to both
the linear and display decodes, followed by a Core Image Metal kernel
for log-luminance contrast, midtone brightness, highlights, shadows and
saturation. The pivot is linear 18% grey. Neutral edits bypass both passes.
Old disabled manual settings decode to zero. A pair uses the same manual values on each
source. Capture mode retains its own white balance. The effective settings
feed preview, print cache, preset previews and export.
Direct exposure sends zero film compensation, disables metering and both scene
placements, and sends an identity scene curve through the existing wire.
The saved values stay intact. Pair gain is bypassed before upload.
A missing mode field in an older sidecar or preset means simulation enabled. The RAW setting changes only CIRAWFilter's
shadow bias to zero, in both linear and display decodes; baseline, exposure and
white balance keep their existing meanings. These are independent edits: switching
meter does not change decode. Old sidecars and recipes missing the new decode
field retain `legacy`; the low-level `FilmParams.default` stays unchanged for
compatibility. Reset Film Settings selects direct exposure while
preserving decode, as before.

Adaptive uses the frozen relative highlight/primary-face equation and a maximum
0.5 EV restoration toward balanced after measuring a valid face. Vision revision 3
locates faces on the corresponding upright display decode at a 1600-pixel long
edge, using four fixed overlapping tiles only after a successful empty full-frame
request. Detection errors fail the develop; successful `[]` is legitimate no-face
evidence. Face brightness, eligibility and primary selection remain in the engine.

The host detects in the same source domain as its actual linear `EngineFrame`,
after perspective correction and any crop/turn/flip baked into a film/date frame.
Ordinary post-print crop/rotation remains downstream. Adaptive pair meters use each independently framed source's linear/display
recipes before pair placement, at the source's framed dimensions. The ordinary
engine meter performs its own 1600-pixel downscale, independently of Vision's
rounded display preview dimensions. Moving/scaling
a frame in its hole reuses its measured EV, so exposure cannot pump; source
white balance, input version or geometry changes invalidate it. The legacy
meters retain their composed-hole 1024 input and cache keys. Embedded previews
are never used as face evidence. Retaining the canonical CI recipes avoids a
second filter construction, but their first render can still trigger demosaicing.
Each decode memoizes normalized boxes per framing and encodes the dimensions of
each engine tier separately. A project-local memory cache (128 entries) also
reuses successful single-photo detections, including empty results, across
decodes. A hit requires the same path, file fingerprint, adopted decode settings,
detector, baked crop and display extent. Pair sources keep their existing rules.
The cache holds only detection data and is replaced when the project closes.
The engine receives the boxes atomically through the face-aware open C ABI
and shares them across live, full and export renders of that session. They are absent
from sidecars, undo snapshots, clipboard and Agent edits. Adaptive finished-print
and pair-meter identities include the detector/equation version; legacy decode
cache configuration omits the new field and retains its historical bytes.

The shared develop and the preset worker each own their preparation task.
Cancellation reaches the checkpoints around Vision requests and before the
full float buffer allocation. An in-flight synchronous call can finish. The
next checkpoint stops obsolete work, and the session checks the current
decode again before publishing. Cancelling a single waiter leaves the shared
develop available to its other callers.

### 7.6 State: what lives where

| what | where | survives |
|---|---|---|
| interactive project | `~/Library/Application Support/FrameMatter/Projects/<UUID>/project.json` references originals, selection, order, filter, sort and cover. `Edits/` and `Pairs/` hold independent settings and half-frame definitions | relaunch and cache eviction |
| legacy and agent edits | one sidecar per frame in `~/Library/Application Support/FrameMatter/Sidecars/`, named `<file>-<sha256(path)[:16]>.spektra.json`. Import snapshots existing edits into the project | independent of project changes |
| app settings, layout, interface scale | `UserDefaults` (`ui2.*`, `diag.*`) | everything |
| decodes and finished prints | the disk cache (§4) | until evicted; deleting it costs speed, never work |
| the session log | `~/Library/Logs/FrameMatter/` (RFC-016), settable | its retention settings |
| an export's job log | `<file>.joblog.jsonl` beside it — **opt-in** since 2026-09-26 (Settings ▸ Diagnostics) | — |

Before the window, CLI or MCP opens its stores, FrameMatter copies missing
legacy sidecars, pair definitions, ordering, export recipes and session logs
to the new locations. It rekeys pair edits and keeps the originals as backups.
An import marker prevents restoring intentionally deleted edits on later launches.
A custom log directory stays selected. When no new cache store exists, the
old store moves as a unit. SQLite payload paths are rebased on open before
garbage collection. An existing new store takes precedence.

On macOS the boot window starts migration off the main actor before constructing
`Session`, opening diagnostics, or restoring a project. The bar counts completed
operations, including each file and the final storage marker. A failed attempt
keeps the window open for Retry or Quit. Retry inventories the remaining work.
Finder opens are queued until success. Only engine warm-up has a 20-second
handover deadline. Headless entry points report migration errors on stderr.

The interactive app installs a `ProjectLibrary` on its session. The manifest
and each sidecar are written atomically. Changing projects flushes pending
edits, clears selection, history and in-memory textures, and switches the
sidecar watcher. Duplicating a project remaps pair URLs into the new directory.
Deleting a project moves only that directory to Trash. A missing original
keeps its place until relinked. A processed frame without a cached print is
developed again when opened.

Ordinary single-frame finished prints use the `single-print-3` namespace:
source file identity, effective decode (as-shot readout numbers excluded),
Layer 1, engine version, tier and live edge identify the pre-Layer-2 RGBA16
pixels. RAM restoration and disk restoration check the same key; async renders
keep the key captured when issued. Ambiguous older prints go cold. Pairs,
engine-cropped film/date edges, no-film, DI and scan-film bypass these ordinary
cross-frame/persistent print shortcuts until their complete producer inputs are
represented; their existing current-session full-render paths remain separate.

Nothing is written into the photo's folder except exports. A develop writes
the sidecar and changes the exposure meter's input, so a test opens a **copy**
of a fixture, never the fixture.

### 7.7 Surfaces that show the frame

Every surface that shows a frame shows the canvas's frame. This is the rule
the navigator broke while every suite was green (§9).

| surface | shows | from |
|---|---|---|
| canvas | the output: geometry applied at draw | `Renderer` |
| navigator | the cropped, turned frame only — it is a map of the canvas | the thumbnail through `Geometry.outputToSourceTransform` |
| filmstrip, export strip, export grid | the **whole** photograph, the outside of the crop under an 82 % mask, turned and flipped (Capture One's behaviour) | `CropMaskedThumbnail`, with `Session.thumbnailGeometry(for:)`: the live geometry for the open frame, the saved one for the rest |
| histogram | The selected crop, with any draft projection applied | `encodeHistogram`, pinned by `SurfaceAgreementTests` |
| exported file, agent preview | the output, via `Exporter.filePixels` | pinned by `SurfaceAgreementTests` |

`ThumbnailCache` holds a print thumbnail. If the film gate or date already
cut that print, the filmstrip uses identity geometry, including during editing.
Other prints carry the full frame and each surface applies its own geometry.

### 7.8 Export

- **A recipe** is format, depth, colour space, long edge, naming and folder
  (`ExportRecipe`). The export page proves the file at its own resolution
  before it is written (soft proof, §7.5 row 7c) — measured identical to the
  file, pixel for pixel.
- **CAM16 cold setup can read qualified float64 artifacts** from that engine's
  resource root on macOS. Version, constants, matrices, grids and checksum must
  match; otherwise the unchanged serial computation runs. Six tracked tables
  add about 2.2 MB, need no runtime Python and do not change the knee or hot
  in-memory setup cache. Linux/Vulkan retains its original computation.
- **TIFF compression is per recipe.** Ordinary 16-bit TIFF accepts LZW (5,
  including missing fields in older recipes) or uncompressed (1). Both use
  the same pixels, metadata, preview-page and atomic writer. DI stays on its
  existing dedicated route. CLI/MCP use the saved recipe by name.
- **Export window.** The right rail edits per-recipe drafts until Update or Save As. The scope and exclusions are local. The horizontal strip, grid and batch all use filmstrip sort order. Fit bounds the display copy. Actual Pixels asks for the full proof and divides pixel dimensions by display scale. Optional JPEG simulation uses an in-memory ImageIO round trip on that copy.
- **Preflight and recovery.** `ExportInspection` checks inputs and destinations on a worker. Overwrite applies only to discovered conflicts. `ExportRemainder` retains original indices for failed and pending jobs within the results sheet. The original batch date and reserved paths survive retries.
- **Batch is a loop, one frame at a time** (`ExportPage.perform`): select →
  `ensureDeveloped` → `Exporter.export` → next. No queue, no parallelism, no
  database: one full render's peak, not N.
- **The batch holds the frame.** The exporter writes *whatever frame is open*,
  so while `Session.batchExporting` is set every person's way of changing the
  open frame or the picked set is a no-op, the editor takes no hits, and agent
  tools that touch a frame are refused. `select` itself is the run's own door.
- **Stop** cancels between frames; a frame being written is finished whole.
- **Files land whole.** `Exporter.write` finalises to a hidden
  `.<name>.partial-*` and moves it into place, so a crash never leaves a
  truncated file that a `.skip` recipe would keep as "already exists".
- **Source metadata is a side channel.** Export snapshots TIFF camera identity,
  EXIF, GPS, IPTC, lens auxiliary information and descriptive XMP from the
  selected source before awaiting pixels. `ExportMetadata` supplements the three
  EXIF timezone offsets with bounded TIFF/ARW or JPEG APP1 reads when ImageIO
  omits them. Output dimensions/orientation/ICC belong to the exported pixels;
  old thumbnails, RAW layout and HDR gain-map references do not travel. Some
  ImageIO-unsupported GPS descriptors and the original software value are kept
  under the `fm` source-metadata XMP namespace. Typed shooting values still feed
  the date back and gate (`ShootingData`); the full metadata never enters the engine.
- **Export feedback is a persistent sheet.** It opens before work with a large
  progress bar (indeterminate for one frame, completed-frame count for batches),
  then becomes success, notices, failure or stopped. A fast export still needs
  Done to dismiss the result; skipped files are not reported as successful writes.
  Encoding and atomic file writing run off the main actor so the sheet can animate.

### 7.9 Agents (RFC-026)

```
FrameMatter           the window
FrameMatter cli <cmd> one tool call, JSON out   (installed as `framematter`)
FrameMatter mcp       a Model Context Protocol server on stdio
```

- **Parity by construction.** All three run `Session` in the same binary:
  open is `Session.open`, process is `solveNow`, export is `Exporter.export`,
  and the editor uses the same sidecar format in its own project directory.
  Agent changes to the legacy store don't rewrite existing projects.
- **`AgentTools` is the one table** of tools, arguments and commands; the CLI
  and MCP are two encodings of it.
- **Off by default.** Every tool is refused until Settings ▸ Agents turns
  access on, and while a batch export runs.
- A patch is validated whole before anything is applied; ranges are the
  interface's ranges.

### 7.10 Keys

Capture One's single-key shortcuts (V/H/C tools, ←/→ frames, `,`/`.` zoom,
Y compare) are menu items, and AppKit offers a key to the menu **before** the
focused text field — measured: a modifier-free ← fired "next frame" from
inside a field. `TypingKeyGuard` is a local key monitor that sends typing keys
(characters, arrows, delete) straight to a focused editable text view.
⌘/⌃ combinations and Return, Enter, Esc, Tab still reach the menu.

### 7.11 Film Edge and Date Back (RFC-032, RFC-031)

The still-photo gate control is now **Another Frame / 换一格**: it combines
four measured edge silhouettes from two owner-supplied scan groups, selected by
the saved gate seed (zero falls back to the frame seed). Full/half/third/quarter
sample lengths are drawn randomly on every refresh and saved with the gate seed.
The visible slider continuously adjusts 1.0×–4.0× contour depth without changing
the saved gate or scan. Another Frame retains depth and redraws the gate, sample
length and film advance. On 135 film, it also draws a different saved roll
offset in whole perforations. This shifts the factory print on both sides
along the existing grid and can bring neighbouring frame numbers into view.
The hole mask, perforation light and wear continue to use the same grid.
Older sidecars start at zero offset, and presets keep the target's offset.
Presets transfer depth but preserve the target photo’s seed and sample length. The square/rounded family picker and camera-number row
are hidden. Assets live in `engine/resources_product/gate_edges`; compiled
arrays in `pipeline/gate_edges.h` make runtime file loading unnecessary.
Reprint, reopening, previews and export share the same contour. Legacy explicit
families remain readable until Another Frame restores the automatic measured
gate; cinema-specific formats and full-width exposure keep their existing gates.

- **The film is the canvas.** With a film edge on, the engine is handed the
  decode **cut by the crop** and returns the whole film canvas — gate, rebate,
  holes. The crop is therefore in the negative: `FilmParams.cutsFrame`
  is the one question ("is the engine's frame cut?"), `Session.canvasGeometry`
  is the identity while the film shows, and the crop tool frames the decode
  over the film print (`filmEdgeFraming`). The date alone, under a crop, a turn
  or a flip, cuts the frame the same way. A live or full print arriving while
  editing cannot replace the original photo dimensions. The optional film
  preview places the draft under the engine's gate and picture mask. In-frame
  date text is a placement guide. The engine exposes the final date on commit.
- **Formats** are the engine's table (`overscan.cpp` `kFormats`): 135, 135
  half, XPan, 645, 6×6, 6×7, 6×8, 6×9, 6×12, 6×17. The gate's shape, the edge
  print and the frame number are per stock, measured on the owner's strips;
  the edge text is the film's own words (`Session.edgeText`), never its
  marketing name, and the engine prints no maker's name of its own.
- **A re-decode holds the film.** A white balance change, or a pair's frame
  moved, re-decodes the frame; the bare decode is another shape with no film,
  so it is not put over a film canvas a develop is about to replace
  (`Session.holdsFilmCanvas`). Without a film edge the new decode is shown at
  once, as before.
- **Independent lettering halo** is an explicit Film Edge switch, off for
  missing fields and new photos. It separates only the factory mark exposure
  from camera lens blur and scene halo controls; dates remain in the scene.
  Both exposures share development, DIR and grain. See API-SPEC §13 for the
  upstream 2.2.0 look constant and retained striped/Vulkan rejection. Only the
  new boolean is copied with Film Effects; seeds, format and framing stay local.
  The temporary RGB float32 plane lives from overscan to `film_blurs` and is
  absent when disabled or no factory marks rasterise. Its retained storage is
  12 bytes per canvas pixel (plus transient halation working images), released
  before development; it is never added to a long-lived cache/checkpoint.
- **The print stamp carries the framing** (`Session.printStamp`), because the
  same parameters with another framing is another picture.

The left rail's **Light Leaks** card (2026-11-07, between Film Edge and
Scratches & Dust) owns `FilmParams.lightLeaks`: independent activation, two
approved appearances (`rim`/`halo`), and separate saved values/seeds per style.
`LightLeaks.swift` migrates the older approved settings from `scratches` on
legacy decode. `LightLeakSection` only changes that state; wear and dust keep
their own card, switch and seed. The native `scratch_leak_enabled`/`seed`
fields preserve old-client defaults while giving the app independent gating
and a dedicated GPU light seed. API-SPEC §18.1 records migration and the wire.

Wide material light (2026-11-07) is the second group in that card. Its print-layer
`wide_leak_*` wire feeds a scan-look node after EDR, before CCTF. The node uses
processed local RGB16 textures, sRGB Screen plus high-strength white lift, then
converts back to the selected output space; the material profiles are untouched.
Film alpha keeps perforations/carrier clear. Forty-one local material choices (ten original, 27 reviewed variants, four Onetake JPEGs) live
in ignored `engine/resources/local_light_leaks`, prepared explicitly by
`engine/tools/prepare_wide_leaks.py`, with no Python at runtime/build. Their
redistribution is unverified; the release packager rejects the local-only folder.
The normal source build remains valid without them, with a clear unavailable
message. All wide materials use natural Screen up to 70%, followed by an enhanced white tail; new settings default to 70% strength with the switch off. Onetake uses anchored Cover and persisted window flips, while the other groups retain their placement controls. API-SPEC §18.2 holds the binary format, controls and platform boundaries.

The independent **Aging Textures / 做旧纹理** card follows Scratches & Dust.
Five local full-frame scuff/scratch textures have their own switch, strength,
quarter-turn rotation and mirror state (`FilmParams.agingTextures`), require no
Film Edge, and can coexist with the existing random density dust and light leaks.
An optional border-only scope uses the existing unexposed-gate/film mask and
bypasses without Film Edge; the exposed photo and holes remain protected.
Dust amount extends to 400%, preserving the original 0–100% density and seed.
Native print_output composites them after wide light and before encoding, in
sRGB-encoded Screen with a linear 0–1 contribution and a separate texture cache.
They share preview/export and per-photo persistence; DI excludes them. Source-canvas
mapping means later geometry crops the appearance too. See API-SPEC §20 for
orientation, resource checks and local-only provenance.

**Paper Border / 相纸边框** is a per-photo output effect after the grade and crop.
INS W, INS 2, INS 70 and 120 SG use upright paper with a centred, aspect-filled
opening. The page keeps the cropped image’s long edge and respects the export
recipe’s size. The canvas and ordinary export draw the same Metal fragment in
the print working space. The crop tool and Original show the underlying photo.
The optional sidecar field `paperBorder` is absent when off. Cineon DI masters
use the dedicated negative export route.

The local artwork under `Resources/PaperBorders` comes from the archived
NOMO CAM 1.8.8 camera packages 1, 3, 46 and 16. The SG copy uses adjacent
paper grain to replace the lower-right lettering while retaining the original
alpha. FrameMatter has no recorded redistribution grant for these four images.

### 7.12 The half-frame pair

- **A pair is a file**, `.spektrapair` JSON under `Sidecars/Pairs`, and its URL
  is a filmstrip `Frame`. It references two frames; it does not own them.
  Its look is an ordinary sidecar for that URL.
- **Its decode is composed** (`PairComposer.decode`): each frame decoded with
  its own white balance, framed by its own geometry, placed under its hole
  (`Hole.placement`: scale, x, y, quarter turns) on one piece — the gap black
  — no longer than one frame. Each hole is rendered once and kept, keyed on
  everything its pixels depend on; the display side is the files' embedded
  previews. One decode and one engine session, as for any frame.
- **One meter reading per hole.** The engine's meter would read both pictures
  and the gap as one scene, so each hole is metered alone and its gain applied
  to the piece (`PairComposer.exposed`; the engine's auto exposure is exactly
  a gain of 2^EV), with the engine's own meter off.
- **Per-frame print.** One negative is printed up to three times in one actor
  call (`EngineClient.renderLayers`), graded, and cut together by a Metal
  kernel (`Renderer.compositePair`). While no frame prints or grades for
  itself (`pairIsLayered`), the piece is one print and none of this runs.
  A native render is kept under a stamp that carries the frames' own prints.
- **The rails act on the picked frame** (`focusSide`): meter, Film Exposure,
  white balance and lens correction (written to the frame's own sidecar —
  the shot is the frame's in every pair and alone), Scene Placement
  (`scene_latitude_split` and the `_b_` fields), the Enlarger and Post-Dev,
  with a *Frame / + Film* scope. With the film picked, the Enlarger moves
  every frame's own print with it. A section never vanishes on a pair.
- **A crop gesture is one write.** A drag, a scroll, a pinch or a slider shows
  the frame's framed preview under the hole at once (`PairDrag`), is written
  when it rests — one undo step, one save, one develop — and stays up until
  that develop lands. The zoom holds the point under the pointer; the piece's
  size does not depend on a placement's scale.

### 7.13 The library: order, selection, sync

- The photo strip's control row holds Import, the processing-status filter,
  the filename or custom sort, and the selected and total counts. Collapsing
  the thumbnails leaves the controls available. Export is on the top bar.
- The strip and previous/next navigation follow the filter and sort.
  Changing the filter keeps the open frame and picks. Select All picks the
  visible frames, and export walks the picked frames in the chosen order.
- **Order is the folder's.** A thumbnail dragged over another takes its place
  (`Session.moveFrame`); the order is one small file per folder under
  `Sidecars/Order` (`FrameOrder`), laid over the listing on open. Frames it
  does not name stay after their neighbour. Filename sorting leaves that
  order intact until a thumbnail is dragged into a new custom position.
- **Queue import** (`Session.addToQueue`) appends external drops, Import
  selections and Finder requests in the current display order. Duplicate
  paths are skipped. A single file becomes current unless a multi-selection
  is active. Internal thumbnail drags retain reorder and pair placement.
  File → Open starts a new queue. Removal uses the clicked photo or its
  selected batch, keeps edits and originals, and never invokes pair deletion.
  The filmstrip occupies the canvas column and the inspector reaches the bottom.
- **Selection sync** appears below the editing inspector when multiple frames
  are picked. Clicking a picked thumbnail switches the source without changing
  the set. Clicking outside the set starts a new selection. The sync scope
  uses its own saved item IDs. New presets independently select stock,
  film traits, printing and grade by default. Presets with no item list still
  use the original group and effect flags until their scope is edited.
  The inspector and preset sheet share the card order in PresetSection.
  PresetItem identifiers remain independent of the display hierarchy.
  The sheet shows both input modes and leaves the crop with the target.
  The footer can create a new preset from the sync selection. Thumbnail
  rendering starts with a clean input and keys its fallback by saved scope.
  Applying a preset still merges checked fields into the target.
  Sync writes the current frame to the other selected frames. There is no batch undo.
  Film & Paper enables simulation and requests a first print even for equal
  settings. Offline targets persist that request as stale. A decode change
  defers development until the new pixels arrive.
- **Canvas processing** shows a non-interactive capsule after 500 ms of
  continuous work on one photo and expands after 3 s to show stage, elapsed
  time and an indeterminate activity line. Switching stages preserves the
  clock. Film exposure previews and direct input exposure edits show the
  capsule immediately while work is outstanding, including the final render.
  Other slider, curve, wheel and latitude drags suppress the overlay through
  their deferred renders until 600 ms of idle time. Exports have their own UI.
- **ScrubSlider** uses a reversible response for colour, exposure, grain and
  scene placement. On either side of the reset point half the distance covers
  one quarter of the available values. Option scales drag distance by 0.25.
  Text input, saved settings and the engine continue to use parameter units.

---

## 8. The native engine

RFC-014, implemented 2026-09-10. Read `rfc/RFC-014-native-cpp-engine.md` §8
before changing any of this.

### 8.1 Layout

```
engine/include/spektrafilm/spk_engine.h   the whole C ABI
engine/src/core/        setup maths — no GPU, no pixels, testable alone
engine/src/gpu/         gpu.hpp (the interface) + the Metal backend
engine/src/shaders/     the kernels; built by build.sh, not Xcode
engine/src/pipeline/    pipeline · scene_latitude · contrast_mask · blur · engine (the C ABI)
engine/tools/           bake_resources.py
engine/tests/           seven parity harnesses, three C++ drivers, the math guard
engine/build.sh         lib | dylib | metallib | tests | bundle | all
```

The engine compiles **into the app target**; `Tools/gen-project.py` lists its
translation units, so a new `.cpp` needs the generator or it is silently not
compiled (a link error, not a missing-file error).

### 8.2 The C ABI

1. **Nothing throws.** Every entry point is `noexcept`; failure is a negative
   `spk_status` plus `spk_last_error`.
2. **Ownership never crosses**, with one exception: `spk_result.texture` is
   returned **+1**, because the app caches textures and a texture the engine
   reused would silently become a different photograph. Swift takes it with
   `takeRetainedValue()`.
3. **Parameters are JSON** — except `spk_print_lut_table`, which hands out an
   engine-owned pointer to 431 kB of float32 for the `.cube` writer.

A C ABI rather than Swift's C++ interop: ABI-stable, narrow, and callable from
`ctypes`, which is what lets the parity harnesses drive the **shipping binary**.

### 8.3 The GPU layer

Five verbs — alloc/upload, dispatch, flush, read, texture — and nothing above
`gpu.hpp` names Metal.

**Buffer lifetime is the part to understand first.** A pooled buffer
(`gpu::BufferRef`) is handed out again only when **free** (last handle dropped)
and **idle** (its last command buffer completed). The first version checked
only the first: 25 of 27 render-parity cases wrong, no crash, no error.
Reclaiming only at frame end instead cost 6.4 s and 3.2 GB at 24 MP against
0.4 s — which looks exactly like a CPU fallback and is not one.

### 8.4 The kernels

MSL, compiled by `engine/build.sh` into `spektrafilm.metallib`, **not** by
Xcode: the app sets `MTL_FAST_MATH = YES` for its canvas, and inheriting it
drifts `exp` and fma contraction past the float32 bar, silently.
`spk_math_probe` computes `a*b - a*b` — exactly 0 under fast math — and
`spk_engine_create` refuses to start if it is; `check_math_guard.sh` proves the
guard can fire.

### 8.5 Caches, and why a slider is fast

| what | why it is expensive | keyed on |
|---|---|---|
| CAM16 `C_max` table | ~830,000 CAM16 inversions | output colourspace |
| Hanatos `tc_lut` | 192×192×81 contraction + a ray-polygon remap | stock **and the sensitivity array** |
| the session's negative | the whole film side | invalidated by a `shoot`-layer edit only |

The `shoot`/`print` tag on every wire field is therefore a correctness
concern: a `print` edit reuses the negative, a `shoot` edit must not.

### 8.6 Parity: what is measured

All seven harnesses drive the shipping binary through `spk_ctypes.py` against
the upstream Python oracle.

| harness | holds | result |
|---|---|---|
| `parity_setup.py` | 227 setup quantities | 0 failed, 86 bit-exact |
| `parity_schema.py` | wire schema + digested params, 6 stock pairs | identical (one recorded `KNOWN`) |
| `parity_render.py` | 27 configurations, 1 MP | 0 failed, max 2.3e-5 |
| `parity_session.py` | every wire field on a *live* session | 0 failed |
| `parity_grain.py` | grain mean/std/skew at 9 densities | 0 failed |
| `parity_exposure.py` | the meter's four modes | — |
| `parity_lut.py` | 8 print tables, LUT apply, DI normalisation | tables bit-exact, max 8.0e-6 |

The render bar is **measured**: 3e-5 absolute, because the validated Python
Metal core itself reaches 1.9e-5 on the same frame. Do not tighten it to
float32 epsilon; do not loosen it without saying what you measured.
`parity_session.py` exists because a fresh session per case never took the
user's path — open once, move sliders — and that gap hid a bug that broke
twelve print-layer fields. `build.sh dylib` does not rebuild the C++ drivers:
rebuild them, or three harnesses grade a stale engine green.

### 8.7 Speed and size, measured

45 MP, warm, M3 Max:

| tier | first | reprint | LUT flip |
|---|---|---|---|
| live 1600 px | 0.13 s | 0.01 s | 2.0 ms |
| preview 3400 px | 0.25 s | 0.04 s | 9.5 ms |
| full 7800×5800 | 0.87 s | 0.17 s | 47 ms |

Opening a 24 MP RAW is ~2.0 s, ~1.6 s of it Core Image.

**The bundle is 32 MB, and ~3 MB of it is code.** 15 MB is engine data
(constants — mostly the float16 Hanatos spectra and the 3.45 MB of print
LUTs — plus 5.8 MB of profiles), 13 MB is `Assets.car` (the Icon Composer
icon's SVG layers, which `actool` keeps so the system can compose light, dark
and tinted renderings), 3.3 MB the executable (app + engine), 148 kB the
canvas metallib. Everything else is a system framework: Metal, SwiftUI, Core
Image, ImageIO, CryptoKit, `libsqlite3`.

### 8.8 Export methods

| method | the engine does | Swift does |
|---|---|---|
| `export` | `spk_reprint` at the full tier | Layer 2, geometry, the file (ImageIO) |
| `preview_stock_lut` | the negative through the trilinear kernel | draws or writes it |
| `export_di` | the negative normalised by the LUT's axes, and the table | the 16-bit TIFF and the `.cube`, one folder |

**No file writer in the engine**, by design: ImageIO already writes the formats
and owns the colour tagging. The DI TIFF is **device RGB, not a colour** — its
channels are film densities the `.cube` indexes — and `PrintLUTTests` asserts
it carries no profile. The package is one folder of exactly two files.

### 8.9 Node timings measure encode time unless you ask

Dispatches batch into one command buffer, so a timer around a node measures
*encoding*. `progress.node_times` is empty unless `SPEKTRAFILM_NODE_TIMINGS=1`,
which flushes per node. An empty field is honest; a plausible wrong number is
not.

### 8.10 The film edge, and what a unit of the filters is

- **`overscan.cpp` + `shaders/overscan.metal`** hold the formats, the layout
  (`OverscanLayout`), the CPU raster of the edge print and the kernel's
  parameter block (`P_*`, mirrored in both files). `spk_overscan_geometry`
  returns where the gates are, normalised, so the app never guesses. A hole's
  edge has the softness a scan shows (σ 17 µm plus the pixel).
- **Native-only wire fields** go immediately before `preview_long_edge`, in
  `params.cpp` **and** `tests/parity_schema.py` in the same order, and their
  API-SPEC section is edited in the same commit (§13 the film edge and date,
  §14 the filters).
- **`filter_shift_scale`.** The oracle's `y_filter_shift` / `m_filter_shift`
  are −1…1, added to a pack in CC units (neutral ≈ 55 / 65): one CC end to
  end, 0.014 stop, invisible. The scale says what a unit is; default 1 is the
  reference, the app sends 40. A control that is wired is not thereby visible:
  its *end* is measured against the neutral (`EnlargerFilterTests`).

---

## 9. Verification

```
SpektrafilmTests      the full suite — ~550 tests, ~350 s with fixtures
SpektrafilmFrontend   everything but the real-negative class — ~7 s
engine/tests/         parity harnesses (§8.6), gpu_smoke, check_math_guard.sh
```

- **Read the duration, not the failure count.** Without the camera fixtures
  (`tests/` symlink, gitignored — the right target differs per checkout) the
  suite skips 25 cases and still reports `0 failures`, in ~18 s.
- **A green unit is not a correct surface.** Each unit of the navigator was
  right and it showed the wrong picture. `SurfaceAgreementTests` puts a crop
  and a quarter turn on the frame, reads a surface, and compares it with the
  canvas; a new surface that shows the frame belongs there. Known defects are
  pinned with `XCTExpectFailure(strict: true)`, so the marker cannot outlive
  the bug.
- **A guard must be seen to fire.** New regression tests are shown red on the
  old behaviour first; harness-level tests carry a control that reproduces the
  bug without the fix (`TypingKeyGuardTests`, `check_math_guard.sh`).
- **A change is judged while it happens.** A canvas that is correct before and
  after an edit can still show the wrong thing in between (the bare decode
  over a film canvas; a zoom with no picture until its develop). Those tests
  sample the canvas *during* the change
  (`testTheFilmCanvasStaysUpWhileItsFrameIsDecodedAgain`).
- **A snapshot is of its own window.** `--snapshot` draws the canvas through an
  offscreen stand-in; the scene's window has one too and must not draw
  (`snapshotCapture`), or the capture is a blank canvas at another zoom.
  `--pair-layer` and `--pair-zoom f s` put a pair in a given state.
- **In-process tests cannot see the window.** `Tools/snapshot.sh` cannot see a
  `CAMetalLayer`; `Tools/capture-live.sh` photographs the real window and is
  the only capture that proves the canvas draws. Neither sees a stall; the
  canvas log (`SPEKTRAFILM_CANVAS_LOG=1`) does.
