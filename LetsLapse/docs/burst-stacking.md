# Burst stacking — alignment, denoise, crowd removal, brightening

**Status (2026-11-24), uncommitted.** Engines in `LetsLapseKit`
(`Kit/Sources/LetsLapseKit/Stacking/`), headless in the `lapse` CLI, reachable
in the app through the DEBUG hook `LL_STACK`. The iOS app **builds and signs**
with it (Release, hooks on); **nothing has run on a phone or iPad yet**. No
screen — the UI is design-first.

| # | Feature | Source | State, honestly |
|---|---|---|---|
| 1 | Alignment | Photo burst | works on the one handheld burst tried (20 × 2 MP JPEG) |
| 2 | Denoise | Photo burst | works on that burst: 2.2–2.8× less noise on flat areas, 1.2× on texture |
| 3 | Crowd removal | interval shoot | **does not work yet** — people left as ghosts on the only shoot that had any |
| 4 | Brightening | interval DNG | tool works and is now linear; the real test shoot hasn't been run |
| 5 | Trails | — | parked, as asked |

## Corrections (2026-11-24) to what was first reported

The first report (2026-11-21) said several things that were wrong:

- *"The pair at the crossing is removed"* — **false.** They are there as dark
  ghosts, and so is the man by the pole
  (`burst-stacking/crowd-street-people-NOT-removed.jpg`). Judged then from a
  480 px thumbnail.
- *"The DNG matches the reference: same colour, exposure and geometry"* —
  **false.** Every raw output was 8–21 8-bit codes too dark through the shadows
  and mid-tones (`shadowBias`, below). Fixed; within 0.2 codes now.
- *"Pure linear decode, nothing baked in"* — **false** until `shadowBias = 0`;
  never tested. Now pinned by `testDecodeIsLinearThroughTheOrigin`.
- *"The stack keeps 89 % of one 80 s exposure's shadow SNR"* — **withdrawn.**
  An artefact of the same offset, through a noise fit that only read the top
  rows of the picture.
- *"Brightening holds about 1.6 GB at 33 MP"* — never measured; it was
  **4.6 GB**.
- *"Full Kit suite, no unexpected failures"* — one test really fails
  (`testExternalEnginesKnowTheirRigDetector`, in TODO.md before this work;
  `swift test` exits 1).
- *"Frames 1–12 are mostly rejected"* (denoise) — true of the per-pixel clip,
  not of the merge that shipped, which uses 69–79 % of them.

## 1. Alignment

The interval engine (`PhaseCorrelator` + `FramingLumaDecoder`,
docs/framing-lock.md) measures one whole-frame translation; a handheld burst
also turns and steps. **Extended, not replaced** (`BurstAlignment.swift`):

- the same correlator on up to 6×5 tiles, cut at the whole-frame shift *and* at
  zero — the train had captured the whole-frame peak on one frame;
- a similarity by exhaustive two-point consensus, so tiles on moving things are
  outvoted; a projective refinement when ≥ 8 agreeing tiles span the frame
  (0.3–0.6 px RMS → 0.1–0.35 px on the ultra-wide burst);
- reference = sharpest on the *agreeing* tiles; drops logged with a reason;
  crop = largest same-aspect overlap.

Metro burst (`073CFDD6`, 18 Pro, 20 JPEGs): 20/20 aligned, up to 7.3 px and
0.12°, keeps 98.1 %. **One shoot.** Not tried: a 12 MP handheld raw burst,
rotation over 0.2°, low light.

Known weak: the per-channel exposure match is unstable where the scene changed
a lot (neighbouring train frames got red gains of 1.2 and 2.3). The merge
survives it; a method that trusted the gains would not.

## 2. Denoise

`BurstStacking.denoise` → `FrequencyMerge`: a robust mean per spatial frequency
(HDR+'s pairwise merge, 16 px tiles). The per-pixel sigma clip the brief
suggested (`sigmaClippedMean`, kept) softened edges, because every other
handheld frame is 5–15 % softer than the sharpest.

Metro burst on the corrected decode, one metric throughout:

| | noise drop | |
|---|---|---|
| ceiling (dark, flat) | 2.79× | √20 would be 4.5× |
| blue wall / beige wall | 2.29× / 2.19× | |
| floor (texture) | 1.24× | |
| seam contrast kept, 14 strongest | median 98.1 % | worst 95.5 % |

No train ghost: with and without the train frames the result differs by ≤ 0.13
8-bit codes in every band. The brief's "10 frames ≈ 3×" is **not** met on this
burst; JPEG noise is already smoothed in camera and correlated, and a steadier
or raw burst has not been tried.

## 3. Crowd removal — not working yet

Median, then the mean of the frames that agree; widen the span when too much is
contested. Two shoots, and **the 0.5 % acceptance was never met on either**:

| Shoot | best window | contested | what it shows |
|---|---|---|---|
| night street, 66 frames, 130 s | 40 frames / 78 s | 31 % | people standing at a red light remain, ghosted |
| station, 260 frames | 20 frames / 38 s | 5.5 % | no crowd in it; only proves the raw path |

Widening made it *worse* past the second step on both, because moving light
(traffic signals on wet road, fading dusk) counts as contested exactly like a
person does. What would have to change: judge contested by structure, not by
brightness, so relighting stops driving the loop; prefer frames where the
scene's own light agrees; drop to a per-region choice of frames. And a real
test shoot: 20+ minutes, a crowd that moves, JPEG not 10-frame blends.

## 4. Brightening (concept check)

First N frames (by their own EXIF time) summed in linear float, one fixed
rendering for every N. The decode is now linear — see the test — and nothing
decodes below zero (`negativeShare`, 0 at every N).

Letná proxy (`96BDD64B`, Sony, 4 s ISO 50 f/13, dusk, full size):

| N | near black | clipped | median, stops below white | shadow SNR measured · model |
|---|---|---|---|---|
| 1 | 0.3 % | 0.09 % | 5.7 | 20.8 · 20.8 |
| 3 | 0.0 % | 0.15 % | 4.1 | 36.0 · 36.0 |
| 10 | 0.0 % | 0.71 % | 2.4 | 65.7 · 65.7 |
| 20 | 0.0 % | 10.4 % | 1.5 | 93.0 · 92.9 |

Measured and modelled SNR agree for the first time, and no read noise shows at
ISO 50 / 4 s — so *this* shoot can't answer the long-exposure question. **Yours
can:** 1 s, ISO ~400, DNG, ~30 frames, dark. Caveat: a shoot that gets aligned
is resampled, which averages neighbouring pixels and flatters SNR; a tripod
shoot that isn't (under 0.5 px) has no such bias.

## Memory

Peak footprint (`phys_footprint`, what iOS kills on), Mac, a phone's two
alignment workers:

| Run | before | after |
|---|---|---|
| denoise 20 × 2 MP JPEG | 0.99 GB | 0.57 GB |
| denoise 10 × 12 MP raw | 2.75 GB | 1.22 GB |
| denoise 20 × 12 MP raw | 2.92 GB | 1.36 GB |
| denoise 10 × 48 MP JPEG (synthetic) | 4.78 GB | 1.64 GB |
| crowd, 12 MP raw | 3.13 GB | 1.43 GB |
| brighten 1,3,10,20 · 12 MP raw | 3.57 GB | 1.23 GB |
| brighten 1,3,10,20 · 33 MP raw | 4.59 GB | 1.80 GB |

("before" ran alignment with the Mac's eight workers, which is most of the
12 MP raw figures; the 48 MP and brightening falls are the fixes.) The app's
previous jetsam on the 18 Pro was at 5.57 GB, with the increased-memory
entitlement the app has.

**The bug: JPEG decodes were never given back.** Full size through
`CGImageSourceCreateThumbnailAtIndex` and then a Core Image render to a bitmap
keeps 8 bytes a pixel *per frame* — 17 MB per 2 MP frame, 98 MB per 12 MP,
390 MB per 48 MP — for plain JPEGs, which every LetsLapse capture is (a
Camera-app photo, with its gain map, is not). Caching options, a fresh context
and `clearCaches()` change nothing; `CGImageSourceCreateImageAtIndex` stays
flat and is also the more faithful decode (p99 1.3 codes from libjpeg against
3–9, so the old route was softening frames too). Measured on macOS 27; not yet
on iOS. **Only the stacker did this** — the long-exposure loader, the linear
decoder and *Review photos* were measured flat.

Then the waste: a spare full-size reference copy, the merged picture held
twice, a 16-bit RGBA stage before the DNG mosaic, and one full-size float sum
per brightening count (now tallied band by band, at any size).

`StackBudget` checks memory (`os_proc_available_memory`) and free storage
before a run and stops with the numbers; scratch a killed run leaves is swept
after six hours; every run's report carries its per-phase peaks, so a device
run brings back its own. The need figures are from the Mac and are to be
re-fitted on device.

## On the 18 Pro (D0, 2026-12-04)

Hooks build installed twice (before and after the size fix below); the bench
library run with the phone's PicPlace upload interrupted, which resumed each
time (*… already on PicPlace*). Whole-app peaks — the app itself sits at about
1.2–1.3 GB in the Gallery:

| Job | phone, first build | phone, fixed | Mac (2 workers) |
|---|---|---|---|
| denoise, 20 × 2 MP JPEG | 2.4 s · 1.54 GB | — | 2.3 s · 0.56 GB |
| denoise, 10 × 12 MP JPEG (plain) | 6.5 s · 1.70 GB | — | 5.5 s · 0.79 GB |
| denoise, 20 × 12 MP raw | 14.8 s · 3.33 GB | 14.7 s · **1.88 GB** | 9.1 s · 1.37 GB |
| crowd, 12 MP raw | 10.3 s · 3.20 GB | 11.4 s · **2.03 GB** | 4.8 s · 1.42 GB |
| brighten 1,3,10, 33 MP raw | 11.7 s · 6.27 GB | 15.2 s · **2.03 GB** | 5.5 s · 1.69 GB |

JPEG on the phone runs at the Mac's pace. Raw is slower on the phone, and the
size fix didn't change that: it is the raw decode itself.

The bug the first build exposed: on iOS, ImageIO reports a DNG at its embedded
preview's size (512×384 for the 18 Pro's own interval DNGs), so alignment
skipped its downscale and measured full-size frames (the 3.3 and 6.3 GB),
brightening's "did it move?" test read 0.04 px and skipped alignment, and the
stored record said 1004×752 for a full-size output. `StackFrameDecoder.pixelSize`
takes the converter's own size; with it the phone measures, aligns and records
exactly as the Mac does (`testRawSizeIsTheDecodesNotThePreviews`).

The same header size is used by *Review photos* (`FramingReviewStore`), so its
crop figures on DNG shoots may be wrong on iOS — unverified, not changed.

## Running it

```
lapse align <project|dir|stills…> [--frames-out DIR --at X,Y]
lapse denoise <project> --out out/x.png [--strength C] [--method sigmaClippedMean] [--phone]
lapse crowd <project> --out out/x.png [--frames N] [--anchor 0..1] [--accept 0.005] [--phone]
lapse brighten <project> --out out/dir [--counts 3,10,20] [--scale 0.5] [--phone]
```

`--phone` aligns with two workers and skips the A/B copies — what the app does.

App (DEBUG): `LL_STACK=<latest|uuid>:<denoise|crowd|brighten>[:3,10,20][@seconds][;…]`.
Denoise and crowd store an image output (`role` `denoise` / `crowd`); reports
go to `Logs/stacks/` and `Logs/brightening/`. **On a real library an output is
a real edit and syncs to PicPlace** — try it in a throwaway local library. The
phone must stay awake and in front: nothing holds the screen on yet, and iOS
runs no GPU work for an app behind a locked screen.

## Defaults (config, not constants)

| Where | Value | Default |
|---|---|---|
| `BurstAlignment.Configuration` | long side · tiles · tolerance | 2048 px · ≤ 6×5 · 1 plane px |
| | min tiles · share · relative sharpness (crowd) | 5 · 25 % · 0.6 (0.35) |
| | max turn · scale · projective tiles · departure | 5° · 3 % · 8 · 1 % of diagonal |
| | min crop (crowd) · workers | 80 % (90 %) · 2 on iOS, ≤ 8 on the Mac |
| `FrequencyMerge.Configuration` | tile · strength | 16 px · 4 |
| `StackCombineConfiguration` | agreement · contested below | 3 σ · 70 % of frames |
| `CrowdRemoval.Configuration` | frames · growth · accept · max span · trials | 10 · ×2 · 0.5 % · 60 min · 6 |
| `BrighteningStack.Configuration` | counts · exposure · black · white | 1,3,10,20 · 1 · 0.02 encoded · 1.0 |

## Traps

- **Decode defaults are not neutral.** `CIRAWFilter.shadowBias` is 5 on iPhone
  DNGs, 3 on a Sony's; read every default off a real file before saying "off".
- **Look at the picture at full size** before saying what is in it.
- **Read the exit code of the thing you ran**, not of the `tail` after it; and
  "0 unexpected" in XCTest still means a failed assertion.
- **Mutate the bug back in** before trusting a new test.
- Noise statistics must survive motion being the majority (per-frame low
  quantile); gains come from static tiles; 8-bit sources need a quantisation
  floor; capture order is per-file EXIF, never the folder listing.

## Plan forward

Everything after D0 waits on its numbers. The phone's speed is **unknown**; on
the M4 Max a 12 MP × 10 denoise is about 5 s, and a phone will be slower.

- **D0 — device bench.** Install the hooks build; run the bench library;
  pull `Logs/`. Reads: wall time and per-phase peak memory, available memory
  before, thermals, and the picture. Go / no-go: under ~2 GB and no jetsam.
  Then a real handheld JPEG Photo burst (BLEND 10) shot on the phone.

  Recipe (prepared 2026-12-04). `build/stack-bench/` is a library of four
  throwaway projects with fresh ids and no PicPlace binding — ids in
  `build/stack-bench-ids.json`; remade by the script in that day's session:

  | id (prefix) | project | Mac reference, two workers |
  |---|---|---|
  | `AF2720F4` | metro burst, 20 × 2 MP JPEG | 0.56 GB · 2.4 s |
  | `A286AD55` | 12 MP JPEG × 10 (plain JPEG, from the station DNGs) | 0.79 GB · 5.6 s |
  | `2571C093` | 12 MP raw × 20 (18 Pro station DNGs) | denoise 1.35 GB · 9.1 s; crowd 1.42 GB · 4.8 s |
  | `952642C7` | Letná 33 MP raw × 10 | brighten 1,3,10: 1.68 GB · 5.5 s |

  ```
  xcrun devicectl device install app --device <udid> ~/Library/Developer/LetsLapseRun/dd-device-hooks/Build/Products/Release-iphoneos/LetsLapse.app
  xcrun devicectl device copy to --device <udid> --domain-type appDataContainer --domain-identifier com.regularsteven.letslapse --source build/stack-bench --destination "Library/Application Support/LetsLapse/Libraries/stack-bench"
  xcrun devicectl device process launch --device <udid> --console --terminate-existing \
    -e '{"LL_TAB":"gallery","LL_STACK":"<AF2720F4…>:denoise;<A286AD55…>:denoise;<2571C093…>:denoise;<2571C093…>:crowd;<952642C7…>:brighten:1,3,10"}' \
    com.regularsteven.letslapse -- -storage.activeLibrary stack-bench
  ```

  The jobs run one after another (`stackJobChain`). `-storage.activeLibrary`
  opens the bench library for that run only; the next ordinary launch is back
  in the person's own library. The folder stays in the phone's Libraries list
  until removed (`LL_LIBRARY=remove:stack-bench`). Phone unlocked, Auto-Lock
  off, app in front, and not while it is shooting, blending or uploading.
- **D1 — after the shutter.** Photo mode's BLEND gains *Denoise* beside the
  long exposure; `processPhotoBurst` runs it on the frames it already keeps.
  Smallest step that puts it in the hand. **UI: design-first.**
- **D2 — raw bursts.** DNG Photo holds its frames in memory as DNG data
  (`LiveBlendRawController.windowFrameDNGs`) and discards them after the blend.
  Either keep them (about 20–25 MB each, ×10) or align-and-merge them in
  `processWindow` in place of the plain sum. The second keeps no extra files
  and is the one worth benching first.
- **D3 — while shooting.** In order of reach: (a) *steady window* — drop a
  knocked or smeared frame before it enters a window, using the alignment
  numbers (cheap: correlation only, no merge); (b) *aligned windows* — register
  each bracket before averaging, so handheld Interval works; (c) *denoise
  windows* — the merge per window, only if D0 says it fits the interval, which
  probably means moving it to Metal. Each is an Interval BLEND style, and each
  needs the capture budget proven with `shoot.py` before any UI.
- **D4 — crowd** stays post-capture (it needs minutes, not a window) and needs
  the §3 rework and a real shoot first.
- **D5 — brightening** becomes a capture intent only if the test shoot says so.

## In the app — built (2026-12-04, code first by Steven's choice)

What the project screen has now (`ProjectDetailView.burstRows` /
`intervalStackRows` / `stackResults`, `App/BurstStackingJobs.swift`'s
`StackJobStore`, `FramingReviewStore.startBurstReview`):

**A Photo burst's *Burst frames* section**, under *Frames behind this photo*:

| Row | Does | Written |
|---|---|---|
| Analyse frames | `BurstAlignment` over the kept frames (the ones not hidden): shift, turn, scale, perspective against the sharpest, drops and why | `source/framing.json` **v2**: per-frame `transform`, `dropReason`, `relativeSharpness`, `staticRegions`, and a `burst` block (reference, shared crop, kept area) |
| Stabilise frames / Stabilised · Undo | commits the analysis — the interval shoot's own `applyingPlan` / `withdrawingStabilisation` | `stabilisation` in the same file |
| Denoise | the frequency-domain merge | an output (below) |
| Remove crowd | greyed with the reason when the frames span under 30 s (`CrowdRemoval.minimumSpanSeconds`); still the experimental engine (§3) | an output |
| Brighten | the linear sum, held so the highlights don't clip; says *approximate on JPEG frames* | an output |
| Stabilised long exposure | only once stabilised: the plain mean of the lined-up frames | an output |

An interval shoot's *Originals* keeps *Review photos* / *Stabilise photos* and
gains *Remove crowd* and *Brighten* (its first 30 photos).

**Outputs** (*Made from the frames · N*, under the section — not Blended
clips): each is a `blends[]` record with `role` = the kind and a `stack`
recipe (`StackRecipe`: kind, frame names in order, reference, the
`analysisReviewedAt` it used — nil when measured afresh — settings, engine
version), and a file in `blends/` (16-bit PNG from JPEG frames, linear DNG from
raw). Open shows it in the photo editor **with the project's look** — preset
and edits are never baked in. Delete removes the record and file only. A
stabilised burst's stacks use the committed analysis (no second measurement);
the project's photo is never replaced (`heroImageURL` skips stack outputs).

**Jobs**: one at a time, queued; progress and Cancel in the row; the screen
held awake while one runs; going to the background stops it with a message
(iOS runs no GPU work there). Failures show in the tool's own row.

Verified in the Simulator (iPhone 17 Pro, Debug — the Kit unoptimised, so
slow: denoise 105 s, the others ~50 s for 10 × 12 MP JPEG; the phone ran the
same denoise in 6.5 s optimised): analyse → stabilise → denoise, stabilised
long exposure, brighten via `LL_STACK`, every recipe and `framing.json`
checked, the frames' bytes unchanged, an output opened in the editor with the
project's grade.

Not built yet (TODO): the project look on the result thumbnails, "Use as
the photo", out-of-date marking and *Render again* when frames or the
analysis change, `FramingLock` applying a burst's full transform to the long
exposure / poster / *View all frames*, Denoise on interval shoots, the SVG
mirrors.

## The photo as a recipe — built (2026-12-04, code first; supersedes the burst rows above)

A Photo burst's *Burst frames* rows now change **the photo itself**: the hero,
*Edit* (presets, Light, Color, crop, masks, text), the tiles, Save/Share, the
poster and the working copy all follow, because they all ask `heroImageURL`.

| Row | Does | Written |
|---|---|---|
| Analyse frames | runs **by itself** the first time the project screen opens on a burst with frames here (0.5 s on the 18 Pro), kept in memory — looking is not an edit; *Again* runs it by hand and writes it, keeping a stabilisation on the new analysis | `source/framing.json` (by hand, or on Stabilise) |
| Stabilise / Stabilised · Undo | commits / withdraws the analysis; the photo is re-made from the lined-up frames | `stabilisation` in `framing.json` |
| Denoise (switch) | the photo's merge: off = long exposure (the average, moving things blur), on = denoise (the sharpest moment, cleaner) | `capture.photoMerge` (`"denoise"` or absent) in `project.json` |
| Brighten | auto exposure: the median luminance lifted to middle grey (0.18 linear), never more than log2 N stops — the sum of N frames is N × their average. Written as the grade's Exposure; the row says how much | `capture.adjustments.exposure` |
| Remove crowd | unchanged — an output under *Made from the frames*, greyed under 30 s | an output |

**How the photo follows** (`App/BurstStackingJobs.swift`, `StackJobStore`):
the recipe is *stabilised?* × *merge*; nothing of either = the photo as shot.
`photoTarget(for:)` reads it; `reconcilePhoto` runs whenever the project
screen sees it change (a `.task` keyed on the analysis and stabilisation
dates, the merge, the turns, the visible frames and the renders) and keeps a
render whose `stack` recipe matches — kind, requested frames (`sources`),
engine, analysis date to the second — renders one that doesn't, or retires
every render when the recipe is "as shot". The render is a blend of
`role` `photo`, 10-bit HEIC scaled back to the frames' own size
(`StackOutput.writeHEIC10`, `scaleBackToFrame`), so a crop, mask or text keeps
its place; `ProjectStore.blends(for:)` leaves it out of every list. The
capture-time stack is never touched — Undo is a delete of the render. The old
picture stays up with a *Stabilising 40 %* / *Denoising …* chip on the hero
until the new one lands. A render whose recipe moved on while it ran is set
aside; a render that comes out unlike its recipe is reported, not retried
(no render loops). The background stops a photo render and the return to the
app starts it again.

Sync: the render rides with the originals, as the capture-time stack does
(Photo captures' blends don't use the blends queue); `framing.json` and
`photoMerge` ride the records; the poster's and working copy's tokens gain
`|p<render id>` once the photo is a render (`photoRenderTokenSuffix`), so a
new photo re-renders both — nothing changes for a project that never had one.
A matching render record whose file is on another device is kept, never
rendered twice.

**Verified in the Simulator** (Debug, Kit unoptimised): the stabilised
daylight burst (10 × 12 MP JPEG) re-made itself on opening — 78 s Debug,
1.9 MB HEIC 4032×3024 10-bit (the earlier PNG outputs were 55 MB); the Denoise
switch replaced it (180 s Debug) and retired the stabilised render; switching
back then *Undo* mid-render cancelled the job and retired the denoise render;
a dark, handheld 8 × 2016×1512 burst registered through `LL_REGISTER` analysed
itself in memory (nothing written), Stabilise wrote `framing.json` and the
photo (8.6 s), Brighten wrote +3.0 EV (median 0.009, capped at log2 8) and
*Edit* opened on the stacked picture with Exposure +3.00; a cold relaunch of
both re-rendered nothing. Kit test `testHEIC10ScalesTheOverlapBackToTheFrameSize`.

Signed off on the 18 Pro the same day; mirrored in
`docs/design/iOS/project-detail.photo.burst.portrait.svg` (the rows, the hero chip). Not yet: the earlier
*Denoised* / *Stabilised long exposure* / *Brightened* outputs on his phone
stay listed until deleted; interval shoots keep their outputs (Brighten as an
output, no recipe); a raw burst's photo (linear DNG) is not rendered — DNG
Photo shots keep no frames.

## The photo as a recipe — plan (2026-12-04, after Steven's first phone test)

**What he found** on two 10-frame HEIC bursts ("Photo 4. 12. at 09:28",
`1992E170`, `AD27E7FD`, handheld, frames moved 17–20 px and 0.1–0.2°):
Analyse and Stabilise work, but the picture at the top of the screen never
changes — it is still the capture-time stack (`10 photos stacked · 4032×3024`,
averaged without alignment, visibly soft), and *Edit* opens that one. The
stabilised picture exists only as a side output he has to *Make* and open.
He wants: the photo itself to become the stabilised one without a second
press; *Edit* (presets, Light, Color …) to work on it; Denoise and Brighten to
build on it too, all together.

**Why it behaves like this:** every place that shows or exports a Photo
project's picture asks one function, `AppModel.heroImageURL` — the hero, the
editor (`EditorLaunch.editorAsset`), the Projects and Gallery tiles, Save to
Photos, Share, the poster, approved renders, collection stills, scene tagging.
On 2026-12-04 it was told to skip stack outputs, so nothing a tool made could
replace the photo.

**What it costs on the 18 Pro** (from his own run): Analyse 0.5 s; a full-size
stabilised render of 10 × 12 MP HEIC 2.3 s, peak 0.87 GB; Denoise on 10 × 12 MP
JPEG 6.5 s (D0). Cheap enough to render automatically. The file is the cost:
the stabilised render is a 53 MB 16-bit PNG beside a 13.8 MB capture-time PNG
and 3.5 MB frames, and it syncs. The same picture as 10-bit HEIC (quality 0.9)
is 4 MB and encodes in 0.12 s (Mac).

**The shape:**

1. **The photo is a recipe**, kept in `project.json` beside the grade: which
   frames, stabilised or not (the commit stays in `framing.json`, as now),
   and how they merge — *Long exposure* (the average: moving things blur, as
   today) or *Denoise* (the sharpest moment, motion frozen, cleaner). No
   recipe = the photo as shot.
2. **The picture is a cache of it**: one image output, `role` `photo`, with
   its `stack` recipe; `heroImageURL` returns it while it matches the
   recipe, else the capture-time stack, which is never deleted (that is
   *Undo* / *As shot*). A change to the recipe — Stabilise, Undo, the merge
   choice, a frame hidden in *View all frames* — re-renders it
   automatically, with a progress mark on the hero; the old picture stays up
   until the new one lands, then the previous cache file is removed.
3. **The editor needs no change**: it opens `heroImageURL`, and the grade
   (preset, Light, Color, crop, masks, text) is the project's, applied on
   top — so it works on the new picture as soon as it exists, and an edit
   made before stabilising carries over.
4. **Geometry**: the overlap crop (0.6 % here) is scaled back to the frame's
   own size, the interval rule — the photo stays 4032×3024 and crops,
   masks and text don't move.
5. **Format**: 10-bit HEIC for HEIC/JPEG bursts (4 MB, enough headroom to
   grade), linear DNG for raw bursts later. No 16-bit PNGs in the project.
6. **Brighten folds into the editor**: the brightening sum is N × the
   average (the engine's own recipe says so — daylight held at gain 0.1 ×
   10 frames = ×1.0), so on a clean stacked picture it is the same as
   raising Exposure. *Brighten* becomes a one-tap auto exposure for the
   stacked photo (the highlight-safe gain written as the grade's Exposure),
   undoable and instant, with no render. To check on the phone: how far a
   10-bit picture can be pushed before the shadows band.
7. **Poster and sync**: the poster's and working copy's tokens
   (`PicPlaceController.currentPosterToken` / `currentProxyToken`) carry the
   grade, turns and overlays but not *which file is the photo*, so a new
   photo would never re-render them; the token gains the photo's file name.
   The recipe rides `project.json`; the 4 MB picture goes up with the blends
   queue.
8. **Analyse runs by itself** on opening the project (0.5 s); Stabilise
   stays a choice.
9. Crowd removal stays a separate output (interval shoots); a *Keep this
   version* action can copy the current photo into *Made from the frames*
   for anyone who wants several.

Order: Kit (10-bit HEIC writer, scale-back) → recipe + `role photo` +
`heroImageURL` → automatic render and replacement → tokens → UI (merge
choice, Brighten as exposure, the hero's progress mark, rows trimmed) →
phone run on his two bursts.

## In the app — proposal (2026-12-04, as written before it was built)

Steven's idea: in a Photo project's **Burst frames** section (beside *Save all
to Photos* and *View all frames*), the tools **Stabilise**, **Denoise**,
**Remove crowd** and **Brighten**; every frame analysed; the results listed as
outputs like a blend; the project's preset and edits respected; and all of it
non-destructive — metadata in JSON, the way interval stabilisation works, with
the same stabilisation logic for both.

What is there now: interval shoots show the same section as *Originals*, with
*Review photos* (writes `source/framing.json`) and *Stabilise photos* (commits
its plan); the blend, the long-exposure stack and the poster apply it at
render through `FramingLock`; nothing rewrites a photo; `framing.json`
travels with PicPlace (`ProjectFileRegistry`). The rows are hidden for bursts
(`ProjectDetailView.originalsSection`, `if !isBurst`). A project's grade lives
on the project and is applied — never baked — to its "photo", which is the
**newest image output** (`heroImageURL`); other outputs are drawn plain.

The proposed shape:

1. **Analyse frames** — one pass over every frame: shift, turn, scale and
   perspective against the sharpest frame, sharpness, the frames to drop and
   why. Written to the **same `framing.json`** (a version 2 that adds the
   per-frame transform), shown as a report like the interval one. Intervals
   keep their chunked measurement for long shoots and gain the same record.
2. **Stabilise** — commits the plan, exactly as intervals do; undo withdraws
   it. Every render of the project's frames then uses it: the long exposure,
   every output, the poster, *View all frames*. Geometry kept: crop to the
   overlap and scale back to the frame's size (the interval rule), so crop,
   level, masks and text keep their place on every output.
3. **Denoise / Remove crowd / Brighten** — each makes an output listed with
   the long exposure. The output is a **recipe** in `project.json` (method,
   frames, settings, the analysis it used, engine version) plus a rendered
   file that is a cache: re-made from the frames at any time, marked out of
   date when the frames or the stabilisation change, deleted without touching
   anything else. Raw outputs are linear DNG.
4. **Preset and edits** — never baked into an output. Every output shows with
   the project's look; which picture *is* the photo becomes an explicit
   choice ("Use as the photo") instead of "newest wins" — today a denoise run
   silently becomes the project's photo.
5. **Jobs** — like blend jobs: progress in the row, Cancel, the screen kept
   awake, paused in the background (iOS runs no GPU work there), one at a time.

Honest limits per tool:

| Tool | Photo burst (JPEG/HEIC) | Photo burst (DNG) | Interval |
|---|---|---|---|
| Stabilise | yes | needs kept frames (D2) | yes — upgrades today's |
| Denoise | yes — 2–7 s on the 18 Pro | needs kept frames | yes (a window) |
| Remove crowd | not in 1–2 s: people don't move away; and not working yet | — | its home, once reworked (§3) |
| Brighten | an approximation (frames already tone-mapped) | needs kept frames | yes — DNG at blend 1 |

Order: design files (section, rows with progress, the analysis report, the
outputs) → `framing.json` v2 + a `FramingLock` that applies the full
transform, used by the blend and the stacks alike → jobs and recipe outputs
with out-of-date detection → the project look on every output and "Use as the
photo" → check what travels with PicPlace (recipes ride `project.json`,
files the blends queue).

## Owed

- D0, and everything the device says.
- Your brightening shoot; a 20-minute crowd shoot; a handheld 12 MP raw burst.
- Crowd removal rework (§3).
- A keep-awake for the run, and Cancel — both with the UI.
- Whether `shadowBias` matters in the app's own decodes
  (`LiveBlendRawController`, `LinearFrameDecoder`, `DNGArchiveDecoders` also
  set only `boostAmount = 0`) — unmeasured, capture code, its own job.
