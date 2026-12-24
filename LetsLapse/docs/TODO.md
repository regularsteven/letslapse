# LetsLapse — open jobs

The queue of work that has been scoped but not done. One entry per job: what it
is, why it matters, and where the detail lives. A job leaves this list when it
ships, not when it is started.

Long jobs get their own document and are referenced from here. Short ones can
live inline.

---

## Open

### Shape guide — Interval's Shape MODE (Readia #131) — built 2026-12-22 (code first), a phone is owed

**Raised:** 2026-12-22 (Steven, Readia backlog #131) · **Size:** XL · **Status:** engine, camera run, tracker, capture
screen and plan flow built on `feature/131-shape-guide-capture`; Kit suite green; **never run on a camera**.
Everything about it — the audit, how it is built, the decisions taken while building, the hooks — is
[shape-guide-capture.md](shape-guide-capture.md).

The capture half of Shape-mation: a handheld shoot where a guide says where the subject should sit and how big, a
tracker says where it is, and the frames come on a countdown that follows the person. With a plan (waypoints walked
beforehand, each with a picture, a position, a heading and a guide) the target eases from one waypoint to the next.

What is left, in the order it should happen:

1. **First run on a phone** (Release build): does the subject lift pick the subject, does the tracker hold it through
   an approach, how often is it lost. `lapse guide IMG_0226.jpg … --at x,y` on the twelve La Puntilla reference photos
   first — the brief expects that sculpture to lift patchily.
2. **The field test** the brief names: a ~45-frame handheld approach, guided against unguided on the same route;
   `lapse guide --log <project>` gives the subject's spread across the frame to set against the unguided 29–51 %.
3. **Tune** the tolerances (position 3.5 %, size ±10 %, level 2°) and the cadence (hold 1 s, 10 % a shot, median of
   three, four pace shots) — DEBUG launch arguments move them without a rebuild.
4. **Heat on the iPhone 12** over ten minutes, and the compass with the phone on its side.
5. **Design mirrors** after sign-off — the planned rows are in `docs/design/iOS/INDEX.md`.
6. **Follow-ups that are their own jobs:** reviewing and dropping flagged frames in the app (today:
   `lapse guide --log`); measuring drawn rectangles and circles with the live shape pass so *Outline only* shoots get
   alignment too; writing each frame's measured subject into `shapes.json` for the Shape-mation builder.

### Editor zoom after #46 — delete the iOS hand-built pinch, move the Mac to NSScrollView, check iPad

**Raised:** 2026-12-11 (what #46 left when it shipped: the editor's zoom and pan
on `UIScrollView`, merged into `ios-app` the same day) · **Size:** small–medium ·
owner: `App/PictureZoomScroller.swift`, `App/PhotoViewerView.swift`,
`App/PhotoDetailZoom.swift` · detail: `docs/picture-zoom-scrollview-spike.md`

On iOS the editor's pinch and pan are UIKit's own now, and the phone passed on a
device. Three things are left:

- **Delete the iOS hand-built path.** `PicturePinchGesture`, the hand-built pan,
  the `PhotoZoom.pinch`/`panBase`/`panResumes` bookkeeping only iOS used, and
  `LL_ZOOM_ENGINE`. It stayed in as the A/B while the spike was judged.
- **The Mac's matching move.** `NSScrollView` magnification
  (`allowsMagnification`, `magnify(toFit:)`) in place of `MagnifyGesture`. If it
  lands, `PhotoZoom` shrinks to scale + pan.
- **Check iPad, landscape and the Duo's inner display on a device.** Only the
  phone's portrait layout was driven by finger. On the phone, also re-check
  device round 1's two fixes: a LetsLapse DNG's ceiling should read about
  160–250%, and a pinch out from 140% should leave no rectangle.

### The detail patch under masked grades and text (#46 follow-up)

**Raised:** 2026-12-11 · **Size:** medium · owner: `App/PhotoPreset.swift`
(`PhotoGrader.renderDetail`), `App/Overlay/SceneAwareCompositor.swift`,
`App/PhotoViewerView.swift` (`previewCompositesOverPicture`)

The zoomed editor's full-resolution patch is now the whole frame's grade over a
window. Vignette, local tone, dehaze, HSL, the LUT and the pinned white all
match the preview within about one level. It still draws none of what the
preview composites on top: masked grades, text layers, the region tint. So
while any of those is on the picture, the editor asks for no patch, and the
zoomed view is the soft 2000-px preview. The fix is to composite the patch in
the frame's own space. `SceneAwareCompositor.composited` would take the frame's
extent apart from the image's (masks are scaled to it, text is rasterised at
the frame's size), and its guided edge refinement would need a margin of 3.2%
of the long edge. `LL_ZOOMLOG`'s parity line is the check.

### A dark last row on the editor's 2000-px preview

**Raised:** 2026-12-11 (found by the #46 parity bench) · **Size:** small ·
owner: `App/PhotoPreset.swift` (`engineRenderFlat`, the reduced decode)

On a 5716×2924 JPEG graded with a vignette and dehaze, the preview's bottom
row read 2.1 against the full-resolution patch's 102, which is close to black.
It shows as a one-pixel dark line along the picture's foot when zoomed in.
Suspected cause: a reduced decode whose height lands on a fraction
(2924 × 2000/5716 = 1023.09). The last row may be a partial pixel composited
over nothing, or dehaze's dark channel may read past the edge. Check with
`LL_ZOOMLOG=1`, a zoom to the foot, and `Logs/zoom-under.png`, with and
without dehaze.

### Wide layout (#45) — owed after the field test: delete the floating editor, decide the Duo tab bar and the Gallery pinch

**Raised:** 2026-12-10 (Readia backlog #45, iPhone Duo + iPad wide layout; shipped
to `ios-app` the same day in its own branch) · **Size:** small (deletion) + two
discussions · owner: `App/PhotoViewerView.swift`, `App/VideoEditorView.swift`,
`App/LetsLapseApp.swift`, `App/GalleryGridContent.swift`, `docs/design/iPadOS/`

#45 moved every regular-height iOS editor (iPad either way, the Duo's inner
display) to the phone layout and kept the iPad's floating card in the code, dead,
so a field test could still compare. Once Steven signs the change off:

- **Delete `EditorLayout.floating`** and everything only it reaches —
  `floatingEditorBody`, `floatingPictureFrame`, `floatingFootRow`,
  `floatingPanel`, the `.floating` panel/pill styles in `PhotoAdjustmentsPanel`,
  `EditorGroupBar(.padPill)`, `PresetTile(.padGrid)` — in both editors, plus
  `EditorPreviewPage`'s `.floating` case and `floatingBody` (it follows the
  editors' rule since #45), and the six superseded
  `docs/design/iPadOS/project-photo.viewer.*.landscape.svg` files (four editor,
  two preview page) and their INDEX rows. Build iOS and macOS after; the Mac
  never used it.
- **Screen 5 — the main tabs in the Duo's system toolbar area.** Feasible with
  the system mechanism: the DEBUG probe `LL_SYSTEM_TABS=1` shows SwiftUI's own
  `TabView` bar (the floating bar hidden) and iOS flows it into the Duo's
  vertical bar by itself — trailing edge on the inner display in landscape, top
  edge in portrait, trailing on the outer display upright. The compromises the
  item said to raise rather than build around: **labels are dropped (icons
  only) in every posture**, and on the **folded screen held sideways only four
  tabs fit before a "…" overflow**. Two smaller facts: the system bar shows
  every `Tab`, so Scans' conditional visibility would need a hidden-tab rule
  there too; and adoption should key on the trait (`UITraitCollection`
  `verticalBarEdge`), not the device model, which also keeps iPad and other
  iPhones on the floating bar as the item asks. Decide, then either build it
  or retire the probe.
- **Screen 2 — Gallery pinch.** Already there: `GalleryGridContent` steps
  2…6 columns on a `MagnificationGesture`'s end, one step per pinch, one global
  `gallery.columnCount`. Discussion points before any build: widen the range
  (to 8–10, as the item suggests), step live during the pinch rather than on
  its end, per-orientation / per-size-class memory (the open question), what
  tiles drop at density (the kind chip and badges — `GalleryTile` already
  knows its size), `MagnificationGesture` is deprecated for `MagnifyGesture`,
  and the gesture sits on the ScrollView, so a simultaneous-gesture check is
  owed on device.
- **Resizability leftovers outside #45's screens** (found by the same sweep):
  `ScanDetailView` sizes from `UIScreen.main.bounds`, and `ShootScreenDimmer` /
  `CaptureStandby` read and write `UIScreen.main.brightness` — on the Duo, which
  of two displays that is needs a device answer. Size from the view's geometry
  and the scene's screen instead.

### Gallery: Save to Photos for a multi-selection — built 2026-12-04 (code first), what is left

**Detail:** [gallery-save-to-photos.md](gallery-save-to-photos.md) §0 (what was
built, what was verified, the decisions taken). Select projects in the Gallery
and save the finished, edited version of each into a **LetsLapse** album in
Photos: stills as JPEG, videos and interval shoots as MP4 (HEVC Main 10, H.264
fallback, sound as AAC) with the capture date and GPS. The iPhone's bottom bar
(Save to Photos · Compress · PicPlace), the iPad and Mac header buttons, the
batch and single-tile menus, the banner (progress, Cancel, done, each failure
with its reason, Retry the failed), the access alert, the space question.
Verified on an iOS 27 Simulator (six mixed projects read back from Photos, a
skip, a failure, cancel, retry, a background trip); not committed. Left:

- **Steven's look** at it, then the design mirrors (doc §6).
- **A device run** on the 18 Pro: the background GPU/encoder abort, a 48 MP
  raw's memory, encode times and how long Cancel takes on a clip, `.limited`
  and denied access, the album in a real library.
- **iPad** layout of the header buttons; **a Mac save** against a throwaway
  Photos library (the entitlement is in; nothing has been saved there).
- The P3 branch of the clip copy (no P3 source was in the bench); the space
  question (needs a near-full disk).
- Move the project screen's older Save to Photos (`saveGradedPhoto`, add-only,
  no album or date) onto the same engine.

### Burst stacking — engines built 2026-11-21, corrected 2026-11-24, in the app 2026-12-04 (code first), what is left

**Detail and the corrections to the first report:**
[burst-stacking.md](burst-stacking.md). Committed 2026-12-04. Alignment and the denoise
blend work on the one handheld burst tried; **crowd removal does not work yet**;
brightening is linear at last (it wasn't: `shadowBias`) and waits on its test
shoot. The iOS app builds with it; nothing has run on a device. Left:

- D0, the device bench (hooks build, throwaway library, `LL_STACK=latest:denoise`).
- D1 Photo mode's *Denoise* (design-first), D2 raw bursts, D3 stacking while
  shooting — the plan is in the doc.
- Crowd removal rework: contested is driven by moving light, the 0.5 %
  acceptance was never met, and people were left as ghosts.
- Test shoots: brightening (1 s, ISO ~400, DNG, ~30 frames), a 20-minute crowd,
  a handheld 12 MP raw burst.
- `shadowBias` in the app's own raw decodes — unmeasured (the doc, *Owed*).
- Phone D0 ran 2026-12-04 (the doc's table), raw-size fix confirmed on the
  18 Pro the same day. *Review photos* sizes frames from the same ImageIO
  header, which on iOS gives a DNG's preview size: its crop figures on DNG
  shoots may be wrong on a phone — check before trusting.
- In the app (Steven, 2026-12-04, **code first — his call**): built, Simulator
  verified, phone install owed (doc, *In the app — built*). The burst photo's
  mirror is drawn (below); the interval Originals specs are still owed. Not built yet: the project
  look on result thumbnails, "Use as the photo", out-of-date marking and
  Render again, `FramingLock` applying a burst's full transform to the long
  exposure/poster/View all frames, Denoise on interval shoots.
- Stack outputs no longer become the project's photo (`heroImageURL` skips
  them) and are listed under *Made from the frames*, not Blended clips.
- **The photo as a recipe — built 2026-12-04, Simulator-verified** (doc
  section *The photo as a recipe — built*): Stabilise and the Denoise switch
  re-make the burst's own photo (a `role photo` 10-bit HEIC the hero, Edit,
  tiles, poster follow), Analyse runs on sight, Brighten is the grade's
  Exposure. Signed off on the 18 Pro and mirrored
  (`iOS/project-detail.photo.burst.portrait.svg`), committed. Left: the old
  test outputs on his phone (delete if he wants them gone); the base
  `project-detail.photo.portrait.svg` chrome is still ⚠️.
- The bench library (`stack-bench`) is in the 18 Pro's Libraries list; remove
  it when done (`LL_LIBRARY=remove:stack-bench`).

### Approved assets and Render Edits — built and mirrored 2026-11-06, what is left

**Detail:** [approved-assets.md](approved-assets.md) · **Server side:**
[readia-approved-assets-brief.md](readia-approved-assets-brief.md) ·
**Raised:** 2026-11-05 (Steven: "production ready assets" — a way to mark a
photo, a clip or a blended clip as cleared for downstream use, a view of
them, a proper render of a video's edits that keeps its sound, and a brief
for Readia) · **built code first (his call), uncommitted:** approvals as
fields of `project.json`, the Gallery's Approved row and view, Output above
Info in every dress of the panel, Render Edits and edited clips, the
approved photo's render that follows its edits, the blends queue and an
upload job for approved files, `CompositionExporter`'s sound into `.mp4`,
and the exit-time *Save as preset?* offer removed. Verified on the Mac
against six real projects in a scratch library (doc §8). Left:

- ~~Sign-off, then the mirrors.~~ **Done 2026-11-06.** Steven signed off
  the running Mac app; the mirrors are drawn: 24 macOS Gallery files and the
  new `gallery.approved.svg` / `.empty`, four iOS files (two new:
  `gallery.approved.portrait`, `editor-pager.info.portrait`), the clip-row
  and Output components (`docs/design/*/INDEX.md`, `components/README.md`).
  Three small code changes came out of drawing them: timeline tiles wear the
  seal too, the approval caption says *Tap* on touch devices, and
  `LL_INFO=1|large` opens the phone's ⓘ sheet for a headless run.
- **A sync against a server has not been run.** Needs a bound bench root
  (`LL_PICPLACE_TOKENS`) on picplace.test or readia.test, on throwaways:
  approve → the push carries the fields → the approved blend goes up with
  *Upload blends automatically* off → an approved source gets its job →
  the approved photo's re-render replaces the file. The no-server dry run
  passes.
- **Run in the iPhone Simulator 2026-11-06, not on a device or an iPad.**
  The phone's grid seals, Library sheet, Approved view and ⓘ sheet were
  seen on the iPhone 16 simulator (iOS 18.6) with the six scratch projects.
  Owed: a physical phone, the iPad pane, an approval made and a render run
  ON the phone (the simulator only displayed approvals made on the Mac).
  Render Edits in the iOS background fails as any GPU work does there; it
  should pause and resume, as a blend job does.
- **Two retired phone mirrors.** `iOS/gallery.preview.portrait.svg` and
  `.presets` draw the Gallery preview sheet the phone dropped on 2026-09-21.
  They are marked, not redrawn. Delete them, or say what they should become.
- **Mirror gaps left marked:** the Mac inspector's PICPLACE card is drawn at
  rest in the six preview files (its downloading / nearby dress needs a
  bound bench root to capture); an interval's and a photo's ⓘ sheet on the
  phone are captured, not drawn.
- **Superseded photo renders stay on the server** (asked of Readia in the
  brief, §3.6). On the device they go to the trash.
- **Encoding is unoptimised by decision.** 8-bit H.264 at source size for an
  edited clip (a 10-bit log clip is rendered to 8-bit), full-size JPEG 0.95
  for a photo. Steven's later job: caching and encode choices.
- **Render Edits for photos and interval shoots** is not offered. A photo's
  approval follows its edits; several named versions of one photo (a colour
  and a black and white) would need it.
- **A clip row has no "remove from this device"** of its own; the PicPlace
  card's Remove does it for the project's blends together.
- **The Projects tab** shows edited clips inside its one clips list and has
  no Output block.

### Gallery drag and drop on iPad and iPhone

**Detail:** [import-classification.md](import-classification.md) §11 ·
**Raised:** 2026-11-05 (Steven: drop a video, an image, or a set of both on
the Gallery and have each imported as a standalone photo or video capture —
no blend screens, no suggested workflow; a set that looks like an interval
shoot asks: a shoot, or N separate photos) · **the Mac is built — 2026-11-05,
code first (both Steven's calls), signed off by him on the running app and
mirrored the same evening** — `AppModel.importDropped` (the `.gallery`
door of `importStillSet`; `registerImportedMovie` is the video import
without the blend flow), `App/GalleryDropImport.swift` (the target and its
highlight, the strip under the header, the alert),
`ImportedStills.Reading.mayBeShoot` + its test, `LL_GALLERY_DROP`; mirrors
`design/macOS/gallery.drop.svg`, `gallery.importing.svg` and
`gallery.imported.svg`. Verified through the drop's handler on a scratch
library (doc §11). Left:

- **iPad and iPhone** (Steven: Mac only in this pass). The model side is
  shared; the Gallery needs the target on its compact and iPad layouts, and
  a drag from Photos carries picture data, not a file — stage it
  (`NSItemProvider.loadFileRepresentation`) and send a RAW+JPEG pair through
  `PhotoLibraryOriginals`, as the share sheet's door does. UI work: ask
  design or code first, then mirror both platforms.
- **No agent has made a real Finder drag.** `LL_GALLERY_DROP` hands paths to
  the function the drop calls; the `dropDestination` delivery and the live
  highlight are the API Create's video drop already uses, and were Steven's
  to try on the running app.
- **A large drop redraws the grid as it lands.** 240 photos took 12.9 s
  with the grid showing them arrive and 7.4 s with a filter hiding them
  (Debug build); `sample` shows the main thread busy throughout, in the
  grid's bodies under every index move and progress tick. Fine at that
  size. Measure a Release build and a 1,000-photo drop before deciding
  whether the grid should hold still while an import runs.

### Gallery mirrors (macOS) sit 6 pt high against the app on macOS 27

**Raised:** 2026-11-05, measured while mirroring the Gallery drop (the ⚠️
in the note at the top of `design/macOS/INDEX.md`). In the Debug build at
1310×800 the grid column's top edge is at window y 32 and the header's
divider at 86; every `design/macOS/gallery*.svg` draws 28 and 80 — a 28 pt
title bar and a 52 pt header — so the first row of tiles is 6 pt lower in
the app than in any Gallery mirror, past the contract's point or two. Not
yet known: whether the 4 pt is the system's title bar (then every Mac
mirror with a title bar carries it) and whether the 2 pt arrived with the
header's sync pill. Measure one screen outside the Gallery first, then
re-base the family together; the three drop mirrors are derived from
`gallery.svg` and follow it.

### Editor pages after the 2026-10-16 consistency audit — what is left

Shipped 2026-10-16 (code first, mirrors the same day): the Masks page is
**Regions** (`RailTab.title`; the case and the hooks keep `masks`, `regions`
answers too), `Regions*` once the project holds a drawn mask, a custom mask
file or a register shape (`PhotoViewerView.markedRailTabs`), the stacked
layout's Text / Frames / Regions pages draw the Editor page's top row
(`touchChrome`) and no rail bar, a swipe pages from every page and lands on
the same one (`EditorPagingState.page`, `EditorPager.carriedPage`), and the
phone's Regions page is two remembered sections (`OverlayMasksPanel(tabbed:)`,
`LL_REGIONS`). Left open, each small:

- **iPad landscape still moves the pill.** The floating layout (≥ 900 pt,
  wider than tall) draws the pill in the top row on the Editor page, but the
  Text / Regions pages take `railBody`, whose pill is the head of the rail —
  the very jump the audit removed on the phone. A floating Text / Regions
  card (the group panel's dress) is a design question first: no iPadOS file
  draws those pages. Portrait is fine (the rail holds the pill on every page).
- **Text carries no mark.** `Regions*` says a region exists; the Text seat
  could say the same for text layers (`overlayDocument.overlays`) — one line
  in `markedRailTabs` — once Steven wants it. The preview page's pill
  (`EditorPreviewPage`) marks nothing either: it loads no overlay document.
- **Frames does not carry across a swipe** — `consumePageRequest` refuses
  the page from outside (it exists only once a shoot's frames have loaded),
  so a swipe made on Frames lands on Editor. Letting it through needs the
  pill's selection to fold with `effectiveRailTab`, or every single still
  shows no selected seat.
- **The Simulator MCP backgrounds the app** (2026-10-16, iPhone 16 Pro sim):
  its `screenshot` and `tap` sent LetsLapse to the Home screen with the
  process alive — hooks (`LL_REGIONS`, `LL_PAGE`) and `simctl io screenshot`
  are the bench until that is understood; and `driver.py sim` reinstalls
  the app every run, which gave a fresh data container each time (the
  library survived, the `@AppStorage` section did not) — relaunch with
  `simctl launch --terminate-running-process` to check anything remembered.

### Share extension — many photos (and videos) from the share sheet (not started)

Since `79c1d91` the image document types in `App/Info.plist` put LetsLapse in
Photos' share sheet for ONE photo at a time (under More ▸ Apps on a device —
the 16 Pro and the 18 Pro; select two and it is gone); a timelapse set chosen
in Photos needs a share extension (`com.apple.share-services`), which is
offered for many photos at once. Measured 2026-10-13 with a probe in the Simulator: it appears in the row, gets
one `public.jpeg` attachment per photo (never the RAW), and inherits the app's
Photos access — so the same name + capture-time lookup reaches the RAW. It
cannot open LetsLapse (only an unofficial responder-chain call can) nor reach
the library in the app's container, so it would copy into an App Group inbox
(a new group, `group.com.regularsteven.letslapse`, on the app and the
extension) and the app would import from there on its next open — and it needs
its own small sheet, so design first. Videos could ride the same extension.

### PicPlace transfers: what is left after byte-level progress (2026-10-10)

Shipped 2026-10-10: uploads count the bytes in flight with the rate and time
left (`PicPlaceSendMeter`), a progress log line every 30 s, the checksum pass
counted on the card and the Lock Screen and kept between tries
(`PicPlaceChecksumCache`), and resumed jobs waiting for the session's first
`/status`. The server's half (the project PUT's memory,
`docs/picplace-project-put-memory-ask.md`) is live on picplace.co. Left open:

- **Downloads have the same gap.** `PicPlaceDownloadRun` uses
  `download(for:)` per file and reports only when a file lands — a big
  original coming down sits still the same way. The same meter fits
  (`didWriteData` on a per-task delegate).
- **Pause throws away the file in flight.** A presigned PUT is all or
  nothing, so pausing 47 s into a 599 MB segment (2026-10-07) cost every byte
  sent. Options: let Pause finish a file that is mostly sent, or say on the
  button what a pause costs. Steven to choose.
- **A long upload and a locked phone.** Only a press asks iOS to hold the app
  (a job resumed at launch gets 30 s), and uploads don't keep the screen on
  as blends and capture do; on 2026-10-07 even the pressed continued task ran
  out after 8 minutes. Options: keep the screen awake while a person's upload
  runs in front, or ask iOS on a resume too. Steven to choose.
- **Two server rounds of 30 s each.** A big first upload still asks PicPlace
  for addresses twice (before and after the checksum pass, ~30 s each for
  4,034 files) with nothing moving on the card; a retry with kept checksums
  asks once.

### PicPlace: render the poster at capture and import time (2026-10-16, not started)

Shipped 2026-10-16 (`PicPlacePushGate` in the Kit, `posterDeferredAt` on the
sync record, `LL_PICPLACE_BACKGROUND`): the push renders nothing while the app
is in the background — iOS aborts GPU work there, which is how fifteen of the
18 Pro's twenty auto-pushed projects went up as records alone on 2026-10-16
and were gated for six hours as failed renders. Now a new project waits for
the front and goes up whole (queued again on `didBecomeActive`), an edit's
records go without the poster and the poster push is queued at the next check
in front, and a poster catch-up waits. Still open: most pushes find no poster
on disk and render at push time — the 20-second debounce after a shoot — so a
phone locked inside those seconds defers every one of them. A poster rendered
at registration (`processPhotoBurst` / `setSource` / `registerImportedStills`,
in front, through `PicPlacePoster.ensure` with the auto-apply grade) would
make the push's `lastToken == token && file exists` fast path the common case
and take the GPU work out of the push. What it needs: the token on disk beside
the poster (a sidecar or an xattr), since the fast path reads it from the sync
record and a new project has none; a decision on the working copy (seconds of
GPU per DNG — better left to the push or the sweep, which already stands down
at `serious`); and a thermal rule, because right after a long shoot the device
is hot. Not a contained change, so parked here.

### Picture tiers — tile · poster · proxy (2026-10-03: contract written, picplace `c43f970`, pushes 1 and 2 live on picplace.co, tiles on and backfilled; stages 0–4 COMMITTED `e50aefc` and on every device; stage 5 BUILT the same night, uncommitted)

Steven's brief (2026-10-03): a full-size graded **working copy** per project on
PicPlace — the `proxy` kind the server already defines — so text, masks,
shapes, crop, collection stills and Shape-mation need no originals; a ~400 px
**tile** tier the server cuts from the poster so a 100,000-project gallery is
pulled in batches, not one poster per project; the poster unchanged. Rules: the proxy stops before crop
and overlays (records applied on display); none is made for an unedited
JPEG/HEIC (the original is the working copy); freshness rides as a token in
its name; the device holding the originals renders the proxy and the poster
in one pass, the server makes the tile (Steven's call, 2026-10-03, after a
first draft had the client make it), and the server never regrades;
renditions live in object storage as project assets. Two documents: `docs/picplace-picture-tiers-server-asks.md` (for the
PicPlace developer, first — server-made tiles from the poster, cross-project
rendition batches without the claim, rendition pointers on the index row,
formats, the `proxy` presence tier, a `/status` split, the bucket key) and
`docs/picture-tiers-plan.md` (six stages; **stage 0 landed 2026-10-03, plan §9**:
the count fix, the row and flag shapes, the names, the proxy token and D6
rule; **stage 1 landed the same day, plan §10**: `PicPlaceProxy` renders the
working copy beside the poster inside the records push, the sweep
(`runProxyQueue`) catches up old projects, `LL_RENDITIONS=render|sweep` —
bench-verified against picplace.test; **stage 2 landed the same night, plan
§11**: the server's tile fetched beside the poster on every pull, caught up
by the check (`settleTiles`, 100 per check until stage 3's batches), the
grid drawn from it through `ProjectThumbnailCache.tileSubstitute`, never
written to the disk tier, `LL_TILES_LOG=1` — bench-verified A → server job →
B; **stage 3 landed the same night, plan §12**: `PicPlaceRenditionBatch`
(negotiate/PUT/confirm and URL mints across projects), the sweep a hundred
copies per request with `replaces`, tiles a hundred per mint, the first
connection in pages of a hundred with one mint, lazy posters (fetched on
open), `bucket` on every PUT, `LL_RENDITIONS_SALT` — bench: 10 copies in 1
or 3 requests, 10 previews in 10 + 1 + 20, 10 tiles in 1 mint; Mac +
Mac + Simulator builds clean; **stage 4 landed late the same night, plan §13**:
`EditorAsset.workingCopy`, `ProjectCapability.overlayEdit`, the real editor on
`picture-<token>.heic` with the grade groups locked and only the crop
writable, Sky/Land and Find shapes off the copy, the preview page's
*Download Working Copy* button and `fetchWorkingCopy`, `LL_WC_PROBE=1`,
`LL_PREVIEW_PROMPT=:working` — Steven's issues 2 and 5 (Masks and Text on
previews) land here; bench-verified locally and A → PicPlace → B; **the
proxy-count fix the same night, plan §14**: a working copy no longer moves
the count a pull accounts for, and a held poster is kept by hash — the
first production night's re-fetch storm (the Mac 600×, old builds 887
posters); on every device since `e50aefc`; **stage 5 landed the same night,
plan §15**: `ProjectHoldings.hasWorkingCopy` + `presenceTier`, the pill's
green `photo.fill` beside a grey camera (*Working copy here*), the Gallery
filter, the card's *Working copy here* title and its line with a Remove
that needs no server check, Settings' renditions figure and *Remove working
copies not opened in 30 days*, presence tier `proxy`, and the exempt
project's copy retired through the developer's `POST /assets/delete`
(`0a33ec9`, `features.rendition_delete`) — bench-verified on picplace.test;
the step-2 client share landed 2026-10-04 (`81f32c5`), and the same
morning **the level moved out of the working copy and the poster became
the finished picture** (plan §17: `geometryOnly`, `FinishedPicture`, the
poster from the copy on a device without originals, the export through the
same renderer, an overlay edit marking the project edited) and **the
mirrors were drawn** (both sidebars' *Working copy here* row, the pill's
three copy states, the card's working-copy state on phone and Mac,
Settings' free-up variant — the platform INDEX notes of 2026-10-04);
**owed:** a phone capture of the two new iOS screens and Steven's look at
the pill sheet on a device; the change-feed client landed 2026-10-04 — see
"PicPlace sync cost" below). Supersedes connected-asset-states plan D2. Steven's issues 2 and 5
of 2026-10-03 (Masks and Text on a preview) land on the proxy in stage 4, not
on the poster. · large · seams: the editor's write paths that assume a source
(plan T6) — the working-copy mode guards `persist()` (crop only), the white
migration, as-shot reads and the Lightroom sidecar; `PicPlaceSyncPolicy`
skips non-travelling files, so the proxy is classified by name
(`picture-<token>.heic` at the project root, as the server names it); the
sweep pushes a proxy only at the server's revision (the race rule, round 2);
the asset-count check must ignore server-made assets BEFORE the tile backfill
runs on picplace.co (round 2, 2026-10-03).

### PicPlace: 21 blank previews on the Mac, a 20-minute launch check, three projects re-fetched every check (found 2026-10-03 night, fixed in code, device check owed)

Steven's Mac drew 21 preview-only projects (shot on the 18 Pro 27–30.9)
with no picture: PicPlace holds their records alone — the phone's card
says *1 uploaded*, the web page has no picture — so there is no poster and
no tile to cut, and since stage 3 a pull takes the tile only. Nothing in
the app re-sent a poster once the record said the push was done. Fixes:
(1) the check clears the poster note of a project this device holds whole
when the row's `renditions.poster` is null and queues a poster push, once
per 6 h per project (`posterResentAt`); (2) a push whose poster render
fails no longer stamps `posterToken` (an `ALARM poster:` line instead), so
the next check asks again; (3) the Mac's launch check "968 updated" over 20
minutes was a one-time migration — records written by the pre-count-fix
build counted working copies, the new accounting did not; (4) three
projects re-fetched on every check: a re-grade through the records push
left the old working copy on the server (no `replaces` on the per-project
negotiate), the row subtracts one copy by its pointer while a listing
leaves every copy out, so the counts never agreed — the push now names the
old copy as `replaces` (`PicPlaceSyncRun.Project.replacesProxy`, a plain
retry on `replaces_not_found`) — which the server's per-project negotiate
turned out to DROP (asks doc, ask 7), so after the confirms the run reads
the project's detail and retires every other confirmed working copy with
`DELETE /assets/{id}` under its claim — and the move test compares the row
with its own last count (`serverRowAccounted`), never with the listing's.
Owed: a
build on the 18 Pro (the holder of the 21), then watch its check log for
*holds no poster … sending one again* ×21 and the Mac's for their tiles;
ask the developer whether the 30.9 pushes ever negotiated a poster (a lost
PUT) or not (a render that failed on the phone), and whether the server
should retire a superseded proxy on its own when a pointer moves.

### PicPlace libraries leaked into each other at an iOS launch (found and fixed 2026-10-01, uncommitted)

The two-library bench (`docs/fieldtests/2026-10-01-two-library-bench/`, Mac on
`synth`, Simulator on a new library `synth two` of the same account) showed a
phone pulling the OTHER library's previews, then removing them, launch after
launch:
- **The race.** An iOS launch runs a *foreground* check and a *launch* check.
  The foreground one can merge before the handshake's `/status` has set
  `serverHasLibraries`; the check only reads `/status` itself when that flag is
  already true (`PicPlaceChangeSync.swift:203`), and `PPProject.isIn(scope:)`
  treats every row as in scope while it is false (`PicPlaceAPI.swift:172`). So
  the whole account is pulled into the open library: 113–114 previews, ~460
  requests, ~30 MB, each time the race is lost (three launches of four on B;
  B's 6 projects leaked into A the same way).
- **The undo.** The next check that knows about libraries removes them
  ("N preview(s) of other libraries' projects removed") and logs
  "N queued to send" on the way. The next launch pulls them again.
- **The conflict noise.** With everything in scope, a twin of another
  library's project (`buildings.02`, imported into B from a `.lapse` A already
  holds) is reported as an `unrelated` conflict on every such check — the shape
  of the ~60 repeated conflicts in the production Mac log.
- The Mac never showed it (its launch check waits for the handshake). The
  server's filing was right throughout.
- **Fixed the same day:** `librariesKnown` on the controller (set by the first
  `/status` of the session); the check and the first connection read
  `/status` themselves while it is false, and neither runs for a bound library
  without the answer. Re-run on the fixed build
  (`docs/fieldtests/2026-10-01-two-library-bench-after-fix/`, a third library
  made through the phone's door after a real sign-out and sign-in through the
  web sheet): nine launches, no pull of another library, no conflict, the
  moved project pulled once by the library it moved to. **Owed:** a device
  check on a real iPhone with two libraries, and Steven's production library —
  its repeated `unrelated` conflicts should stop if this was their cause.

Also seen, and since decided (a deliberate import wins — see the sync-cost
entry): **a tombstone and a re-import.** `buildings.01.lapse`
carries the origin of a project deleted that morning. On the Mac the check
ran first and moved the fresh import to the trash ("was deleted on PicPlace");
on the Simulator the push ran first and resurrected the tombstone. Same
action, opposite outcomes, by timing. What worked: content dedupe across
libraries (5 originals became server-side copies, nothing re-uploaded), a
move between libraries seen from the Mac ("is in synth two … left alone
here", no cost), and a twin by origin in another library being left unsynced.

### Editing a preview on the poster — agreed 2026-10-04, not started

Steven: shapes are added fast, one by one, and a person may or may not have
the proxy or the originals on the device — nor should they need them for a
shape; finer work downloads the working copy. Plan in
`docs/brief-after-picture-tiers-2026-10-04.md`, job 2: (1) the poster keeps the
pixel work only (grade, masked grades, level, crop) and text and shape
layers leave its render — every surface draws them live from the records
(item view, pager, editor, export composite; tiles an open sub-decision);
(2) `EditorAsset.poster(url)` mounts the Masks and Text pages on the poster
for a preview, touches mapped through the inverse crop and level, the §3.6
guards; (3) on a preview without a download: shapes, custom masks, Sky/Land,
Find, text; behind the working-copy download: crop, masked-grade sliders,
the loupe, Detail — an inline line on the control, no sheet; (4) the web
page shows the poster without layers until the developer draws them from
the records (ask filed). No new asset (the small copy is dropped). Two to
three days; done-when in the brief.

### PicPlace sync cost: the agreed client jobs from the one-photo trace (2026-09-30)

One photo was traced end to end on the `synth` test library: Mac import and
preset → picplace.test → web → Simulator pull. The report is
`docs/fieldtests/2026-09-30-synth-photo-sync.md` (raw data beside it). A
review of it the same evening measured the 1,405-project account on
picplace.test and Steven's production Mac library (1,553 records) and agreed
the list below. The goal is a migration of hundreds of thousands of photos
(multiple TB) to Hetzner through PicPlace; nothing here changes what a person
sees, only what it costs. The server side is the PicPlace developer's, as
asks: `docs/picplace-sync-cost-server-asks.md` (gzip, 503 on a storage
failure, `/status` totals, the unchanged manifest write, the request limit;
then the index read, records as rows and verification, to design together).

**Scale figures the jobs are judged against** (measured, linear extrapolation):
the whole-account index is 1.44 MB / 167 ms / ~15 KB of PHP memory per project
at 1,405 projects (each row carries a presence entry per device, ~1 KB); a new
photo costs 16 API requests, so 300,000 photos take 13 days at the 255/min
budget (5.7 days at 7); the first pull of 695 previews to a second device took
21.5 min on picplace.co, paced by the budget; `sync-state.json` is 741 KB and
rewritten whole on every save; the check's library pass is 0.3 s.

**The before/after:** `tools/sync-cost-bench/` (2026-09-30) — import photos and
`.lapse` projects on the Mac, edit three of each, let the Simulator pull, edit
three there, see what the Mac re-pulls; every request named by the app's own
`LL_PICPLACE_TRACE` lines, a data-pack report per run. Run it once before the
first job lands and after each one.

**Done 2026-10-01** (measured with the bench, same 14 photos, before → after;
report `docs/fieldtests/2026-10-01-sync-cost-bench-after-jobs/`):
- *One `/status` per check* — the repair re-reads only after it changed
  something, and the check hands its own answer to the usage line. An idle
  check 5 → 2 requests; a Mac launch 11 → 7; importing 14 photos 198 → 178;
  editing 3 photos 31 → 23; the Mac picking up 3 edits 22 → 15.
- *A pull's download URLs in one request* (`mintDownloads`): 4 → 3 API requests
  per pulled project (the Simulator's log of the stalled first launch,
  `raw/03b-sim-pull-first-launch.log`: 14 pulls, 14 of each request).
- *Sync-state writes coalesced*: one write per second and a half of asks,
  flushed on resign-active, background, quit and a library switch.
- *An iOS launch runs one check, not two*: the launch check is not repeated
  when a check completed within the last minute. A Simulator launch 12 → 6.
- *One push cycle for a small new project* (later the same day): a project
  PicPlace has never had from this device, with at most 4 heavy files and
  100 MB of them, goes up whole (`wholePushPolicy`, `.everything`) when
  originals may go at all; anything larger keeps the records push and the
  pausable originals queue. Importing 11 photos: 77 requests, 6 per project
  (claim, PUT, negotiate, confirm, presence, release) where it was 14
  (`docs/fieldtests/2026-10-01-single-cycle-bench/`). The heavy figures on the
  record are the heavy files' alone, and the free-up gate was exercised on
  such a project: originals removed after its own fresh read, then downloaded
  back (`raw/` of that folder).
- *The "is it on PicPlace?" reads in batches*: the look after an upload is
  one sweep for every project waiting (`sweepVerifications`), and the
  originals and blends queues read ahead a hundred projects per request
  (`heavyListReadAhead`, `POST /projects/assets`). 139 projects with their
  verified marker cleared: 3 requests, where it was 139. What it saves on
  Hetzner, where uploads wait to be read back, is not measurable on Garage.
- *A deliberate import wins over a deletion* (Steven's decision): the check no
  longer trashes a copy that joined the library after the project was deleted
  on PicPlace; it pushes it, which restores it there. Tested: export, delete,
  re-import with sync held, then a check ("the import wins; restoring it
  there"). `resurrect: true` rides that push since 2026-10-04 (step 2's
  client share, below), so the server's refusal of every other PUT on a
  tombstone can be switched on once every device runs it.
- *Device check against picplace.co* (the same evening, three devices):
  `docs/fieldtests/2026-10-01-device-check.md`. It held — one check per
  launch, six requests per originals upload, a 17 GB timelapse at the line's
  speed, verification through the batched sweep — and found two things, both
  fixed: a preview re-fetched its records and poster every time another device
  uploaded that project's originals (`settleAssetCountMoves`), and the
  read-ahead asked about projects it would never look at. **Still owed from
  it:** the index read twice at a launch, the size of the look at a large
  project waiting to be verified, an edit between devices, two libraries on a
  device.
Byte counts of that run are not comparable with the first: the same photos
were already on the account, so originals and identical posters became
server-side copies.

**Done 2026-10-04 — the client's share of step 2** (the developer's push
`7316b0b`, flags `md5_uploads`, `storage_unavailable`, `noop_put`,
`resurrect_required`): every file a run sends declares its `md5` at
negotiate — hashed from the same read as the SHA-256 where the file is
hashed here, and for a file whose SHA-256 came from `assets.ndjson` (no
read) hashed once just before the PUT and negotiated again with it
(`PicPlaceSyncRun`, step 4b: one extra negotiate per batch of new files, a
re-sync reads nothing) — so PicPlace signs `Content-MD5` into the PUT and
confirm marks the asset verified with no read-back; the batch renditions
path declares it too. A `503` holds every request for the server's
`Retry-After` (`noteRateLimit`), as a `429` does. A push that resurrects a
tombstone says `"resurrect": true`. Confirm's `verified` already stopped
the polling. Bench on picplace.test: a re-grade's two new files declared,
PUT with `Content-MD5`, verified at confirm (`verified_at` set, `md5`
stored). Not measurable here: Hetzner's read-back queue, which this empties.

**Done 2026-10-04 — step 3's client, the change feed** (the developer's
`77d1c4f`, live on picplace.co the same morning; `features.change_feed`):
the check keeps a virtual index (`PicPlaceChangeFeed.swift`) — the whole
index once, kept on disk beside the sync state as the server sent it
(`PicPlace/index-cache.json`, rows tagged by shape, the device names the
feed's rows need with it), then `GET /changes?since_seq=&library=&limit=500`
patched in whenever `/status`'s head for this library is above the
watermark, and no read at all when it is not; `410 resync_required` reads
the whole index again. The merge pass runs over the virtual index exactly
as it ran over the real one, so local edits are still found and queued.
The usage line reads it too, which removes the launch's second index read.
Bench on picplace.test (170 rows): a launch after `LL_PICPLACE_FEED=reset`
reads the whole index once (267 KB) and seeds the watermark from `/status`;
the next launch reads the cache and `/status` and nothing else; an edit's
push moves the sequence, and the following launch takes one `/changes` page
with that one row. On Steven's Mac this replaces a 250 KB index read per
check. Owed: a watch on production — the first full read per device after
the install, then `picplace: feed —` lines only.

**Done 2026-10-04 — §B's client, the records inline on the PUT** (the
developer's `records_inline`, live on picplace.co with `limits.records_max_bytes`
8 MB): a records push whose `/status` says `records_inline` carries
`records: { metadata: <metadata.json as an object>, assets: [ <one object per
assets.ndjson line> ] }` in the PUT body, verbatim from disk
(`PicPlaceSyncRun.inlineRecords`), so the server holds the two documents as
rows the moment the manifest lands and needs no bundle read to index them;
`records: null` goes only when both files are absent; records over the cap
are left to the bundle ("records of N bytes over the cap; the bundle carries
them"); a `413 records_too_large` sends the same PUT once more without them.
The bundle is unchanged, and the pull still reads it. Beside it the whole
index is now read in the feed's slim shape (`GET /projects?shape=feed`,
~1.4 KB a row → ~0.9 KB on the bench; the device names from one
`GET /devices`), and feed rows name every holder (`presence.devices`,
the server's key is `device`), so *Also on* no longer shrinks for a row
learned through the feed; a slim shape the app cannot read falls back to one
full-shape request, never a failed check. Bench on picplace.test (R1–R3):
"records inline: 1 asset record(s), 1249 bytes", PUT up 2.8 KB, the server's
`GET /projects/{uuid}` returning the metadata keys and the asset record; a
100-byte cap (`LL_PICPLACE_RECORDS_CAP`) leaves them to the bundle; the full
index in the feed shape 238 KB for 170 rows, decoded, watermark seeded.
Owed: the pull reading `records` from the row instead of the bundle (step 5's
second half, when the server offers it), and bulk PUT (step 6) for the
migration paths. Found on the first device logs the same hour and fixed: the
feed moved its watermark in memory and never asked for a sync-state write, so
on iOS (where a kill flushes nothing and an idle check dirties nothing) the
cache ran ahead of the saved state and every launch after a feed page read
the whole index again (3.6 MB on the 16 Pro and 12 Pro). The watermark now
asks for the write wherever it moves, a cache at or past the state's watermark
is read and the state adopts it, and a cache left unused says why in the log.
The same logs showed the iPad M3 re-pushing two DNG projects whose poster it
cannot render ("frame-00003.dng did not render") on every 3-minute check as
poster catch-ups — each PUT and bundle moving the sequence for every device:
the records-policy branch recorded the poster as sent although the render
failed, and the 6-hour re-send stamp lived on the record the push replaced.
Fixed: a failed render is never recorded as sent, the stamps survive the
push, the record remembers the failure (`posterFailedAt`) and the check and
the queue leave the poster alone for `posterResendInterval`; an edit's push
renders anyway and clears it. Bench D0 + L1–L3 on picplace.test with
`LL_POSTER_FAULT=1` (DEBUG: every poster render fails): one push, then
"0 queued" on every check and after a relaunch; the stamp aged by 7 h → one
push with the poster, stamp cleared. Trap for the bench: a server-side
change made outside the API (a dropped asset row) moves no sequence, so the
virtual index never sees it — pair it with `LL_PICPLACE_FEED=reset`; and the
holder-side poster branch needs the originals here (`LL_PICPLACE_DOWNLOAD`
restores a fixture's).
And the reason the devices still read the whole index after the watermark
fix: the controller's `loadIndexCache()` call sat inside the `#if DEBUG` block
that holds the launch hooks, so no Release build ever read its cache — the
Mac bench is a Debug build and never saw it. Moved out; the 16 Pro, 12 Pro and
iPad M3 now launch on "the index cache read: 1812 row(s)" and "nothing
changed … the index is not read" (no `GET /projects` at all), and a launch
that finds no cache names the path and the folder's contents. Rule from it:
anything production-bound added near the hook region of an `init` is checked
in a Release build on a device, not on the Mac bench.

**Agreed, not started — client (`App/PicPlace/`):**
*(the first, fifth and sixth bullets below are the ones done above)*
- **One `/status` per check.** `repairBindingLibraryIfMissing` re-reads it
  unconditionally at its end (`PicPlaceController.swift:947`) and
  `refreshUsage` reads it again (`:962`); pass the check's status through. An
  idle check goes from 5 requests to 2.
- **One push cycle for a new project when originals are on** (`.everything`
  instead of minimal then originals): 16 → 7 API requests, manifest written once.
  Looked at 2026-10-01 and left: the record bookkeeping after a heavy push
  (`serverHeavyFiles = record.files`, `heavyDigest`, `verifyAfterUpload`)
  assumes the push carried only heavy files, and those fields gate free up
  space — it needs its own careful pass, not a quick change.
  Skip the `GET /projects/{u}` before a first-ever originals upload
  (`PicPlaceAutoSync.swift:1089`); negotiate already dedupes.
- **No per-project verification polling.** `verifyAfterUpload` reads
  `GET /projects/{u}` up to 43 times over 30 min per uploaded project
  (`PicPlaceAutoSync.swift:1005`). Garage verifies at confirm so the bench
  never shows it; Hetzner reads objects back, so a migration would start one
  poller per project. Replace with one batched `POST /projects/assets` sweep
  (100 uuids) on a shared timer.
- **The originals queue's "already there?" check through the same batched
  read**, not `heavySetOnPicPlace`'s per-project `GET /projects/{u}` (the
  server fetches the manifest from object storage on every one of those).
- **Mint a pull's download URLs in one `assets/urls` call**
  (`PicPlaceLibrarySync.swift:414`): 4 → 3 API requests per pulled project.
- **Coalesce `saveSyncState()`** (30 call sites; whole file, pretty-printed,
  atomic): at most one write every few seconds plus one at the end of a queue.
- **Storage down = hold the whole queue.** When the server answers `503` +
  `Retry-After` (its side of this list), treat it like the can't-reach gate:
  one hold, one next-try time, not four retries per project on its own backoff.

**Agreed in principle, to design before the migration:**
- **The index read.** `GET /projects?include_deleted=1` returns the whole
  account every check; at PHP's 128 MB it fails near 6,000 projects (512 MB:
  ~30,000), and every device's check then fails. Agreed direction: a cheap
  change token in `/status` so an unchanged account skips the index entirely;
  then a bucketed, paged full pass (the asks doc's section A: buckets by
  capture month with per-bucket tokens, cursor pages within a bucket). Not
  "ask for only this library": the client reads the whole account on purpose
  (departures to other libraries), so scoping is a merge-logic change.

**Parked, to return to:** verification by read-back on Hetzner (probe whether
a wrong `Content-MD5` is refused at PUT); multipart uploads (5 GB cap, no
resume — ProRes shoots will need it); confirm's one storage HEAD per file in
sequence for long timelapses; bulk create/negotiate endpoints; posters as the
preview every device pulls (378 KB average → ~113 GB per device at 300k —
Steven wants a proper thumbnail / poster / working-file distribution design).

**Traps for whoever picks this up:** picplace.test compresses JSON and speaks
HTTP/2; picplace.co does neither (the gzip line is the first server job).
Garage verifies checksums at confirm; Hetzner does not. Test anything about
verification, compression or latency against picplace.co.

### Synthetic generator: the follow-ups from its move and its new subjects (2026-09-30)

The scene kit left `docs/design/kit` for its own repository,
`letslapse-generator` (`docs/design/generator.md`). It now generates doors,
arches, windows, buildings, flowers and a solid tram at any yaw, with exact
per-object ground truth (`schema_version` 2.0). Reports are in that
repository: `docs/reports/job-1-extraction.md` and `job-2-subjects.md`.
Owed here, none started:
- **shapesynth reads the generator's `kit/` by path**
  (`tools/shapesynth/kit.py`). Make it consume `llgen generate` output
  folders instead, so the record is the only coupling between the repos.
- **Two version keys** in every record: `schema: 1` (the Kit's
  `SceneManifest.schema`, a required Int) beside `schema_version`. Folding
  them needs `SceneManifest` to accept a missing `schema`.
- **The Kit reads none of the 2.0 ground truth yet**: `objects[]`, yaw,
  colour, attachments, visibility. That is the input for validating the AI
  metadata against it (out of the generator brief's scope).
- **`docs/design/scenes.ai`** (28 MB, unreferenced, committed the same
  evening as the kit) is probably its source art. Move it to the generator?
- Generator-side questions, answered there: `windows-aspect-drift` crosses
  the Kit's square band, so one `--family` drops half the set; tilt and
  camera pitch are not modelled.

### Blend jobs: pause, resume, outlive the app — built 2026-09-30, pause/background checked on the 18 Pro

A blend used to die with the app: backgrounded (iOS runs no GPU work there; a
phone left to auto-lock backgrounds itself), quit or crashed, the run and its
recipe were gone and the half-written `.mp4` had no index. Now every run is a
job folder (`Projects/<id>/.jobs/blend-<id>/`, `App/BlendJobs.swift`) whose
engines write finished pieces every ~10 s of work and a checkpoint after each
(`Kit/.../BlendSegments.swift`, 12 tests: exact on ProRes, H.264 and HEVC
Main10 within codec tolerance, stills paths, resume twice, stale pieces,
changed recipe, cancel). UI signed off design-first the same day (seven
mirrors, `docs/design/iOS/processing*.svg`, `blend-resume-offer`,
`project-detail.video.blend-{paused,restart}`). Verified on the Mac (pause →
quit → relaunch → resume; `kill -9` → resume; quit → offer → resume; the
card) and the iPhone 16 Pro Simulator (Pause, Resume, Resume Later, the card,
background → auto-pause → return → auto-resume, kill → offer → Later /
Resume, Start Again), outputs matching an unbroken render.

**On the 18 Pro (iOS 27, Release, 2026-09-30 10:13):** a stills job ("Stack
29. 9. at 17:24", 404 photos → 202 frames at 4032×3024) paused by hand twice
and sent to the home screen twice: each background paused cleanly in ~1.1 s
(no GPU error behind it), each return resumed by itself, the job saved and its
folder went. The clip decodes to the same 202 frames at the same times as the
uninterrupted blend of the same recipe from 29.9 (mean PSNR 55.4 dB, lowest
41.6). Steven: "looks good from my tests".

Owed:
- **The rest on a phone:** the relaunch offer after a force-quit (and its look
  on iOS 26/27 — only seen on the 18.6 Simulator), Resume Later and the card,
  a video-source job, and a lock with the screen held awake.
- **Joined pieces carry hidden duplicate index entries.** A clip joined from
  pieces by the passthrough export holds extra sample-table entries — flagged
  discard by ffprobe (112 on the 18 Pro clip, 143 and 183 on the Mac bench
  clips), pointing at bytes already in the file (no size cost) and hidden by
  edit lists. AVFoundation never vends them: the save check
  (`RenderVerifier`), the time slicer (`AssetFrameProvider`) and the tail
  passes all count the right frames (checked), and players decode them
  correctly. A tool that walks the raw sample table sees too many. A cleaner
  join (reader → passthrough writer with retimed samples, or
  `AVMutableMovie`) is the fix if it ever matters.
- **Not checkpointed, re-run on resume:** the single-image stack
  (`stackPhotos`), the time-slice poster fast path, the Mac's constant-window
  runner (`MacVideoJobRunner` keeps its own PNG-scratch resume), and the tail
  passes (reframe, crop, grade, slicing — short re-encodes of the finished
  clip). A long single-image stack of thousands of stills is the one that
  could still cost minutes.
- **Background GPU (nice-to-have, parked):** iOS 26's
  `BGContinuedProcessingTask` with `requiredResources = .gpu` could keep a
  blend running behind the lock screen on devices that allow it — needs its
  own identifier family, the entitlement, a `supportedResources` check and the
  2026-09-25 registration rules (`bgcontinuedprocessing-registration-crash`).
- **Discard asks nothing.** The card's and the offer's Discard throw the
  saved pieces away at once, as drawn; a confirm is one line if it bites.

### Landscape "missing progress/burst bars" (raised with the horizon level) — needs the mode

Raised with the 2026-09-30 horizon-level report. The level itself is fixed
(`LevelIndicatorBar`, Kit `HorizonLevel`) and passed Steven's 18 Pro test the
same day. The missing bars were not found: in the current code landscape
draws the burst pill in Photo and Interval and the recording readout in Video
(`landscapeLayout` → `burstStatusPill`, `landscapeIntervalRow`,
`landscapeRecordingReadout`) — the job needs the mode and a screenshot. One
orientation weakness that may be behind "unsettled when launching in
landscape" was fixed with the level: `currentInterfaceOrientation()` answered
portrait whenever the scene was not `.foregroundActive` (launch, Control
Center, an alert), so a landscape launch's orientation state and shutter
cluster started a quarter turn wrong until something asked again —
device-unverified.

### `ShapeDetectionModeTests.testExternalEnginesKnowTheirRigDetector` fails

Fails on a clean checkout of `ed94c6f` as well (seen 2026-09-30): the engine
lists come back in a different order every run — a set compared as an array —
and `.all` is missing from the actual side. Unrelated to the blend work.

### PicPlace quiet sync and the "can't reach" gate — built 2026-09-29, device check owed

After the Mac ran hot and the Project Syncing sheet flashed on 2026-09-28 (a
Size sort measuring ~1,300 projects; each write woke the push machinery for
nothing), and a network that blocks picplace.co with a fake certificate:

- **Only edits wake sync** — `noteProjectChanged` returns unless the project
  moved past its PicPlace base (`hasMovedPastBase`).
- **One "can't reach PicPlace" gate** — the client reports no-answer failures
  (`PicPlaceClient.reachability`); the controller closes `unreachableUntil`
  (1, 2, 4 … 30 min), `autoAllowed` is false meanwhile, edits wait in
  `heldPushes` (no timers, no requests), one look at the end of the backoff or
  on a network change, and the first answer releases everything.
- **Fail fast** — one retry for a request with no answer (none for TLS or
  certificate failures, no network), a 30 s timeout.
- **Idle means idle** — the timer checks every 15 min when the app isn't in
  front; `libraryPass` answers from its memo when nothing was written and no
  file changed; the blends and originals walks skip when nothing moved since
  their last whole walk (`WalkKey`, 30 min at most).
- **The drawer** — the sending block only once a push has begun; one line
  "Can't reach picplace.co · N changes waiting · next try HH:MM" while silent
  (signed off; mirrored in `docs/design/iOS/projects.sharing.unreachable.portrait.svg`).
- **The transfer import window** — "already here" from one index read
  (`LibraryIndex.liveProjectIdentities`), not a table scan and a document
  decode per offered project per redraw (1,553 offered pinned the main thread).

Benched on the Mac against picplace.test (`LL_PICPLACE_OUTAGE=10:40`,
`LL_PICPLACE_RENAME=…@20`, `LL_SYNC_PANEL=1`): the gate closed on the first
offline failure, the queue held instead of failing through, the edit made in
the outage waited, the look after the backoff found PicPlace and released it;
10 checks read the library twice. Owed:

- **A device run** (iPhone, Release) — sync as usual, then Airplane Mode for a
  few minutes with an edit: one gate line, no retries in the log, the edit
  goes when the network is back.
- **A real blocked network** (the `sad.certificate…` one) on the Mac: one
  "can't be reached" line, then silence until the next look.
- Still open, separately: the Projects list decodes nearly every
  `project.json` per redraw once a library passes the store's 512 (the
  `if let … model.capture(id:)` in `ProjectsView`'s `ForEach`, the card's
  `blends(for:)`) — the heat of 2026-09-28; and `PicPlaceController.pull`
  rewrites all of `sync-state.json` after every pulled project (2.1 GB
  written in one first connection).

### Holy Grail highlight guard — a runaway net since 2026-10-02, device check owed

Built 2026-09-28 for the 18 Pro telephoto runaway
(`docs/fieldtests/2026-09-28-18pro-holy-grail-runaway.md`); its first dusk
(2026-10-02, `docs/fieldtests/2026-10-02-18pro-dusk-guard-freeze.md`) came out
~3.8 stops dark: a freeze bug, a drift paused all night, and an absolute 10 %
threshold that fired on the camera's own dusk rendering. Rebuilt the same day,
by Steven's decision, as **a runaway safety net only**: the ramp may not put
clearly more of the frame at white than the shoot opened with (+10 points
holds, +20 steps down ⅓ stop a window, within +5 the limit sits at least ⅙
stop above the frames that showed room); the drift pauses only while the
frames show that excess or the net is holding. `HolyGrailRampEngine`
(`highlightOpening`, `highlightExcess`, `highlightCeilingGain`), pixel side
unchanged (`HighlightTally`, `LiveBlendRawController.sensorHighlights(from:)`,
the video tap's `sampleLinearLight`). Kit-tested — the freeze, the drift, a
17 %-at-white opening left alone, the 2026-09-28 dusk, a sunrise both ways.
Owed:

- **A sunrise Dynamic DNG run on the 18 Pro** (Steven: 2026-10-03, 06:00–08:00,
  every 3 s — the logic in reverse). Pass: the shoot follows the light up;
  `highlights` issues only if the frames really put ≥ 10 points more at white
  than the pre-dawn opening; no freeze (`tools/ramp_audit.py`, guard columns
  and the opening line). The net does NOT guard the dark direction — a meter
  fooled into reading a brightening scene as brighter than it is would
  under-expose; watch for it.
- **The 16 Pro beside it on the same build**, same view if possible — the
  comparison 2026-10-02 lacked. It should never log a `highlights` issue.
- **Cost:** the DNG reading's second look (~25 ms on the M4 Max for 48 MP);
  BLEND 1 pass-through pays a whole decode at most every 4 s — watch the
  12 Pro at short intervals.
- **JPEG/HEIC:** a Dynamic run — the net judges output codes ≥ 254 against the
  same opening rule.
- A simulator/replay harness for the ramp (Steven, 2026-10-02): replay a
  recorded shoot's `capture_log.json` through the real engine, with its stored
  frames re-exposed in the decoder for the highlight readings — the method
  that reproduced 2026-10-02's live readings within a point.

Left as they were, by decision (the net makes them harmless; each wants its
own fix): the anchor drift still trusts the AE's opinion and still moves a
stop a minute at 3 s; APEX brightness still compresses past correct exposure;
the delivered shutter still comes from EXIF `ExposureTime`, which rounds long
exposures to 1/n (0.73 s → "1 s") — `ShutterSpeedValue`, or the bracket's own
commanded value, is exact; clipped pixels read 1.05–1.21 on the "sensor
scale", not 1.0 (the net compares a reading with the opening, so it cancels).
Protecting a bright sky below the camera's own exposure is the "Sky first"
job below.

### Sky first — a second, switchable metering method beside today's (2026-09-28)

From the runaway review with Steven: keep today's meter frozen as the default
("Camera") and add one that meters the frames it shot at the exposure it
commanded, with large bright areas as the ceiling ("Sky first"). The pattern
is the one the app already uses twice — Render Variants (frozen, append-only,
a ledger) and the Auto blend strategies (all resolved every window, one
actuates, all logged): every Dynamic/Ladder run computes both, the chosen one
drives, the other rides the log, so every shoot — the 16 Pro's included —
shows what Sky first would have done at no risk. A row in Settings ▸ Recording
(name to agree), stamped into `capture_log.json`, a remote command for bench
runs, `ramp_audit.py` side by side, and a check that flags any meter moving
with the ramp's own steps. Steven's rules for it: the sky and clouds lead —
protect the sky even if the foreground darkens, JPEG and HEIC too; a sky
under ~10 % of the shot must not run the shoot; no per-lens ISO rules, and
high ISO is fine where it is clean — blown areas are what is not. First
estimates for "large": points (< ~1 % of the frame per region: the sun's disc,
lamps, windows) may clip; patches (1–10 %) may clip partly; areas (≥ 10 %)
must not, with ~⅓ stop of headroom; all clipped pixels together under ~3–5 %;
per colour channel. Noise preference: later (Steven). Design-sync applies to
the Settings row.

### Dynamic, Ladder and Basic — who owns the interval and the stack (2026-09-28)

Steven: Basic does what the user asked, and uses more time when the frames
need it (today a 2 s interval that cannot hold five 1 s frames drops them —
the runaway night got 1–2 of 5); Dynamic is LetsLapse's entirely (interval,
blend and exposure); Ladder is the ladder's (each rung owns interval, blend
and its exposure box; the servo and the highlight rule work inside it).
The blend's job is to fake a longer exposure — an ND filter in daylight — and
at night the long shutter does that already. Proposal to explore: one
"coverage" target (how much of each interval the shutter is open, film's
shutter angle) sets Dynamic's blend depth on any device — many frames in
daylight, one at night, more only once the interval passes the 1 s frame
limit — and the light stretches the interval up to a user limit (EVERY=Auto
already widens it). Zone's table (8 → 5 → 3 → 2 → 1 frames as light falls)
is already half of this. Needs its own design pass (dials, SVGs).

### The DNG blend works in Core Image's shouldered space, not linear light

Found 2026-09-28 while building the highlight guard. The blend decodes each
Bayer frame with `CIRAWFilter` defaults (`boostAmount 0`), which applies the
DNG's BaselineExposure (+3.82 EV on an 18 Pro telephoto frame) and then
compresses highlights into a shoulder topping out near 1.2: median ×14.2,
90th percentile ×9.7, 99th ×3.2, brightest ×1.3 against the baseline-free
decode of the same file. So `FrameLuminanceStats`' "1.0 = sensor saturation"
is not true there — Lumen's thresholds and `fractionAbove98` read a
compressed scale — and the authored blended DNGs carry that shoulder in
their "linear" data (less highlight latitude in the grade than the originals
had). Look at `extendedDynamicRangeAmount` / the other `CIRAWFilter` knobs,
or blend at baseline exposure 0 and carry the lift in the DNG's own
BaselineExposure; measure against Apple's originals before changing a pixel.

### Share project leaves its `.lapse` in `tmp/` when the screen goes away mid-export

Confirmed 2026-09-28 (Steven's report; a 24 GB `Victory Bridge Sunset.lapse` in the Mac's
`$TMPDIR` from a Release build's 16:56 export, no sheet up, nothing holding it open).
`exportProject` (`AppModel.swift`) writes `<name>.lapse` straight into `temporaryDirectory`
(unsandboxed Mac: `/var/folders/…/T/`), and its one delete is the archive sheet's `onDismiss`
(`ExportedArchiveSheetModifier.discardArchive`, `ProjectArchiveShare.swift`). **That path
works** — Share → sheet → Done removes the file at once, from the Gallery pane and from the
item view's inspector. The leak is an export that never reaches its sheet: the result is
assigned from an unstructured `Task` to the calling view's `@State`, so when that view has
left the hierarchy — a tab switch (the Mac keeps only the selected tab), Open into the item
view, a deselect, a pop on iOS (same code, untested there) — the archive is written, handed
to a dead view, never shown, never deleted. Reproduced on a scratch root with a 1.5 GB
project: Share then *Projects*, and Share then *Open*, each left the file; Share → Done did
not. A 24 GB project takes ~30 s to archive and the pane's footer **Share** shows nothing
meanwhile (the inspector row says "Sharing…"), so walking away is the natural move.

Nothing else reaches the file: Clear cache and the storage figure (`isCacheItem`) do not
match `<name>.lapse`, and `ImportStaging.sweepOrphans` takes only its own prefix. It is one
orphan per project name (`DirectoryArchive.write` replaces a same-named file); the Mac's
`dirhelper` should drop it after 3 days untouched, iOS purges `tmp/` only when it wants the
space. Quitting with the sheet up is not a path — the quit is ignored while it is open.
Found in passing: the pane's footer Share skips `ask(.exportProject, …)` and
`GalleryPreviewPanel.exportShare` swallows every error, so a preview-only project or a
full disk (which this orphan helps cause) makes Share silently do nothing.

Fix shape: export into an app-named folder (`tmp/letslapse-export-<uuid>/<Name>.lapse` —
the share keeps its filename, and Clear cache and the storage figure see it); keep the
pending archive somewhere a navigation cannot drop it, or cancel the export and delete its
output when the view goes; an age-gated launch sweep of those folders (a second LetsLapse
copy may be presenting one — see `sweepOrphans`); "Sharing…" on the footer button. Not
on the share's completion: `ShareLink` has none, and the sheet can share more than once.

### Nearby originals — import a project's originals from your own device on the same network

**Raised:** 2026-09-28 (Steven) · **Size:** large · **Detail:**
[nearby-originals-plan.md](nearby-originals-plan.md) · **Server ask:**
[picplace-nearby-key-ask.md](picplace-nearby-key-ask.md), going to the PicPlace developer
first; the app work waits on their answers · **Working mode:** code first, SVG mirrors
after sign-off.

A preview on one device (records and poster from PicPlace) whose originals are only on
another device of the same PicPlace account, on the same network, gets **Import originals
from iPhone 18 Pro**. It uses the existing LAN transfer, with no pairing code and no *Share
projects with nearby devices* on the phone: the account is the trust, through a key only
its signed-in devices can read (the ask). The button shows only when a device nearby holds
all of what is missing. Files are checked against the preview's own `assets.ndjson` hashes
and land the way a PicPlace download does; the Mac's upload can then relay them to
PicPlace. Decided 2026-09-28: a phone serves only while LetsLapse is open; a new "fill in"
request rather than the Create tab's whole-project import; model names ("iPhone 18 Pro")
where iOS says "iPhone". Stages 0–6 are in the plan §11.

**2026-09-28: built (stages 0–4 and N13), bench-verified on two Simulators, and
device-verified** — Release on the 18 Pro → 16 Pro against picplace.co, where PicPlace
deployed the key the same day: both phones fetched the key on launch, three imports with no
failures, 369 MB at about 9.5 MB/s over Wi-Fi (plan §15). Committed `cf702fe`; the SVG
mirrors drawn the same day (plan §15). **Steven's call:** the project card's action
*Import from iPhone 18 Pro* wraps to two lines and cuts its caption before the size —
recommended: *Import originals* as the action (the sibling of *Download originals*), the
device named in the caption. Owed: Stop mid-send and the *Sending originals to …* row seen
on a device, a blend import, N13 on a real pull, a Mac importing (sign it in to picplace.co
first), and the bench clean-up (the two Simulators, the `nearby-bench-*` tokens on
picplace.test, `LetsLapseRun/libraries/nearby-bench-b`).

### Gallery multi-select menu — Add to Collection and Export / Share for several projects

The Gallery's menu on a multi-selection (2026-09-28, `GalleryGridContent.batchContextMenu`)
offers Clone and compress…, Upload to PicPlace and Delete N Projects…. Steven's list also
had two it cannot offer yet:
- **Add to Collection.** Collections hold blended clips and stills (`LapseCollection`
  members), not projects — there is no "add these projects" at all. Decide what adding a
  project means (its newest blend? its hero still? every blend?), then a batch add.
- **Export / Share.** `exportProject` writes one full-size `.lapse` per project into
  `tmp/` for one share sheet (`ProjectArchiveShare.swift`); N projects would mean N full
  copies at once. Needs a multi-archive export (sequential, into one folder or one
  share) before it can join the menu. (Saving the *finished* pictures and clips of
  several projects to Photos is its own job, built 2026-12-04 — *Gallery: Save to
  Photos for a multi-selection*, [gallery-save-to-photos.md](gallery-save-to-photos.md).)
- ~~The single-project menu's Delete… deleted at once~~ — confirms since 2026-09-28
  (the same dialog, worded for one project).

### HEIC capture — a device run, and what it touches downstream

Output in the capture format sheet (Photo + Interval) gained **HEIC**
(2026-09-27, code first): offered where the photo output lists HEVC
(`CameraController.stillsHEICSupported`), stored as `IntervalOutputFormat.heic`
under the same key, resolved per run (`runStillsHEIC`) — plain stills via
`AVCapturePhotoSettings(format: [AVVideoCodecKey: .hevc])`, blended windows
via `ImageExporter` `.heic`; Capture Flat writes HEIC too; the remote takes
`setOutputFormat:heic`. Owed:
- **Device run — done in part (2026-09-27, 18 Pro, Release `06c5d3d`, over
  the remote with `shoot.py --output-format heic`).** 3 Photo shots and a
  Basic Interval run (2 s, blend 1, 6 of 6 frames) all landed as real HEIC
  (`ftypheic`, HEVC; 0.76–1.4 MB, 3024×4032, EXIF + GPS carried); the format
  line read `4032×3024 · HEIC` throughout; capture logs say `heic-flat`
  (Capture Flat was on, so the flat HEIC write is proved); `shoot.py audit`
  PASS, no alarms, no crash reports. **The blended-window path has had its
  device run since (2026-09-28):** *Stack 28. 9. at 08:42* (641 windows) and
  *10:23* (77) are "Interval · HEIC · 10-frame blend" shoots that landed as
  4032×3024 HEIC on the 18 Pro (08:42's capture log: blend 10,
  `captureFlat: true`), and 08:42's 641-photo blend rendered. **Still owed:**
  a run with Capture Flat off.
- **Review photos on a long shoot — jetsam, fixed 2026-09-28 in `c7d56f7`.**
  *08:42* died at ~430 of 641 in Originals ▸ Review photos, three times, with
  no crash report (`JetsamEvent-2026-09-28-100631`: frontmost at 5.57 GB).
  `FramingMeasurement.measureChunk` decoded every photo in one long block on a
  global queue with no autorelease pool, so each still's half-size picture
  (~12–14 MB) lived until the review ended. It was never HEIC's alone: on the
  Mac the unfixed `lapse framing --workers 2` climbed the same on this shoot's
  HEICs (1.86 GB at 100, 8.76 GB at 600) and on JPEGs of the same frames
  (2.33 → 5.03 GB, 100 → 300); a pool per decode holds 0.83–0.85 GB (HEIC) and
  1.27–1.37 GB (JPEG) at any length, with identical offsets. The review now
  logs `framing:` lines (start, every 10 %, end) with the footprint. **Owed:**
  the phone check — a build with the fix, Review on *08:42*, then pull `Logs/`
  (the `framing:` footprint stays flat to the end) and `shoot.py audit
  --device iphone-18 --hours 1` (no new JetsamEvent). The sweep: stabilised
  and plain interval export already drain a pool per still
  (`ImageStacker.accumulateImages`, `stackSequence`,
  `BlendWindowRenderer.render`), so the step after the review is safe. The one
  unpooled per-frame loop over a whole shoot left is raw-only: Clone and
  compress → Compressed DNG (`DNGArchive.convert`, one block per frame on a
  private concurrent queue, `DNGArchiveConverter.swift:415`) — worth a
  footprint bench on a long raw shoot. The white-balance measure
  (`AppModel.measureWhiteBalance`) reads raw metadata only.
- **PicPlace content type.** `.heic` uploads omit `content_type` (nil in
  `PicPlaceSyncRun.contentType`, as Scanner siblings always have). Confirm
  the server takes `image/heic`, then add it.
- **Auto-apply** classes a HEIC shoot as JPEG (standard / flat slots) — right
  for now (it is the same processed picture); a HEIC slot only if Steven
  wants one.
- **Storage headroom** learns one "still" cost for JPEG and HEIC alike;
  HEIC is about half — the estimate runs high after JPEG shoots.
- **Mirrors.** `iOS/capture-format-sheet.portrait.svg` notes the Output
  section (JPEG | DNG) in its desc only — draw the Photo/Interval sheet with
  JPEG | HEIC | DNG; a "· HEIC" pill state on the still-mode capture
  screens is optional (the JPEG drawings stay right).
- **Encoder contention** (flagged in `CameraController.runStillsHEIC`, not
  mitigated): HEIC stills share the hardware HEVC encoder with video
  recording and clip exports.

### Two 18 Pro crash reports from the night of 2026-09-27 — a watchdog kill on the project cards, a navigation assertion

Found by `shoot.py audit --device iphone-18` on 2026-09-28 (Release 0.1.0, iOS 27.0
24A437). Neither is the framing review's jetsam (HEIC capture, above).
- **`LetsLapse-2026-09-27-225950.ips` — watchdog kill (`0x8BADF00D`, FrontBoard).** The
  main thread was in `AppModel.effectiveFrameCount(for:)` under `ProjectCard.body`. It
  builds a `URL(fileURLWithPath:)` for every source file name only to take its last
  component, and each one costs a `getcwd` (an `open`) because the path is relative:
  hundreds per card, per body pass, on a long shoot. The names are `source/frame-00001.heic`
  and the nominations are bare, so the fix is a string last component
  (`($0 as NSString).lastPathComponent`). Look for the same pattern in the other per-name
  filters while there.
- **`LetsLapse-2026-09-27-225154.ips` — SIGABRT: an `NSAssertionHandler` failure in
  `-[UINavigationController setViewControllers:animated:]`**, driven by SwiftUI
  navigation. The report carries no assertion text. It needs its own look: what was
  navigating at 22:51 (that session's console log), and whether the "Steve 18 Pro crash
  investigation" session already has it.

### Clone and compress — design mirrors, and a device run

"Duplicate as DNG archive…" became **Clone and compress…** (2026-09-27, code
first by Steven's call): the project ⋯ menu entry on every platform, now
offered for any stills project (raw or not), and a sheet with a **Format**
picker — Compressed DNG (raw frames only, unchanged), HEIC (where the device
has the encoder), JPEG — sharing the Size picker, with High / Compact quality
for the rendered two. Owed:
- **Mirrors.** No SVG draws the menu item or the sheet; draw
  `project-detail` with the ⋯ menu open and the sheet in its three formats
  (iOS + Mac). Rename the mentions: `design/iOS/INDEX.md` (the project-detail
  rows, ~l.79 and ~l.596), `design/macOS/INDEX.md` (~l.48), and the `<desc>`
  of `iOS/project-detail.interval.preview.portrait.svg`.
- **A device run.** Verified on the Mac only (`LL_DNGARCHIVE=latest
  LL_DNGARCHIVE_FORMAT=heic|jpeg [LL_DNGARCHIVE_MP=6]`): raw → HEIC, HEIC →
  JPEG resized, JPEG → HEIC resized, EXIF/GPS carried. On a phone a 48 MP raw
  renders one frame at a time (memory); time it on the 18 Pro.
- **Partial bakes (Steven, 2026-09-27 — not built, room left).** HEIC and
  JPEG clones now bake the colour grade (*Apply edits*, on by default:
  preset, sliders, keyframed look per frame, declared white; the level and
  the crop stay on the record). The switch is to grow finer choices — *apply
  the colour temperature only*, *apply a low-contrast grade for future
  editing* (Capture Flat's idea after the fact). Each is a new
  `AppModel.CloneBake` case and a renderer in `stillsRenderer(for:bake:)`;
  the sheet's toggle becomes a picker. Also open: whether the baked-clone
  corner cast seen on a lifted-shadows (Matte) spike DNG is in the source or
  the bake — check on a real 18 Pro shoot.
- **Masks are not baked.** Mask adjustment layers travel as overlays and
  apply on top of the baked frame — right for now; a full bake would need
  them flattened too.

### Performance baseline — measure before and after every perf fix

Run `docs/performance-baseline-plan.md` before and after each perf fix, with
`tools/perf_baseline.py --device "<18 Pro|16 Pro>" A|B|C|A-log|C-log` (the
plan's §5 holds the 2026-09-27 rows; the write-up is
`docs/fieldtests/2026-09-27-capture-ux-performance.md`). Taken 2026-09-27:
18 Pro before (3eaad79), 16 Pro before/after (Photo change, then the merged
library-pass and index fixes), Simulator launch + Settings. **Owed:** the
18 Pro's after-run (launch, Settings, photos) on the merged build — its first
launch rebuilds the index once; the design-sync pass for the Photo shot's new
on-screen behaviour beyond the burst component (a single still's press dip and
blink have no static mirror; capture-photo.portrait.svg stands); a look at
`fire → recorded` (camera ≈0.43 s, registration ≈0.25 s — the UI could be
ready at delivery, registration behind it); the Watch push now skipped
without a paired Watch.

### Library export rebuilt every launch: 6 blends not in the index — fixed in code, device check owed

Every launch on the 18 Pro (2026-09-27) logged *library.json lists 1325
captures and 298 blends, the index 1325 and 292 — the export will be
regenerated*, rebuilt the export in 1.2–1.5 s on the persister's serial
queue, and the next launch found the same gap.

**Found (2026-09-27, from the 16 Pro's export and the code):** the six are
the blends of the library's keep-both forks — on the 16 Pro the 13
`derivedFromOriginID` projects hold exactly 6 blends between them (D4DB4D8A:
5, BA68A5A2: 1), and `forkProjectForKeepBoth` carried the origin's blend
records into the fork verbatim, ids included, while the server's version of
the origin came back with the same ids. The index keyed `blends` by `id`
alone with `INSERT OR REPLACE`, so a blend two documents named had one row
that moved to whichever document was written last, and the other's
`DELETE … WHERE project_id` (a purge, a re-pull, a fork's own remove) then
took it away for good. The documents were never wrong; the walk saw every
document current by its date; the export counted every document's entries
(296 distinct ids, no duplicates left on the 16 Pro) and disagreed with the
rows at every launch.

**Changed:** `LibraryIndex` schema 4 — a blend row per document entry
(`PRIMARY KEY (project_id, id)`), `recordCounts()` for the launch check
(rows on both sides, the export's `generatedBlends` being entries),
`projectID(forBlend:)` preferring the live owner; when the counts still
differ the persister runs `reconcileBlends` first — every document's entries
against its rows, the difference logged blend by blend (*N blend(s) in the
documents but not the index: …*), the documents concerned re-indexed — then
regenerates; `lapse index --verify` and `lapse audit --rebuild-index` report
blend entries missing/stale and blends listed by several documents; the fork
re-keys its blends (files, posters, asset records, this device's collection
entries follow). Tests: `LibraryIndexTests` (schema 4 section),
`LibraryIndexRebuildTests.testABlendListedByTwoDocumentsIsNamed`.

**Owed on a device:** the first launch of this build drops the v3 database
and logs *index: rebuilt from the files — … in X s* (one-time, a few seconds
on the phones, ~8 s on the Mac library); the **second** launch must log no
*the export will be regenerated* / *documents will be checked* line. If it
does, the log now names the blends — bring them here. Then
`performance-baseline-plan.md` scenario A for the launch time. The fork's
re-keying is untested on the two-device bench: run a keep-both conflict
(`LL_PICPLACE_RESOLVE=both`) on throwaway projects and check the fork's
blend rows, files under `blends/`, `posters/`, and any collection entry.

### Settings: whole-library passes on the main thread — moved off (2026-09-27), device confirmation owed

Measured 2026-09-27 (plan §5): 13–20 main-thread hangs of 0.5–1.5 s in the
first 14–18 s after opening Settings, every one a whole-library pass decoding
each project's document on main — `disconnectSummary()` from the PicPlace
card's body, `updateTally()` (also after every photo: a 0.5 s hang per shot),
the libraries card, `source(for:)`/`posterURL(for:)`, the free-up estimate
(candidates 0.34–0.49 s + judge 0.55–0.93 s on main). Shipped in code
(`App/LibraryPass.swift`, commit 32f5137 merged): one detached pass supplies
the facts; the tally is coalesced, the disconnect count runs on the press, the
estimate is cached by revision, the check loop, the backfill and the libraries
card read from the pass. **Owed:** confirm on the phones with scenario B (the
hang count must drop from 13–20 to none in the Settings window; the merged
build's 16 Pro run is the first reading) and that the tally/estimate copy
still reads right when it arrives a second later.

### PicPlace: retire the manual originals walk; a queue that keeps going in the background

Settings' *Queue upload for N projects* (2026-09-27) makes an upload job per
project (`queueRemainingOriginalsUploads` → `queueUploadJobs`) instead of
running `runOriginalsQueueManually()` — so nothing presses the manual walk
any more. Left in place on purpose; review for removal once we're sure
nothing else needs it: `runOriginalsQueueManually`, `runOriginalsQueue`'s
`manual:` branches, `originalsQueueManual`, `manualOriginalsWaiting` (still
`@Published`, no view reads it now) and `uploadConditionsChanged`'s
Wi-Fi-back restart of the walk. The automatic queue (`scheduleOriginalsQueue`)
stays.

Also owed, not done in that change:
- **Background.** Jobs now go one at a time (`uploadJobLimit` = 1) and the
  next starts only while the app is in front — only a person's press may ask
  iOS for a continued task, so the first job of a queue gets one and the
  rest do not. A queue left in the background finishes its current project
  and waits for the app to come back. Carrying one continued task across
  the whole queue (or background `URLSession` transfers,
  `picplace-background-uploads-plan.md`) is the fix.
- **Not bench-tested.** Built for Mac and iOS only — no bound-library run
  yet: queue a few throwaway projects on picplace.test (`LL_PICPLACE_UPLOAD_ALL=1`,
  `LL_PICPLACE_TOKENS`), check one runs at a time in Project Syncing, Pause
  one (the next starts), Pause for all sending then Resume (only the oldest
  starts), relaunch mid-queue (it carries on), background mid-queue on a
  phone.
- The drawer's waiting row reads *Upload waiting* with an empty detail line;
  a queued job could say it waits its turn.

### Gallery preview panel — sign off the new order, then redraw its mirrors

`GalleryPreviewPanel` (2026-09-27) takes one section order in both dresses:
Open alone in the pane, Auto rename & tag in the inspector too, PicPlace in
the pane (bound libraries only) and above the management rows, and the
management block (Storage / Here / Rename / Share / Finder / Delete) above
Info + Metadata. Code first: Steven signs off the layout, then the stale
mirrors listed at the top of `design/macOS/INDEX.md` and `design/iOS/INDEX.md`
are redrawn. Not yet seen: the pane's PicPlace card on a *bound* library (the
scratch-root check could only show it hidden). The larger consolidation —
`ProjectDetailView` rebuilding the same content in its own code — is a
separate job.

### LetsLapse Appearance — the fixed-colour token pass (Light / Dark on demand)

Settings ▸ Advanced ▸ Layout ▸ **LetsLapse Appearance** (Light · Dark · Auto,
`layout.appearance`, 2026-09-27) lets a person pin the app to the appearance
the system is *not* in. The adaptive tokens (`LL.screenBackground`,
`LL.cardBackground`, the editor-group colours) follow; the literal ones do
not. `LL.ink` (#1C1C1E) and `LL.controlFill` (#E9E9EB) appear ~89 times across
~30 files (Collections, Scans, Shape-mation, PicPlaceViews, Overlay/*,
AdjustView, ManagePresetsView…) and will read wrong in Dark. Make them
dynamic (`adaptive(light:dark:)`, as `EditorGroup` does) or swap call sites
to semantic colours, then walk the main screens in both appearances on iPhone
and Mac. Also check that no nested `.preferredColorScheme(.dark)` outside a
presentation root (`StandbyOverlay`, `CaptureStandby.swift:92`; the view at
`CaptureView.swift:7095`) fights the root's preference on iOS.

### Connected asset states — one app whatever the device holds; only capabilities change

**Detail:** [connected-asset-states-plan.md](connected-asset-states-plan.md) (Steven's
brief verbatim, the map of today, the model, the UI, decisions, stages) · **Raised:**
2026-09-25 (Steven's brief: a device without the shoot sources gets a crippled
experience — previews can't be browsed, the edit view doesn't behave as on the capture
device) · **Working mode:** code first, mirrors after sign-off · **Status:** mapped;
**stages 1–3 built and verified 2026-09-25, uncommitted** (plan §9: Mac, iPhone
Simulator, and the picplace.test round trip — prompt → *Download and Continue* → the
editor on the tapped panel, on the Mac and on the Simulator as a second device; stage 1
installed as a Release build on the iPhone 16 Pro, iPhone 18 Pro and iPad Air M3. Plan
§10: holdings badges on every tile (now the pill, §12), the *Here* row, the project screen's preview state
and prompts, downloads in the drawer; stage 2 installed on the three devices. Plan §11:
**D1 built** — blends upload on their own (the blends queue, *Upload blends
automatically*, on by default), a still per blend at push, collections that ask for
missing clips — bench-verified A → PicPlace → B. Plan §12: **the holdings pill**,
Steven's Direction B — one pill, *this device | PicPlace* (camera · layers · both |
cloud · green cloud-check when backed up), on the Gallery tiles, the Projects cards, the
filmstrip and the blend rows; the blends queue keeps the tick true; the 11:32 tile that
lost its badge after *Remove originals* fixed — bench-verified moment by moment. Plan §13:
**stage 4's swipe** — neighbours rendered ahead, the first picture waiting for nothing,
the Gallery following once a page rests — measured on the iPhone 16 Pro: DNG pages 530–734
→ 345–357 ms, previews to 289–373 ms, main-thread stalls 140–213 → 17 ms; a video page
still stalls ~220 ms) · **D2
deferred** (Steven's server-side master + per-device renditions) · **Plan §14: the Gallery's PicPlace filters built and bench-verified** (the rest of
Steven's brief, §1b, which never reached the plan until then; the brief's icon set was
set aside by Steven — the pill stays). **Plan §15: stage 5** — background transfers
Stage 1 (continued processing, iOS 26+) built — its first build crashed the iPad at every
launch (2026-09-25: a wildcard handler, refused, then a request anyway), fixed the same day
(uploads plan Stage 1 has the rules); D3 collections
travel built app-side and dormant behind `features["collections"]`
([picplace-collections-ask.md](picplace-collections-ask.md) — the server's half); D4
stills in collections built and Mac-verified (any photo joins as a still, 4 s, a gentle
move) · **Mirrors drawn 2026-09-26** (every file the INDEX notes owed, in the §16 glyph scheme —
what is left is the next entry) · **Owed:** the Projects tab sharing the filter component, Mac tooltips, Steven's
look; the device tests (continued
transfers; the status sweep's time on a thousand projects; the video page); the server
endpoint · **Size:** large (five stages)

The gap in one paragraph: a preview-only project never reaches the editor (the Gallery
sends it to the project screen, a swipe onto one closes the pager, the Mac filmstrip
stalls); nothing is greyed in place because nothing mounts; dimmed controls give no
reason and several are dead ends; presets apply without sources (a pixel edit that
syncs with a poster that cannot follow); there is no just-in-time fetch and no
"blends here" state; a preview's download shows no progress; blends travel only with
the originals; collections don't travel at all. **Stage 1:** `ProjectHoldings` (Kit) +
one capability function; `EditorPreviewPage` (the editor's chrome, greyed, over the
graded preview); previews open everywhere the editor does; the prompt with *Download
and Continue*; progress; presets and Rotate 90° gated; a Photo's stack downloads with
its originals. Fixed on the way: a preview's download showed no progress; a blend row's
Download fetched every blend; the pager graded a poster twice; **the editor's first open
of a never-graded project stamped an edit and synced it** (one per project a swipe
walked). **Open decisions (Steven):** D1 blends upload on their own, D2 preview size
1280 → 2048, D3 collections travel, D4 stills in collections, D5 blend records that move
(plan §5).

### Design mirrors left after the 2026-09-26 connected-asset-states pass

**Raised:** 2026-09-26, drawing the owed mirrors (plan §16 ▸ *Mirrors*) · **Size:** medium (mirrors only,
plus three small code questions for Steven). Each item is marked ⚠️ on its INDEX row.

- **Mac Gallery grid siblings** — `macOS/gallery.timeline`, `.tags`, `.presets`, `.menu`, `.batch`,
  `.batch.autorename`, `.metadata`: no holdings pills on the tiles, no PICPLACE section in the sidebar
  (`macOS/gallery.svg` is the reference; the pills are `components/holdings-pill.*`, the sidebar rows
  `PicPlaceFilter.statusGlyph`).
- **iOS project screens' chrome** — the seven older `iOS/project-detail.*` files draw a *Projects* back label
  (iOS 26 draws a glass disc with no label), no resize handle under the hero, no *Preset* row; `interval`,
  `interval.reviewed`, `video`, `video.filtered` still draw six tabs. `project-detail.interval.preview` was
  redrawn from the 2026-09-25 Simulator screenshot and is the reference.
- **The five-tab bar** every iOS mirror copies (`projects.portrait.svg`) is ~7 pt short: 57 pt pill and a 45 pt
  selected capsule where the Simulator draws ~64 and ~51 (the bottom edge is right).
- **The retired phone preview sheet** — `iOS/gallery.preview.portrait.svg` and `gallery.preview.presets` still
  draw it (retired 2026-09-21); redraw as the editor's ⓘ sheet, or retire the files.
- **Blend rows** `from-codec`, `true-light`, `sliced` owe their inlined pills (and still draw a play glyph).
- **Settings ▸ PicPlace card** — `picplace-account.signed-in.phone.svg` still leaves out the Library row, the
  auto-sync status/problem rows, the free-up-space rows, Check PicPlace now and Disconnect; the iOS Settings
  mirror has no Libraries card (code since 2026-09-17).
- **Small drift** — `macOS/gallery.preview-window.svg`'s card 83.7 pt (macOS makes it 85) and its camera 18 pt
  wide (ink ~15); the item mirrors' date-line "·" ~2.6 pt right; the sidebar's 33 pt row rhythm (34 measured).
- **Open design question (Steven):** the holdings pill covers the type badge where they meet — on a 3-column
  phone grid an *Interval* badge loses 4–19 pt under a 46 / 60 pt pill (both drawn as the code layers them). The
  three code faults the drawing found are the next entry.

### Connected asset states — three small faults found drawing the mirrors

**Raised:** 2026-09-26, drawing the mirrors; Steven the same day: "mark issues 2–4 as to-do" · **Detail:** plan
§16 ▸ *Mirrors* · **Size:** small (three local fixes; no mirror changes — the mirrors already draw the intended
behaviour or don't show the state).

1. **A Photo's picture stack counted as a blend.** The pill leaves a Photo capture's own stack out
   (`holdingsPillState`: `holdings.blends.filter { $0.id != holdings.pictureBlendID }` — "a Photo's stack is its
   picture, not a blend"), but two places count it: the **Here** row (`HoldingsHereRow.line(_:)` in
   `App/GalleryPreviewPanel.swift` uses `holdings.blends.count` / `blendsHere`, so a JPEG-burst photo reads
   *Originals and blends* beside a camera-only pill) and the **Has blends** filter (`ProjectStatus.swift`:
   `row.blendCount > 0`, the index's `blend_count` — so the photo sits under a filter whose glyph is the layers it
   doesn't wear). Exclude the picture blend in both; check the Gallery tile's "N clips" badge
   (`model.blends(for:)`) against the same rule.
2. **The downloading caption drops its panel suffix before the first byte.** `EditorPreviewPage.status`
   (`App/EditorPreviewPage.swift`, the `.downloading` branch): `a ? b : c ? d : e + suffix` — `+` binds tighter
   than `?:`, so *· Light opens when they are here* rides only the "X of Y" caption; *1,16 GB to download* (and
   *Asking PicPlace for the files…*) never say which panel will open. The 2026-09-25 capture showed the suffix at
   zero bytes, so this came in with the "to download" branch. Parenthesise the choice and add the suffix once.
3. **OUTPUT's Share project isn't greyed on a preview.** `outputSection` in `App/GalleryPreviewPanel.swift` greys
   *New clip* in place (`.opacity(model.isAvailable(.newBlend, for:) ? 1 : 0.45)`) but not *Share project*, which
   asks too (`ask(.exportProject, …)` — a `.lapse` needs the originals and blends here). Give it the same
   `.opacity` on `.exportProject`, and check the phone's ⓘ sheet and the project screen's ⋯ *Share project*
   against the rule (greyed in place, still tappable, asks).

### The 18 Pro's 4224×3024 choice on iOS 27 — Photo shot 1080p for a week, then aborted; JPEG runs save nothing

**Detail:** [fieldtests/2026-09-26-18pro-crash-triage.md](fieldtests/2026-09-26-18pro-crash-triage.md) (the
resolution finding, every crash report, the on-device verification table, the offline reason-decoding recipe) ·
**Found:** 2026-09-26 · **Status:** Photo resolution, the Photo abort, the alarms and the per-lens stills (one lens
per shoot) **merged and verified on the 18 Pro and the 16 Pro** (2026-09-27); the list at the end owed

**Photo resolution (the headline):** 351 of the 18 Pro's 371 JPEG projects since 09-18 are 1920×1080 under a menu
that said 4224×3024 — unrecoverable. The menu comes from the telephoto's own formats; the Triple Camera has no
4224×3024, `applyCaptureFormat` returned before logging, and the session stayed on the `.high` 1080p preset. **Photo
abort:** the same silent miss after a pinned run's lens release left `selectedPhotoDimensions` at 4224×3024 on another
format — iOS 27's refusal, read on the device: *"If you specify a maxPhotoDimensions, it must match one of the
supportedMaxPhotoDimensions of the video devices's active format"*. Fixed by the format layer (stills matching,
logged misses, 4224×3024 → 4032×3024 fallback, a format check at every Photo/Interval run) and the request check
(`PhotoRequestPreflight`). Verified: 0.5×/1×/4× Photos 3024×4032, the crash-1 path saves full size, no abort.

**JPEG interval runs on the same format save nothing** — five of five Holy Grail runs pinned to the telephoto at
`4224×3024@25` logged `CVPixelBuffer wrap failed (status -6684)` (not Metal-compatible) and ended with 0 frames, no
error shown. Their frames come from the video data output (32BGRA), not the photo output, so this is its own fix. DNG on `4224×3024@25` is fine (the 4,908-window shoot of 09-23). The Video abort owed below
(*iOS 27 exposure follow-ups* #1) was on `4224x3024@10`.

**Done 2026-09-27 (Steven: "ensure there's no silent fail … raise the alarm"):** merged; the stills menu lists only
what Photo/Interval's camera can deliver (a stored size it cannot shoot is substituted, shown, never saved over);
every still is measured against the chosen size, stills formats are checked before the shot, and each camera
set-up writes `Logs/stills-selftest-<model>.json` — all as `ALARM` log lines (no UI, by decision), read by
`shoot.py audit`; 11 silent `catch {}` in camera configuration now log; the size rules tested in the Kit
(`StillsSizingTests`). Proved on the 18 Pro with `LL_STILLS_FAULT=1080p` (FAIL) and the Release build (PASS) — the
report's *Never silent again* section.

**Done 2026-09-27 afternoon (Steven's three rules: each lens's own capabilities, never lens X's on lens Y, one lens
per shoot even in low light — nothing per model):** stills menus read the stop's own lens and every Photo, Interval
and blend run pins it for the whole shoot; substitutions are never saved over the stored choice in either mode; a
stills format must reach the stop's zoom on its lens. **4224×3024 turned out to be the lenses' ProRes RAW format**
(`btp2`, sensor data: no photo pipeline, zoom ceiling 1.0, no Metal texture, movies only to external storage) — it
explains the refused stills, the blends' `-6684` and the 09-20 Video abort. Sensor-data formats are never offered;
`unsupportedCaptureOutputClasses` is respected; the photo/movie connection is asked before a run's first frame and a
proven refusal is learned per model and OS build (`FormatOutputLedger`). Verified on the 18 Pro and the 16 Pro — the
report's *One lens per shoot* section.

Owed:
1. **Check an iPad on it** (the 16 Pro passed 2026-09-27) — `shoot.py audit --device <alias>` after a Photo per
   stop.
2. ~~**Offer the lenses' 48 MP photos?**~~ **Not now (Steven, 2026-09-27):** variable aperture on the 18 Pro's main
   lens comes first (*iOS 27 exposure follow-ups* #2–#3). For when it returns: each physical lens's 4032×3024 format
   delivers 8064×6048 photos (`supportedMaxPhotoDimensions`; the 18 Pro's telephoto too, the 16 Pro's tele 12 MP only);
   Photo asks for the format's own 12 MP.
3. The request check for the Scanner shot, the DNG fire/bracket paths and the blend-depth probe (connection check
   only — they set no `maxPhotoDimensions`).
4. **The delivered-size check for the other still paths** — the live blends (JPEG and DNG) and the Scanner write
   their own outputs; measure those against the chosen size too.
5. **Photo's per-shot pin costs two input swaps a press** (pin→photo measured 8 ms–1 s, mostly the AE settle; the
   release after). If Photo feels slow, keep Photo's viewfinder on the stop's lens instead of swapping per shot.

### Capture observers registered more than once — every optics and lifecycle line logged ×5

**Found:** 2026-09-26 in the 18 Pro's console logs · **Size:** S

By the morning after a long session every `app didBecomeActive`, `optics: constituent →` and `optics: ramp …` line was
logged five times (on 09-26, twice). `CameraController` adds NotificationCenter block observers (interruption,
did-start/stop running, `didBecomeActiveNotification` → `resumeIfNeeded`) whose tokens are dropped, and each controller
installs its own constituent KVO — so either five controllers were alive or the registration ran five times. Beyond
the noise, `resumeIfNeeded` runs once per copy. Find which (count `CameraController` inits/deinits in the log), keep the
tokens, remove them on teardown.

### Copy pass — where a file is when it is not on this device (Steven, later)

**Raised:** 2026-09-26 · **Size:** small (words), device names medium

- **"Remove originals already on PicPlace" reads as a deletion on PicPlace**
  (Steven, 2026-10-03, about to free his 18 Pro): the Settings row and the
  card's Remove only ever delete *this device's* copies, after the hash
  check that PicPlace holds each file — nothing on PicPlace is touched.
  Reword to say where the files leave from, e.g. *Remove from this device
  the originals that are on PicPlace* / *Free up space — originals already
  on PicPlace*; the card's confirm already says "from this device" in its
  title, the row does not.

Steven is not a fan of *"Only on iPhone so far"*: most people have one iPhone, and
iPhones have names — *Steve 16 Pro*, *Steve 18 Pro*. The words now in place are
**interim** (2026-09-26, the *Victory Bridge Sunset* fix — a blend never uploaded was
offered for download on the 18 Pro):

- Blend row (project detail, Mac preview panel): *On PicPlace · …* / *Not available to
  download · …* / nothing claimed until PicPlace's list is read (`BlendWhereLine`).
- Collection clip picker badges: *ON PICPLACE* / *NOT AVAILABLE* / *NOT HERE*
  (`MissingClipBadge`).
- The builder's prompt (`ClipsPrompt`, `.notUploaded`): *"It's only on {device} so far —
  once uploaded from there, it can come down here"* — `{device}` is PicPlace's
  `alsoOn` name, which is the **model** ("iPhone"): iOS 16+ gives an app the user's
  device name only with Apple's `com.apple.developer.device-information.user-assigned-device-name`
  entitlement (requested from Apple, justified by the feature). Without it, the app
  could let a person name each device in Settings and send that to PicPlace.
  **2026-09-28:** Steven chose the model name ("iPhone 18 Pro") where iOS gives a generic
  one, and the device PicPlace's presence `tier` says holds the originals, not
  `alsoOn.first` — [nearby-originals-plan.md](nearby-originals-plan.md) N5 and §9, stage 0.
- The PicPlace card's first line after an originals upload: *"Synced 2 minutes ago · records and preview ·
  209,9 MB · 55 uploaded"* — the policy label (records and preview) beside the originals just sent. It should say
  what the last run sent (Steven, 2026-09-26).

### Rotate 90° as a project record — originals are never rewritten

**Raised:** 2026-09-24 (Steven, on the free-up sweep's finding: "a rotation should
be a simple metadata update, not a full file (or set of files) rewrite") ·
**Status:** built and bench-verified 2026-09-24, **uncommitted** — what is left is
at the end of this entry · **Size:** large (about 30 files read orientation)

Today `AppModel.rotateProjectMedia` and the Kit's `MediaRotator` write the turn
**into** every source file and blend: the EXIF tag, the DNG IFD0 tag, the
QuickTime transform, or PNG pixels. That causes four problems:

- The originals' bytes change, so a sync re-uploads the whole shoot and
  PicPlace can't treat originals as write-once.
- A failure part way leaves a half-rotated shoot.
- The blends are rewritten too.
- Every raw format except DNG is silently skipped: on an ARW, CR2 or NEF shoot
  the frames don't turn while the saved sizes and the blends do.

**Decision (Steven, 2026-09-24):** there are two rotations, both stored as
records, and no file is touched by either.

1. **Rotate project**: `capture.quarterTurns` (0–3, clockwise) turns the
   project and, as far as the person sees, every asset in it.
2. **Edit ▸ Rotation**: the fine rotation in the grade
   (`PhotoAdjustments.rotationDegrees`), set once or keyframed over time.
   Verified on 2026-09-24 as already a record: `GradeTimeline` keys it, and
   the tail pass levels each frame at its own moment.

The same holds for any imported format — DNG, the other 22 raw types, JPEG,
HEIC, PNG, TIFF, WebP — whether the camera tagged the orientation or baked it
into the pixels.

Every path applies one chain:

1. the file's own orientation
2. the project's quarter turns
3. the fine rotation, keyframed
4. the crop
5. the canvas or reframe
6. the overlays

The rules that go with it:

- **Edit geometry** stays stored against the picture as it is shown — what
  every editor already draws on — and a turn turns the records with the
  picture: the crop (grade and keyframes), every blend's punch-in keys, the
  drawn mask shapes (`overlays.json`) and the shape register
  (`shapes.json`). Those are numbers in small JSON files, never media. (This
  entry first said the opposite — geometry stored before the turn — which
  would have meant un-turning at every editor and renderer; changed while
  building.) Two things that are files or measurements keep the turn they
  were made at instead and are turned at read: a hand-supplied mask image
  (`CustomMask.quarterTurns`) and the framing review
  (`FramingReview.quarterTurns`).
- **Old blends:** a blend records the turn it was rendered at
  (`renderedQuarterTurns`), and one made before a turn shows turned by the
  difference.
- **Exports:** Save to Photos, Share and the Mac's Export hand over a copy
  with the turn written the way its format carries one (`MediaRotator.rotate`
  on a temporary file: the EXIF/DNG/TIFF tag, a movie's track transform, a
  PNG's pixels); the original is never touched.
- **Already-rotated projects** keep their files and start at 0.

**Paths that must honour the turn:**

- the editor and its preview, thumbnails and tiles, the pager
- the player
- interval and video blends, and the tail passes
- time-slice, Collections and Ken Burns, Shape-mation, text overlays
- Save to Photos, Share, `.lapse`, the PicPlace poster
- shape detection and AI analysis

**With it (so originals are write-once for PicPlace):**

- A conversion never overwrites an existing encoding.
- A scan re-correction writes a new file.
- The visible `source/frames.timestamps.rewrite/` temp folder is hidden from
  a sync.
- A conversion or correction writing to its final path mid-sync can't be
  picked up half-written.

**PicPlace:** round 2 of
[picplace-free-up-space-server-asks.md](picplace-free-up-space-server-asks.md).
The server refuses to replace confirmed originals once Steven's devices run
this build, and it applies `quarterTurns` from the manifest to anything it
renders.

**What was built (2026-09-24).** Kit: `QuarterTurns` (the EXIF composition,
sizes, the track transform), `ProjectOrientation` (a file's turns by its path
inside `Projects/<uuid>/` — the project's for `source/`, the difference for
`blends/` and `posters/`, none for anything else; cached per folder, dropped
on every document write and on a library switch), and the funnels that
compose it: `OrientedDecode`'s URL paths, `LossyLinearDNG.rawFilter(for:)`,
`VideoBlender`, `TimeSliceRenderer`, `FramingMeasurement.fullSize`,
`MediaRotator.rotate(at:quarterTurns:)` for copies. App: `rotateProject` (the
record, the swapped size, the geometry above), `TurnedMedia` (players and
frame grabs through a composition whose track carries the turned transform;
`shareableCopy`; `TurnedShareFile` for the three project Share buttons),
`MacVideoJobRunner`, `CollectionExporter`, `VideoGrader.bakedCopy`, the
thumbnail, grader, preset-tile, sky-mask and PicPlace-poster cache keys
(`ProjectOrientation.keySuffix`), `refreshVideoMetadata` (turns the size it
probes), the DNG archive clone (`quarterTurns = nil` — its pixels carry it),
`LL_ROTATE=latest|<uuid>[:<turns>]`. Tests: `QuarterTurnsTests`,
`ProjectOrientationTests`, `TurnedProjectDecodeTests` (a PNG, a DNG and a MOV
inside a turned project decode turned and hash the same; a video blend's
output carries the turn), `ShapeRegisterTurnTests`, `FramingLockTurnTests`,
two `MediaRotatorTests` for copies.

**Bench (Mac, scratch library, 2026-09-24):** an interval shoot of three
asymmetric JPEGs and a registered MOV. After `LL_ROTATE` only `project.json`
changed (every JPEG, MOV, sidecar, `assets.ndjson` and `metadata.json`
hashed identical); the Gallery tile, the editor and the player show the turn;
a stills blend rendered at the turn has it in its pixels, a video blend (the
Mac's external runner) in its track transform; after a second turn the first
blend shows turned by the difference and its file is untouched; the PicPlace
dry run's manifest (`project.json`) carries `quarterTurns` and
`renderedQuarterTurns`, and `poster.jpg` is rendered turned.

**Still owed:**

1. **Steven's call — text layers** stay where they are on the frame, upright,
   through a turn (a landscape title does not become a vertical one). The
   alternative is to follow the scene and reflow.
2. **Collections** — a member clip's crops and Ken Burns framings are unit
   rectangles of the clip as shown; when its project turns after it joined a
   collection they are not turned (the old file-rewriting Rotate had the same
   gap). The render itself shows the clip turned (`CollectionExporter`), and
   the kept render's recipe carries the turn.
3. **Shape-mation records** hold member shapes from many projects; a member
   project turned later is not re-snapshotted.
4. **Not exercised on a device:** Save to Photos (one frame, the originals
   row, a source clip) and the Share sheet with a turned project — the copy
   is `TurnedMedia.shareableCopy` → `MediaRotator.rotate`, unit-tested, but
   no photo has reached Photos from a turned project yet. A raw other than
   DNG carries the turn only where its IFD0 tag can be overwritten in place;
   CR3, RAF, ORF and RW2 go as captured.
5. The info panel's *Size* is the file's stored size (`600 × 400` for a turned
   landscape) — as it always was for a portrait-tagged photo.
6. The write-once companions listed above (conversions, scan re-corrections,
   the `.rewrite` folder).
7. No SVG mirror applies — no control, copy or layout changed.

---

### Gallery → editor on iOS: the pager, top-anchored picture, clear preview — what is owed

**Raised:** 2026-09-21 · **Code built and simulator-verified the same day, UNCOMMITTED** ·
**Size:** what is left is sign-off, mirrors and three decisions. Seams:
`App/EditorPager.swift` (new: `EditorPagerRequest`, `EditorPager`, the posters, the ⓘ sheet, `LL_PAGE`),
`App/PlayerLayerView.swift` (new: the touch video surface), `App/EditorLaunch.swift` (`EditorPagingContext`,
`EditorPagingState` + key), `App/PhotoDetailZoom.swift` (`PhotoZoomGeometry.Anchor`), `PhotoViewerView` /
`VideoEditorView` (`phoneEditorBody`, `showsPhoneChrome`, `pictureTapped`, `clearPreviewBody`, `infoButton`,
`allowsPaging`, the paging preference), `GalleryView` (`pagerRequest`, `openPager`, the doors), `GalleryGridContent`
(`tapOpens`, `onDetails`), `CaptureView` (`openRecent`, the overlay in `body`).

Steven's brief (2026-09-21): getting to the Edit screen on iOS was too hard, the controls covered the picture (the
scrubber above all), and the editor needed a photo app's manners. Decisions taken in the same conversation: ⓘ in the
editor's top row for the project's panel; the camera's tile opens the editor over the camera and Back is a true back;
the swipe walks the list the person came from and Back lands on the project the swipe ended on; the Projects tab is
left alone (to be retired); the iPad gets swiping but no filmstrip; swipe down leaves clear preview; no keyboard, no
haptics, the Mac untouched.

What the code does now — see the 2026-09-21 entry in `docs/design/iOS/INDEX.md` for the full account: a tap on a
Gallery tile opens the editor as one page of a swipe through the grid's current result set (posters for the
neighbours, one editor at a time, the old one leaving through `finishExit` with no preset offer); the phone editor
fits the picture into the room above the foot, pressed against the chrome row, hides the chrome while a panel has the
foot, and a tap on the picture opens clear preview; the touch video editor draws a bare `AVPlayerLayer`.

**Owed / open:**

- **Steven's look on a device** — every check so far is on simulators (iPhone 16 Pro / iOS 18.6, "LetsLapse Fresh"
  / iOS 27, iPad Pro 11-inch). The interactive swipe's feel (thresholds: 30 % of the width or a 240 pt/s fling;
  rubber-band at the ends) and the page-turn's hand-over (poster → picture) are the things to feel.
- **Rule A vs rule B** for a tall picture while a panel is open: A (built — fit into the room above the panel, so it
  shrinks and grows as panels open and close) vs B (one size, the panel floats over its foot). One-liner in
  `phoneEditorBody` (`room.bottom`). Crop keeps its own seat either way.
- **Design mirrors** after sign-off: the whole `iOS/project-photo.viewer.*.portrait.svg` family (chrome row with ⓘ,
  the picture pressed to it, the hidden chrome while a panel is open, a new clear-preview state), a video editor phone
  screen (never drawn), `iOS/gallery.preview.portrait.svg` → the ⓘ sheet, and the iPadOS landscape family's chrome.
  `LL_ITEM=latest`, `LL_CLEAR=1`, `LL_PAGE=next@1` and the usual `LL_SECTIONS` stage them.
- **Video pinch-to-zoom** — none today (the movie has no zoom state; the photo editor's is `PhotoZoom`). Steven asked
  for pinch on "a project"; the still editors have it, the movie does not.
- **Clear preview's seat** — the picture stays on the layout's anchor (top on the phone, centred on the rail): no
  jump when the chrome goes, at the cost of a landscape frame sitting high on a phone. Photos centres. A design call.
- **iPad portrait with the pane up** overflows the width (sidebar 200 + grid + pane 330 > 834; the three columns are
  centred and both sides are clipped) — pre-existing, seen while verifying; the sidebar should collapse or the pane
  should be a sheet at that width.
- **The camera overlay hosts the pager inside the capture screen's hierarchy**, so a sheet from the ⓘ sheet (Share
  project) presents from the camera's cover; fine on the simulator, worth one look on a device. The tile stays
  tappable mid-run as before (it used to stop the camera and leave; now the editor opens over a running shoot).
- **`GalleryPreviewPanel`'s `.pane` dress on the phone** is unreachable now (only the iPad's regular width shows the
  pane); the Edit / Text / Shapes cover fallback in the panel and in `GalleryGridContent` is dead code on the Gallery's
  paths and kept only because `ProjectDetailView`'s hero still opens a plain cover.
- **The Projects tab** still opens the project screen and its hero Edit a plain cover (no paging, no ⓘ) — by decision,
  pending its retirement.

---

### iOS 27 exposure follow-ups — the video segment's lost connection, aperture priority, an f-stop control

**Raised:** 2026-09-21 · **Size:** S + M + M · **Status:** owed; the crash they came from is fixed (`docs/fieldtests/2026-09-21-ios27-virtual-device-custom-exposure.md`)

Three jobs left over from the iPhone 18 Pro / iOS 27 crash pull, in the order
they matter:

1. ~~**A Video ramp take can abort in `startNextSegment`.**~~ **Done 2026-09-27.**
   Reproduced on the 18 Pro: the exception is *"Capturing ProRes Raw codec is
   supported only on external storage device"* (the report symbolicates the
   throw as `-[AVCaptureOutput liveConnections]`) — `4224x3024` is the lenses'
   ProRes RAW format, offered to Video whenever stabilization is off. Sensor-data
   formats are never offered now, and a segment whose movie connection is dark
   is refused rather than started (`refuseDarkSegment`). See the 18 Pro entry
   above and `fieldtests/2026-09-26-18pro-crash-triage.md`.
   **Priority (Steven, 2026-09-27):** variable-aperture support for the 18 Pro's
   main lens — #2 and #3 below — is the next capability he wants for the new
   hardware, ahead of 48 MP photos; not scheduled yet.
2. **Aperture priority for AE-driven modes on a variable-aperture lens.** The
   18 Pro main camera's iris is under AE in Basic interval, Video and the
   preview — a mid-run iris move is a depth-of-field and brightness step a
   timelapse will show. iOS 27's priority modes take an aperture with
   `AVCaptureDevice.autoExposureDuration` / `.autoISO` and are accepted on
   virtual devices too (the probe's `aperturePriority` answer). Holding f/1.8
   there means every hand-back to continuous AE (run end, exposure unlock,
   format changes, bias writes) becomes an aperture-priority write instead of
   `.continuousAutoExposure`, and the readout's exposure-mode logic learns
   `.custom`-with-auto. Decision 2026-09-21: not now — custom writes only.
3. **An f-stop control.** Design first (`docs/design/README.md`): where a
   variable aperture is offered in Photo's M and the ramp's dials, its detents
   from `Format.recommendedLensApertureStops`, what the EV readout shows, and
   what a fixed lens shows instead. `CaptureAperturePolicy` is the one place
   the locked value lives today.

### Shape-mation — the developer brief: inventory, photo collections, tween framing, synthetic corpus

**Raised:** 2026-09-19 · **Size:** XL (fourteen work packages) · **Status:** WP0 / WP1 / WP2 committed 66e201c, first sweeps in `docs/shapemation/alignment-report.md`; WP0b committed 6e64237 (Kit reader/writer, lock, tests; chip + mirrors + hook owed, see the entry below); 2026-09-19 evening: the corpus is Steven's scene kit `docs/design/kit` (since 2026-09-30 the letslapse-generator repository, `docs/design/generator.md`) (b46fc48 — the first agent missed it and drew its own tram; `tools/shapesynth/parts/` + `compose.py` deleted, `kit.py` reads the kit), WP4 built (`stage --project` · `pack` · `render`, `ShapemationStaging` + `StandaloneProject`), 60 kit scenes + a σ_centre 0.05 twin staged, scored (σ = 0 all zeros, dropped 0) and rendered, 12 packages imported and built in the app — the addendum atop `alignment-report.md`; uncommitted; WP0c / WP3 next

Steven's brief (`docs/shapemation/brief.md`, verbatim) turns the spike into a
durable feature: a library-level **shape inventory** of vector outlines with
pose (scale, tilt, yaw), **stills in Collections** as the re-renderable asset,
an **output rectangle keyframed** on the first and last frame with every frame
tweened and **scrubbable**, **crop feasibility** from the shape's per-side
margins, a **3×3 composition** class, per-image duration and a **sort by
alignment**, all proven first on a **synthetic scene corpus** with ground-truth
and dialably perturbed shapes (the break point is a deliverable), rasterised
into `.lapse` projects that come through the normal import door. Build order
by the brief's §9: alignment + scoring first, tween + feasibility second.

The map of the brief against the code is `docs/shapemation/gap-map.md`: 55
requirement rows (EXISTS / PARTIAL / MISSING with the seam to build on), the
contradictions with the shipped code and with decisions already recorded here,
a fourteen-package build sequence and the open questions with defaults. The
findings that reorder the work, all verified by hand:

- **An outline cannot be a new `Kind` in `shapes[]`.** `DetectedShape` decodes
  `kind` strictly, `ShapeRegister.load` collapses any error to nil, and both
  writers (Find shapes, the Masks tab) then mint a register over
  `existing?.keptShapes ?? []` — an installed build meeting a newer register
  strips the hand shapes, and `shapes.json` travels byte-for-byte on PicPlace,
  `.lapse` and device transfer, so the loss syncs back. A forward-tolerant
  register (per-element decode, foreign entries retained, a `version` gate the
  writers honour) ships as its own release before any outline is written, and
  the outline goes under a separate top-level key.
- **The perspective placement is unbounded.** `Homography.apply` has no `w ≤ 0`
  guard and `ShapemationPlan.make` maps the whole frame's corners through it;
  measured stack canvases on real registers reach 500 000 px a side, and the
  renderer has no size guard before `AVAssetWriter` — Create on such a set is
  an error, not a clip. Bound the footprint and cap Native before §4 lands.
- **`ShapeDetector.bbox` mixes units** (width-fraction axes applied as a y
  offset) and is the sole IoU primitive behind fifteen tuned thresholds —
  fixing it is a measured detector-version bump with a benchmark re-run, not
  hygiene. The new margins/feasibility work gets its own correct `bounds(in:)`
  and leaves `bbox` alone until that run is wanted.
- **Frames accumulate.** The renderer feeds each written frame back as the
  next photo's table, so "each frame gets its own crop" and a scrub cannot
  share that path; photo collections render one photo per frame through a
  single-photo evaluator (the Ken Burns / Reframe shape) and a Shape-mation
  enters a collection as its baked clip.
- Already shipped and only needing a nod: size sorts, the global ramp, the
  output-rectangle-first builder order and per-item duration (recorded under
  the 2026-09-11 sign-off above), quads placed by full homography (the brief's
  "no perspective" is already crossed for rectangles).

**Built 2026-09-19 (Steven's call: WP0 → WP1 → WP2 first; Swift
`lapse shapemation` + Python scenes; Collections gain still members):**
WP0 — `DetectedShape.bounds(in:)` / `margins(in:)`, `bounds(of:)` retired,
`ShapemationSort.captureOrder` ("Capture order"; the legacy "newestFirst"
still decodes — the Shape-mation index is `try?`-decoded as a whole and
would have emptied) with the builder on the Kit's rule; WP1 —
`tools/shapesynth/` (the kit's compositions → `rsvg-convert` → JPEG, truth + three-dial
perturbation, sweeps with the σ = 0 and orientation-6 acceptances, 915
self-checks since the kit); WP2 — `lapse shapemation stage | plan | score` over
`Kit/Shapes/ShapemationScore.swift` (`SceneManifest`, the one code path
through the factories and `ShapemationPlan.make`), 6 tests; WP4 —
`stage --project | pack | render` (`ShapemationStaging`, `StandaloneProject`,
`ShapemationStageTests`), the corpus in the app's builder. The contract is
`docs/shapemation/synthetic-corpus.md`; the first run's numbers and their
reading are `docs/shapemation/alignment-report.md` — σ = 0 places every
scene at float noise, each dial lands 1 : 1 in its own residual, nothing is
ever dropped, and the 2 % break-point rule only sees the centre axis, so
the per-axis drawing tolerances still need a viewing over rendered σ sets.
Mixed scenes (2026-09-19, later): 40 `mixed.random` recipes appended to the kit, two 100-photo pools
(`--pool`, `select --where`) planned, scored and rendered — `docs/shapemation/mixed-scenes-report.md`: face pinned, but the angle strobes, the crop intersection collapses (128 × 226 px, never nil) and the smallest face stamps the near photos; WP2/3 score counters, WP4b scale rule, WP6/WP7 acceptance corpora and WP10 d's viewpoint field named there.
**Output frame (brief §4 + §5, 2026-09-19 night, code first — `docs/shapemation/output-frame.md`):** Kit `ShapemationFraming` + `ShapemationMode.frame` + `ShapemationFrameEvaluator` + the scorer's flagged tally (10 tests); the builder's §6 — Mode's third card, the `.frame` Output step (aspect · size · Face size/place start and end · Ease · the scrub through the evaluator with verdict badges · the flagged line), `ShapemationStore.Record.framing`, hook `LL_SHAPEMATION=frame` (the builder on its Output step in `.frame` over every project of the first family with shapes; on the Mac the sheet's initial-path push is now keyed on the routes and retried — the first task saw no routes, for every route, so `build|find|list` never landed there before either). Verified on the Mac over the 12 city.clear.approach projects: 300 frames at 1920×1080, the record carries the framing. The CLI's `--frame/--face/--face-end/--ease/--upscale-cap` (§5) and the §7 corpus acceptance landed in the same unit (`docs/shapemation/output-frame-report.md`; §7's "nothing flagged" corrected to the end key that follows the subject). OWED: the SVG mirrors (`shapemation.builder.mode`, new `shapemation.builder.output.frame`) after sign-off — ⚠️ rows in both INDEX files; the FlowChips row wraps the six aspect chips 5 + 1; the Mac sheet's SHAPE REGISTER card reads "No project has been analysed yet" at launch on a scratch root while the builder finds the registers (a count race predating this work).
**Apply filters (2026-09-20, code first — Steven, after the tram library: "picking tag Tram and shape Rectangle in the Gallery gives me a clear view, 82 projects; that is what Create shape slideshow needs first"):** the builder's first step is now *Apply filters* — the Gallery sidebar's Tags rows (dot · label · count, narrowing with the lit tags and the words exactly as `AppModel.tagChips(for:)` does, through the new `AppModel.tagCounts(_:)`) over a search field ("Search titles and tags"), a live "N photo projects" line, Next · shape; optional, the whole library with nothing lit. The query is the Gallery's own `ProjectListQuery.indexQuery` over `[.photo, .interval]` (`ShapemationBuilder.projectQuery`); every later step reads the filtered registers, the shape step's heading carries the trail "Tram · 82 photos", `ShapemationStore.Record.filterTags` / `filterText` prefix the list's subtitle. Hooks: `LL_SHAPEMATION=build` lands on the filters, `LL_SHAPEMATION=family` one step on, `LL_CHIPS=tag,tag` / `LL_QUERY=<words>` pre-fill the step as they do the lists. Verified on the Mac Debug build over a tagged copy of the kit root (Tram: 12 → 6, Urban's count 6 → 3, the render's record carries `["tram"]`). OWED: the SVG mirror `shapemation.builder.filters.portrait.svg` and the family/projects rows' ⚠️ (iOS INDEX).

**Development paused 2026-09-20 pending the interaction prototype — `docs/shapemation/prototype-brief.md`** (Steven: the work so far fell short of the original brief's richer set; an interaction / interactive-prototype designer builds a disposable HTML/JS prototype over `docs/design/kit/compositions` (now letslapse-generator's `kit/compositions`) to settle the user interactions and expected outputs — above all §6's composition: keep left-anchored, keep right, transition left → middle → right — which Steven signs off before a developer agent implements it; the mirrors are brought to a consistent state first, macOS in particular).

**Prototype reviewed 2026-09-20 evening — `docs/shapemation/prototype-review.md`:** the Claude Design hand-off (least-crop Sequence board, `model.js`, filed under `docs/shapemation/prototype/`) accepted in concept; its model run unchanged over the 83 real trams (contact sheets in `docs/shapemation/prototype-review/`); the open decisions restated as rules for ANY subject (review §6 — door frame, archway, building, plate, manhole; the trams are one data point).

**Built 2026-09-20 night, code first (Steven: "get this implemented, code first… following implementation we'll mirror the SVG designs"):** Kit `Shapes/ShapemationLeastCrop.swift` (bounded share, Tolerance strict/normal/loose/none with the let-go, tolerant `Settings`, path/keys/rejects/floor, `board`; 12 tests reproduce the brief's bad-apple table), `ShapemationMode.leastCrop` + plan placements from the windows, `ShapemationTiming.overrides`, `ShapemationSort.alignment` + the bounded `share`; `lapse shapemation plan|render --mode least --frame 4:5 --long 1920 [--tolerance --window --ends --passes --let-go]`; the app's `ShapemationBoardView` (Mac 900 × 720 two-column, phone stacked), Mode = four tabs + looping preview, Projects crop badges, Output = summary + scrub + pinned Create, records keep `leastCrop` + `members` (shape snapshots), the list's Re-render (members locked); hooks `LL_SHAPEMATION=projects|mode|board|rerender[:<uuid>]`, `LL_BOARD=charts|cog|fixed`. Verified on the tram clone: Mac board 62 members · 21 rejected · jump 1.72 (= the CLI), a 62-photo 1440×1920 clip in 10 s that plays as one approach, Re-render locks 83 of 83 members; iPhone 16 Pro simulator: the stacked board at 393 pt. **OWED:** the SVG mirrors (⚠️ rows in both INDEX files: builder.mode, .projects, .output.frame, .done, list, and the new Sequence board ×5 states on the Mac, ×1 on the phone); Steven's answers to review §6 (the defaults are the review's proposals: Source rect, normal tolerance, fixpoint with the floor, let-go ½); the same-angle tie-break (no pose field yet); "Adjust on the board" pops two steps (unverified by hand); the Timing card's overrides line only shows with an override; a stale `Projects/.lock` from a killed driver run opens the next run read-only (renders still write).

**Round two, 2026-09-21 morning (Steven's five notes on the first build, code first — 'get this in code, then we can work on the SVG mirrors'):** Apply filters redrawn to the prototype and `components/tag-suggestions`: the tags as wrapping chips (`ShapemationFlowLayout`) sorted by volume, the applied ones in accent above with their count and an ✕ plus Clear tags, 'n of N' once the set is narrowed (`AppModel.tagCounts` over the whole library for the N); the ASPECT filter (All · Landscape · Portrait · Square with the orientation counts) and the 3×3 POSITION filter (column buttons and cells, each counting the photos whose largest shape's centre lies there — `ProjectShapes.centreCell`, applied in memory over the registers: `ShapemationBuilder.admits`, `shortlistCount`); the count line and a contact sheet of the survivors (shape box, cover-fit window into the set's own aspect). The Projects step's Sort menu became `ShapemationSortMenu` and sits on the Sequence board beside the option seat too, re-sorting in place. On the Mac the strip is `MacHorizontalScroller` (an `NSScrollView` with a legacy horizontal scroller always shown; a mouse wheel over it scrolls sideways — SwiftUI's horizontal ScrollView hid its bar and ignored the wheel). The finished Output step has a bottom bar: Render again · Done (Done closes the sheet through the home view's dismiss; the card says it is saved to Shape-mations). Verified: Mac filters/board/done captures on the tram clone, the Done press closes the sheet (only the main window remains), a fresh render in 8 s; iPhone 16 Pro simulator: the filters step stacked at 393 pt. Steven: 'I want to come back to sorting' on the Projects picker — parked. **Mirrored 2026-09-21 (Steven: 'Now mirror the SVG designs for the board and filters'):** eleven files — macOS `shapemation.builder.filters.svg` (redrawn) and `shapemation.builder.board[.charts|.cog|.fixed|.locked].svg` (a 960×800 window on a `0 0 1000 890` canvas, the 900×720 sheet centred), iOS `shapemation.builder.filters[.position].portrait.svg` and `shapemation.builder.board[.source|.charts].portrait.svg` — geometry from an accessibility dump with frames on the Mac (a scratch build of the skill's `ax.swift` that prints every element's frame; the shipped `dump` prints none) and simulator swipes on the phone; both INDEX rows ✅. Two faults found while mirroring and fixed: the Mac's members-locked pill was a sheet toolbar item that never draws and left a 61 pt empty bar under the board (the pill sits in the header on macOS now), and `ShapemationBoardTileImage` centred an oversized footprint in the tile, so Fixed shape previewed a photo's bottom corner (the frame is aligned topLeading). `LL_BOARD=fixed` only scrolls to the fixed card — the seat is pressed by AX. Still owed from round one: the Mode (four tabs), Projects badges, Output (least crop / frame) and done-bar mirrors, the list's Re-render row.

Next (after the prototype is signed off): WP0c, WP3 (sort by alignment against `sequence.approach`). No design question until WP3's Sort row. Every UI package (WP3-UI, WP8, WP9, WP10) asks "design files
first, app code first, or something else" and owes its mirrors.

### Shape-mation WP0b — the register lock's chip, mirrors, hook and store check

**Raised:** 2026-09-19 · **Size:** S+S+S+S · **Status:** owed after WP0b (Kit and model shipped 2026-09-19)

WP0b made every build that carries it read past what it does not understand
in `shapes.json` and refuse to write a register newer than it can fully read
(`ShapeRegister.read` → `ReadOutcome`, `save` probes the disk at the write
and throws `WriteRefused`; `App/Shapemation/ShapeRegisterLock.swift`). What
it left for later, by Steven's decision (Kit and model first):

1. **The explanatory chip — design-first.** `OverlayMasksPanel.shapesCard`
   has the slot marked above `findRow` and binds `shapeLock`; the copy is
   `ShapeRegisterLock.message` ("Shapes written by a newer LetsLapse" /
   "Shapes couldn't be read"). Until it exists, ＋ Shape and the card's Find
   button are only disabled with that text as their help, and a save refused
   mid-session shows a toast (verified 2026-09-19 on the scratch library:
   Find → Add all with the file swapped to version 2 underneath — bytes
   unchanged, lock line logged, both controls greyed; the find's result rows
   still read "Added" afterwards, which the chip pass should clear). Ask
   design-first vs app-first as the README says.
2. **The four mirrors.** `docs/design/macOS/photo-viewer.masks.svg` and
   `photo-viewer.masks.shape.svg` (＋ Shape and Find greyed, the chip),
   `docs/design/iOS/shapemation.find.portrait.svg` and `find.done` (the row
   states "newer LetsLapse" / "unreadable", the inventory line's "· N
   locked", the summary's "N register(s) left as it was/they were …" line).
   Both INDEX.md rows carry the ⚠️ owed note.
3. **A launch hook that stages a locked register.** Nothing today writes a
   version-2 `shapes.json` on a scratch library; the verify pass hand-wrote
   one. An `LL_SEED` variant or `LL_SHAPELOCK=toonew|unreadable` that stamps
   the seeded project's register would make the chip photographable and the
   sha256 before/after check repeatable.
4. **The Gallery's SHAPES rows on a locked project.** `ShapeSummaryIndex`
   drops a `.tooNew` / `.unreadable` register (`refreshShapeSummaries`
   `continue`s), so the project lists under "No Shapes", whose caption
   promises a shape can be drawn on it. Carry the lock into `ShapeSummary`
   (or a `locked` flag beside the counts) so the rows can leave it out or
   say why. The index itself no longer stamps a locked register, so its
   zeros are re-counted the day the build catches up.
5. **`ShapemationStore`'s foreign-record carry** (`foreignRecords`,
   `indexUnreadable`) is tested by compile only — no fixture, and no
   runtime check against an index a newer build wrote. With
   `indexUnreadable` set, `add` keeps the record in memory and `persist`
   refuses with a log line, so a rendered Shape-mation's mp4 and poster
   exist with no row after the next launch; surface it (a Bool from `add`,
   or a sidecar the next readable load folds in).

### Auto apply — the SVG mirrors, after sign-off

**Raised:** 2026-09-19. The feature — a preset or LUT assigned to new shoots
per capture context, from its screen under Manage presets, with a preset
chip on the capture screen — is built app-code-first per Steven; the model,
the file, the screens and the hooks are in `docs/presets-auto-apply.md`.
**Owed once the simulator screenshots are signed off**, in the same unit of
work: `iOS/manage-presets.preset.portrait.svg` and `.lut.` gain the AUTO
APPLY section; new `manage-presets.preset.autoapply.portrait.svg` (rows set),
`manage-presets.preset.autoapply-conflict.portrait.svg` (the dialog),
`capture-photo.autopreset.portrait.svg` and `.landscape.svg` (the chip beside
/ under the headroom chip); INDEX rows in `iOS/INDEX.md` (:412–413 updated,
four new) and a note in `macOS/INDEX.md`. Not done while a mirror is stale.
Not included unless asked: an "Auto" caption on the list rows, a tap on the
chip, syncing the rules through PicPlace, a remote `setAutoApply` command.

### Un-vendor mlx-swift-lm — return the AI engine's LM library to a normal package pin

**Raised:** 2026-09-18 (the first checkout on a second Mac: Xcode reported every
package product missing, `LetsLapseKit` included, because the app project links
`MLXVLM`/`MLXLMCommon` from `tools/mlx-vlm-spike/vendor/mlx-swift-lm`, which was
gitignored) · **Done so far:** the patched 3.31.4 tree is committed (2026-09-18),
so a checkout builds with no extra step; `vendor/refresh.sh` regenerates it ·
**Size:** small · owner: `LetsLapse.xcodeproj`, `tools/mlx-vlm-spike/Package.swift`,
`tools/mlx-vlm-spike/vendor/`

Four megabytes of someone else's source in the tree is a stopgap, not a home.
Two exits, either is fine:

- **Fork, pinned by revision.** Push the same two patches (`vendor/pr384.diff`'s
  `Gemma4.swift` hunks, then `vendor/multi-image-fix.diff`) onto a branch of a
  fork of `ml-explore/mlx-swift-lm` and reference it from the app project and
  the spike's `Package.swift` as a remote package at that revision. No
  toolchain change, no vendored source, and `Package.resolved` records the
  exact commit. The quicker exit; can happen any day.
- **Upstream release.** Pin the first tagged mlx-swift-lm release that
  includes #384. That needs mlx-swift 0.31.5+, i.e. a Swift 6.3 toolchain on
  *every* Mac that builds the app — check `swift --version` on the new Mac: if
  its Xcode is past 26.1.1 it may already be there, and then the old Mac must
  move too or lose the build. Check whether the release still has the
  multi-image bug; if so, upstream `multi-image-fix.diff` or keep the fork.

Done when: the `XCLocalSwiftPackageReference` for the vendor path is gone from
the project, `vendor/mlx-swift-lm/` and `refresh.sh` are deleted, the pins are
in `Package.resolved`, and a fresh clone builds. Update `docs/building.md`
("Why the project looks like this") and `CLAUDE.md`'s layout bullet.

### Newcomer builds — one place for the team and the bundle identifiers

**Raised:** 2026-09-18 (Steven: a curious non-developer with GitHub Desktop
should be able to build for Mac, iPhone or iPad without a bag of madness) ·
**Size:** small, but it is project-file surgery that needs a build on each
platform to verify — not done blind in the 2026-09-18 commit · owner:
`LetsLapse.xcodeproj`, `App/LetsLapse-Simulator.entitlements`,
`docs/building.md`

Today anyone not on team `S546K64836` changes five things by hand — the team on
two targets, two bundle identifiers, and the Watch target's companion
identifier (`INFOPLIST_KEY_WKCompanionAppBundleIdentifier`); `docs/building.md`
step 4 walks them through it. The job: one project-level `LL_BUNDLE_ID_BASE`
(`com.regularsteven.letslapse`) with `PRODUCT_BUNDLE_IDENTIFIER =
$(LL_BUNDLE_ID_BASE)` on the app, `$(LL_BUNDLE_ID_BASE).watchkitapp` and
`INFOPLIST_KEY_WKCompanionAppBundleIdentifier = $(LL_BUNDLE_ID_BASE)` on the
Watch, `DEVELOPMENT_TEAM` at project level, all overridable from a gitignored
`Local.xcconfig` pulled in with `#include? "Local.xcconfig"` from a committed
base xcconfig — so a newcomer edits two lines in one file and never opens the
project settings. The Simulator entitlements hardcode
`S546K64836.com.regularsteven.letslapse`; try `$(AppIdentifierPrefix)$(CFBundleIdentifier)`
and confirm the ad-hoc Simulator signing still substitutes it (the PicPlace
sign-in must still store its tokens — 2026-09-15's `-34018`). Steven's own
tooling (`testflight.sh`, `driver.py`, `sim-fresh.sh`, `devices.json`) keeps
the real identifiers; it is not for newcomers.

Done when `docs/building.md` step 4 reads "edit `Local.xcconfig`", and a
free-Apple-ID build runs on an iPhone, an iPad, the Simulator and the Mac.

### Remote listener dies on return from the background and never re-advertises

**Raised:** 2026-09-18 (seen three times in one evening's console log while
benching the Photo zoom punch-in: 21:42:19, 21:55:30, 22:08:44) · **Size:**
small · owner: `Shared/CaptureRemoteListener.swift`

Each time the app came back from the background (`InterruptionEnded`,
`DidStartRunning`), the listener logged `remote-listener failed: -65569:
DefunctConnection`, went to `.failed` and stayed there: nothing restarts it,
so the camera stops advertising and `tools/remote_probe` (or the Mac remote)
finds nothing until the capture screen is torn down and rebuilt — which also
mints a new pairing code. Expected: a `.failed` from a defunct connection is a
restart cue, not a terminal state; the listener should come back on the same
code when the session resumes (`resume(interruptionEnded)` is the natural
place to check). Repro: open the capture screen, lock the phone or start a
screen recording from Control Center, come back, browse with `remote_probe`.

### PicPlace transfer speed — one upload at a time, faster first pulls, two small faults

**Raised:** 2026-09-25 (Steven, three devices syncing at once: the 18 Pro
"each image can take 30 seconds", the iPad pulling 972 projects at ~0.8 s
each) · **Status:** measured, parked by Steven ("fine for now") · **Size:**
small each

**What the logs showed (06:27–06:51):** no retries, no refusals. The home
upload line tops out at ~5.5 MB/s (each phone alone: the 18 Pro 5.35 MB/s
on 2026-09-24, the 16 Pro 5.6 MB/s that night); three upload jobs shared it
— the 16 Pro's (547 files, 5.83 GB) and TWO on the 18 Pro started 19 s
apart (261 files 5.26 GB, 114 files 2.22 GB) — so 12 PUTs in flight, and
the 18 Pro's ~20 MB files took 30–45 s each. The iPad's first pull is held
by its own request budget (255/min, "pacing"): four paced requests per
project — the detail GET, one `assets/urls` POST for the records bundle,
another for the poster, the presence POST — so ~64 projects a minute.

1. **One upload job at a time per device** (the rest *Queued*): the total
   is the line's, but each project lands on PicPlace — safe — sooner.
2. **Faster first pulls:** ask `assets/urls` for the bundle and the poster
   in one call (4 → 3 requests a project, ~⅓ faster, no server change);
   ask the PicPlace developer for a batched read across projects so a
   thousand-project library pulls in minutes.
3. **A re-fetch while another device uploads:** the 16 Pro re-fetched the
   records of the 18 Pro's project every check ("records fetched again —
   the server holds 34 confirmed asset(s), this device had seen 18")
   because the confirmed count grows as originals confirm. Only a change
   to records/poster assets should trigger it.
4. **A Blends Download PicPlace cannot serve:** 18 Pro 06:30:46, *download
   of Stack 23. 9. at 20:00's originals failed: PicPlace holds no blends
   for this project* — the card offered it; find out why (a blend record
   synced without its file? a pending asset?).

---

### PicPlace uploads as jobs — pause, wait for Wi-Fi, carry on; background uploads next

**Raised:** 2026-09-24 (Steven, leaving the house mid-way through an 11.55 GB
upload on the 18 Pro: *"Will the upload pause, stop, or keep trying when I
leave? And if I stop it, does that mean I'll need to start the entire thing
again?"*) · **Status:** (a)–(c) built the same day, code first,
Mac-bench-verified, committed on `ios-app` 2026-09-24; (d) planned in
[picplace-background-uploads-plan.md](picplace-background-uploads-plan.md) ·
**Size:** medium (done) + the plan's stages

**What was wrong.** An originals upload confirmed every file with PicPlace
only at the very end of its run, so any stop — Cancel, a dropped connection,
iOS suspending a backgrounded app, a relaunch — threw the whole run away and
the next Upload sent everything again. A person's Upload ignored *Only on
Wi-Fi* (it was "their press"), so leaving the house moved it onto mobile data.

**Steven's asks:** (a) pause at any time without starting again — a few
files redone is fine, not the project; (b) pause on its own when the phone
moves to mobile data and *Only on Wi-Fi* is on; (c) let a person override
that **for one job only**, never as a setting; (d) a plan for uploads while
the phone is locked or the app is not in front.

**What was built (2026-09-24):**

1. **The run confirms as it goes and stops between files**
   (`PicPlaceSyncRun`): finished files are confirmed eight at a time
   (`confirmEvery`); a `PicPlaceStopSignal` is watched every 0.3 s; on a stop
   the files in flight are cancelled, what finished is confirmed, the claim
   is released and the run throws `Paused` (not a failure). On an error the
   finished files are confirmed first too. A transient failure (lost
   connection, `429`/`5xx`) is marked `interrupted`. One new log line per
   run: *uploading N of M file(s), size; K already on PicPlace*.
2. **Upload jobs** (`App/PicPlace/PicPlaceUploadJobs.swift`,
   `PicPlaceUploadJob` in `meta.uploadJobs` of `PicPlace/sync-state.json`):
   the card's Upload makes one; holds `paused` · `waitingForWiFi` ·
   `interrupted` · `failed`; progress kept for the card. Resumes at launch,
   in front again, on a network change, and after an interruption on a
   backoff (10 s, 30 s, 2 min, 10 min). Pause for all sending (the drawer)
   pauses every job; its Resume resumes them.
3. **The Wi-Fi rule** now holds a person's upload: on mobile data with *Only
   on Wi-Fi* on, a running upload stops between files and waits; Wi-Fi back →
   it carries on by itself. **Use mobile data** (card and drawer) sets
   `allowsMobileData` on that job alone. Settings' *Upload* (the originals
   walk) obeys the rule too and carries on when Wi-Fi is back; the automatic
   queue's project mid-upload now stops between files as well (before, only
   the walk stopped and the project in flight kept going over mobile data).
   The *Only on Wi-Fi* switch is no longer greyed out with auto-sync off.
4. **iOS about to suspend the app** (the background task's expiry) stops the
   run between files and holds the job `interrupted`; it resumes in front.
5. **UI (code first, mirrors owed):** the card's header button reads
   **Pause** while a job runs (Cancel for other syncs); a held job replaces
   the Originals/Blends lines with one line — *Upload paused · 132 of 260
   files · 5,8 GB of 11,55 GB* (Cancel · Resume), *Waiting for Wi-Fi · … ·
   Only on Wi-Fi is on* (Cancel · Use mobile data), *Upload interrupted · …
   goes again on its own*, *Upload stopped · reason* (Try again). The
   Project Syncing drawer lists every job under the sending block (title,
   project, bar, counts, buttons on their own line).

**Verified (Mac Debug, picplace.test, throwaway 24-photo projects,
`LL_PICPLACE_PUT_DELAY=2000`):** A pause at 5 s → *paused with 8 of 24* →
Resume → *uploading 16 of 24; 8 already on PicPlace* → finished; server 24/24
confirmed + verified, claim released. B Wi-Fi → mobile at 4 s → *pausing
until Wi-Fi* at 4 of 24 → Wi-Fi at 16 s → *uploading 20 of 24; 4 already* →
finished. C on mobile data from launch → *waits for Wi-Fi* → Use mobile data →
24 sent; the setting untouched. D `kill -9` mid-upload (server: 16 confirmed,
8 pending, claim held) → relaunch → the job resumed by itself → *uploading 8
of 24; 16 already on PicPlace* → finished, job cleared. E Settings' Upload
walk on mobile data at 5 s → *stopped with q02 part-way* → Wi-Fi → *carrying
on*. Screenshots: the drawer with a paused and a waiting job, the card's
paused line. iOS Simulator build compiles; **not yet run on a phone**.

**Still owed:**

- A look on the phones, including a real Wi-Fi → mobile walk and a lock
  mid-upload (expect *interrupted*, resumed in front, a handful of files
  redone).
- ~~SVG mirrors~~ drawn 2026-09-24 after Steven's sign-off: the card's
  five upload states (`components/picplace-status.{uploading,upload-*}.phone.svg`)
  and the drawer's uploads block (`iOS/projects.sharing.uploads.portrait.svg`),
  measured from the iPhone 16 Pro simulator. Drawing them found the phone
  layout breaking *Use mobile data* over two lines beside a wrapped detail:
  a job line's buttons now drop to a line of their own when the detail
  would not fit on one (`jobLineRow`, `ViewThatFits`). Still owed: the Mac
  inspector's narrow width (macOS INDEX ⚠️) and the sending block's mirror.
- (d) the background plan: Stage 1 `BGContinuedProcessingTask`, Stage 2 a
  background `URLSession` with a transfer table, Stage 3 the automatic queue
  at night; four server asks in §5 of the plan.
- Downloads of originals still ignore *Only on Wi-Fi* (a person's press) and
  still restart from what is on disk (they skip files already here, so a
  stop costs little) — decide whether they become jobs too.

---

### PicPlace: filing a library re-sends every poster, inside one silent check

**Raised:** 2026-09-24 (Steven, on the 16 Pro: *Checking PicPlace…* greyed
out in the Gallery's Project Syncing sheet for many minutes) · **Status:**
built the same day, uncommitted — 1 and 2 fixed, 3 built code first (Steven:
"app code first", **Pause**, not Stop, inside the Project Syncing drawer);
the SVG mirror is owed after his sign-off · **Size:** small (logic) + the
drawer's sending block

**What happened.** picplace.co gained server libraries on 2026-09-24 (the
developer's stage B deploy, 07:15 UTC). An account-bound library then has to
be filed into one, and both phones were: the 18 Pro at 12:35 and the 16 Pro at
12:36, into “iPhone” (ba14d801). `PicPlaceController.connectLibrary` wipes
the sync records when an existing binding picks a library (`records = [:]` —
"the scoped first sync rebuilds them"). The merge that follows rebuilds each
in-step project's record without a `posterToken`, and the check's in-step
rule ("a project this device holds whole and has never pushed with a
poster") then runs a whole push per project: poster render, records bundle,
manifest — one after another, ~5 s each at the paced request rate. The 18 Pro
did 191 in about 16 minutes; the 16 Pro holds far more projects whole and was
~40 % through after 28 minutes. PicPlace already held every one of those
posters (the first connection, 2026-09-18). Nothing is lost or wrong — posters
and records are replaceable, originals untouched — and stopping the app is
safe: projects done keep their note, the next check does the rest.

**What to fix:**

1. **Filing costs no re-send.** Keep a project's poster note through the
   filing when it is in step and PicPlace already holds a confirmed poster
   (the detail lists it), or rebuild the note from the server's list instead
   of pushing. Filing a big library should take seconds.
2. **A check stays short.** At most a small batch of catch-up pushes per
   check (say 25); the rest wait for the next timer check, so another
   device's changes and a person's own check are never stuck behind an hour
   of posters.
3. **Show the work.** The Project Syncing sheet (and Settings ▸ PicPlace)
   says what a long pass is doing — *Sending posters · 312 of 877 · about
   40 min* — with Stop. UI: ask design-first or code-first before building.

**What was built (2026-09-24):**

1. `settlePosters` (`PicPlaceChangeSync.swift`): in-step projects with no
   poster note are asked of PicPlace a hundred at a time
   (`POST /projects/assets`, kind `preview`); a confirmed `poster.jpg` there
   means the note is taken (`currentPosterToken`) and nothing is sent. Only
   the rest are queued; a server that can't be reached right now leaves them
   for the next check. Bench: 31 notes wiped on a picplace.test scratch root →
   *31 of 31 already on PicPlace, noted without sending*, 0 bundles sent.
2. **The check pushes nothing inline.** Edits it finds, new projects,
   retries and poster catch-ups all go to the existing push queue with a
   reason (`PushReason`: edited · new · retry · poster; `pushIfNeeded`
   re-checks it before sending) and a person's press rides along
   (`pushQueueManual`: mobile data and auto-sync off, as the inline pushes
   did). The check reads, pulls and decides, then returns.
3. **The drawer's sending block** (`sendBlock`, `ProjectSharingChip.swift`):
   title, progress bar, *17 of 28 · under a minute left · q22*, **Pause**;
   paused, *Sending paused · 28 left · nothing is sent until you resume*,
   **Resume**. `PicPlaceController.SendRun` carries the count through a pause;
   `pauseSends` / `resumeSends` hold every send — the queue (what is mid-send
   finishes), the check's catch-ups, the originals queue, a person's own
   *Upload* run — and the pause is kept in `sync-state.json` (`meta.
   sendsPaused`), so a relaunch stays paused and the next check's work waits
   behind it. Resume is a person's press (any network) and re-runs the check
   when nothing is held in memory. The Settings card's status line says
   *paused — resume it in Project Syncing*. Bench (Mac, picplace.test, `LL_PICPLACE_NO_BATCH=1
   LL_PICPLACE_RATE=30`): Pause at 2 of 31 → nothing sent for 20 s, flag
   saved; relaunch → 28 queued and held, the drawer paused; Resume → *28 of
   28 sent*, flag cleared, every note restored.

**Still owed:** the SVG mirror of the sending block (iOS INDEX row ⚠️), a
look on the phones, and a thought for the first connection's pulls (a new
Mac joining a big library pulls hundreds of previews inside the initial
sync — it has its own progress line, but no Pause).

---

### PicPlace: small edits that never push, then get pulled over

**Raised:** 2026-09-24 (found by the sweep of everything that writes into
`source/` after a shoot, answering Steven's "originals never change") ·
**Status:** fixed the same day for the three sidecars (uncommitted; the phones
installed at 11:50 do not have it yet) — the corrected pages wait for the
write-once companions · **Size:** small · **Before:** the Mac and iPad join
the phones' picplace.co library

Four edits write a file the records bundle carries but never mark the project
edited (`AppModel.markEdited`), so its revision does not move and auto-sync
never pushes them:

- `source/framing.json` — *Review photos*, *Stabilise photos*, *Undo*
  (`FramingReviewStore.stabilise` / `withdraw` / `startReview`);
- `source/documents.json` — renaming, flattening or moving pages between
  scan documents (`ScanDocuments.write`);
- `source/frames.whitebalance` — switching white balance to *Smoothed*;
- `source/frame-NNNNN-corrected.heic` — every scan correction (a heavy file:
  not pushed, and a later *Download* puts PicPlace's older page back).

When another device then edits the same project, this device's check sees the
server's revision moved and its own not, pulls, and unpacks the records bundle
over the folder — which **overwrites** the local sidecar with the server's
older copy (checked 2026-09-24 with `DirectoryArchive.extract`'s own flags).
The edit is lost without a word. The shape editor already does it right
(`PhotoViewerView` → `markEdited` after `shapes.json`), as does Rotate 90°.

**Fix (built 2026-09-24):** each of those writes now marks the project
edited, so the edit is pushed after the 20-second settle and a clash becomes
a conflict (both sides moved) instead of a silent overwrite —
`FramingReviewStore.onReviewWritten` (wired to `markEdited` in `AppModel`'s
init; a review landing, Stabilise, Undo), the scan documents' one writer, and
`measureWhiteBalance` once the series is on disk (the source switch was marked
before the measure began, so its push could leave without the series).
Checked on the Mac: *Review* and *Stabilise* each moved `modifiedAt`. The
corrected pages still want the write-once treatment (a correction writes a
new file — "Rotate 90° as a project record", the write-once companions):
they are heavy, so a pull never touches them, but a *Download* puts
PicPlace's older page back over a newer local one.

---

### Sync: tags edited in the manifest alone, pulled with an older keyword list

**Raised:** 2026-11-05 (Readia's LetsLapse page edits tags; Steven asked for
the app side to be looked at) · **Status:** built 2026-11-05, uncommitted,
on no device yet · **Size:** small · **UI:** none, so no design mirror applies

A project's tags live twice: `capture.sceneTags` in the manifest (the sidebar,
search, the index) and `edited.keywords` in `metadata.json` (the Gallery's Tags
block, the batch panel, an export's `dc:subject`). A hand edit writes both
(`setSceneTags` → `writeProjectKeywords`). A pull takes them from two places:
the manifest from the server's row, `metadata.json` from the records bundle.

A client that writes the manifest alone leaves them disagreeing. Readia does
(its LetsLapse page, `ProjectTagWriter` in the Readia repo): it cannot write an
Apple Archive. So does a device whose push stops between its PUT and its
bundle. After the pull the two panels showed the old list, and the next add or
remove there wrote that old list back over the edit.

**Fix:** after either door a pull comes through (`registerPulledProject`,
`applyPulledUpdate`), `AppModel.settleKeywordsAfterPull` makes the record's
keywords follow the tags that arrived. The rule is `PulledKeywords.settled` in
the Kit (`PulledKeywordsTests`, 7 cases):

- the manifest wins, because a bundle only ever goes up inside a push that PUT
  its manifest first, so the manifest is never the older of the two;
- tags the silent pass chose are left alone (they were never keywords);
- a project with no keywords in its record is left alone (the panels already
  fall back to the manifest's list);
- it is not an edit: `modifiedAt` stays the one that arrived, so the revision
  is still the server's and nothing is pushed back. The stamp on the keywords
  is the arriving edit's own (`modifiedAt`, `modifiedBy`).

No change to the data model, the manifest or the API. An older build behaves
as before.

**Checked 2026-11-05** in the "LetsLapse Readia QA" Simulator against
readia.test, on the throwaway project `qa-talk`, whose server bundle was given
`edited.keywords: ["Lisbon"]`:

- the build before the fix pulled a Readia edit (`Lisbon, broll`): manifest
  `["Lisbon","broll"]`, record still `["Lisbon"]`;
- this build pulled the next one (`Lisbon, broll, second`): the log's
  `pull: 7EE16898 keywords follow the tags that arrived`, both lists equal,
  base revision equal to `modifiedAt` in milliseconds, `0 queued to send`;
- a launch after that pulled and sent nothing.

Both runs also show the app taking a revision written by no device: the
change feed carried it, and `updated_by` is null on the row.

**Not done:** a device build. A frame-level keyword edit on a one-frame
project (`single.edited`) is not settled. "No tags" still cannot be said over
a file's own keywords, by a pull or by hand.

---

### PicPlace: re-check the stored originals now and then (a scrub)

**Raised:** 2026-09-24 (Steven: fine to add later, but note it and why it
matters) · **Status:** noted, not started · **Size:** small on the server,
small in the app · **Depends on:** the PicPlace developer (server side)

**Why it matters.** Once a phone removes its originals (*PicPlace free up
space*, below), PicPlace holds the only copy, in one Hetzner location with no
version history. Each object is read back exactly once, a minute or two after
its upload (`letslapse:verify-assets` sets `verified`), and never looked at
again. Anything that damages or loses an object later — the storage itself, an
operator mistake, a future server job or migration with a bug — stays
invisible until someone downloads that file, which may be years later, when no
device has a copy any more. A re-read now and then turns "it was fine when it
arrived" into "it is fine now", and finds a problem while it can still be
fixed or at least known about. It matters most for exactly the files that
exist only on PicPlace.

**What it would look like:**

- **Server:** `verify-assets` also re-reads old objects on a rolling budget,
  the oldest `verified_at` first (e.g. every object once a month), preferring
  those whose only copy is on PicPlace (no device reports presence tier
  `original`). A mismatch or a missing object goes down the existing
  `corrupt` path (not confirmed, logged, out of `used_bytes`), and someone is
  told.
- **App:** the removal check already refuses anything not confirmed. Owed: a
  warning where a person looks — the project card and Settings ▸ PicPlace
  (*N files on PicPlace failed a re-check*) — and, where this device still
  has the file, a re-upload that heals it (a corrupt original is replaceable
  under the write-once rule).

**Related:** Steven's planned second copy ("one copy, one place" — a project
of its own, soon); bucket versioning, recorded on the server side as
[regularsteven/picplace#292](https://github.com/regularsteven/picplace/issues/292).

---

### PicPlace free up space — remove originals and blends that are already on PicPlace

**Raised:** 2026-09-23 (Steven: the phone as a capture device — shoot,
upload, then clear the originals off it knowing they are backed up) ·
**Built:** 2026-09-23, code first (PicPlace D12), **uncommitted** ·
**Size:** medium, with owed follow-ups

What a person gets:

- **The project card** (PICPLACE) gains an **Originals** line and a
  **Blends** line: *Here and on PicPlace · N files · size — Remove…*,
  *N of M not on PicPlace yet — Upload*, *On PicPlace · … — Download*, with
  Steven's note under them (*You can download the originals and blends again
  whenever you need them.*), a confirm per kind, the progress (*Checking every
  file with PicPlace…* / *Removing n of N files*) and the outcome line. A
  Photo capture has no Blends line (its blend is the photo).
- **Settings ▸ PicPlace**, under *Upload originals automatically*: **Remove
  originals already on PicPlace** — a button pressed now and then, never a
  switch — with the estimate (*The originals of N projects are safely on
  PicPlace — every file is checked before anything goes. Removing them from
  this iPhone frees about X for more shoots.*), a confirm, the run with
  **Stop**, the result (*Freed X · originals of N projects removed · M kept
  theirs — reasons*), and *N projects' originals aren't on PicPlace yet —
  **Upload*** (the owed "Upload all originals now": a person's press, any
  network).

The rules (`App/PicPlace/PicPlaceFreeUp.swift`; the test is the Kit's
`PicPlaceOriginalsCheck`, 10 unit tests): one test for every door — per file,
same path, **confirmed**, same bytes, same **SHA-256** (the capture-time hash
where the file is as hashed, else computed), **verified** (2026-09-24, the
developer's answer: picplace.co's storage does not check a PUT's bytes, so
PicPlace reads every upload back and marks the asset `verified` a minute or
two after its confirm — until then the card says *PicPlace is still checking
N files it received — try again in a minute or two*; the set's marker
`heavyDigest`, which a library's *Remove from this iPhone* trusts, is written
only for verified sets, by the upload, the originals queue and a removal
alike), against a fresh
`GET /projects/{uuid}` read **while this device holds the project's write
claim** (no other device can delete it on PicPlace in between); never a count
or a timestamp. All or nothing per project and kind. Only heavy files go —
`project.json`, the sidecars, `assets.ndjson` and `poster.jpg` stay, so no
revision moves, nothing pushes, no tombstone; presence goes to `preview`;
`serverConfirmedSeen` is noted so the check does not re-pull the copy. Blends
a collection uses stay; a removed blend leaves `posters/<blend id>.jpg`
(a new registry folder, carried in the records bundle) and its row shows the
still, *On PicPlace* and **Download**. Downloads now take a kind
(`downloadOriginals(_:kinds:)`).

Fixed on the way — the old "Here and on PicPlace" was *count or "uploaded
once"*: a blend rendered after the originals upload read as on PicPlace, the
originals queue skipped it for good, and **Settings ▸ Libraries ▸ Remove from
this iPhone** passed it. Now `PicPlaceSyncRecord.heavyDigest` — the heavy set
last verified on PicPlace, by path and size — is what the label, the queue
and the library's Remove read, and the queue verifies a changed or unmarked
set with one read before it uploads. And for a project whose files are on
PicPlace only: the editor could open on a missing frame, where a legacy
grade's white migration persisted a D65 guess (which then synced) —
`editorAsset` refuses missing sources and the migration refuses missing
frames; `heroImageURL` skips a stacked image that is not here; `.lapse`
export and nearby transfer refuse (the receiver dropped the blend rows whose
files did not arrive); delete confirms say when the delete destroys files
only PicPlace holds, and the Projects swipe asks in that one case; New
blended clip / Guided clip dim; the empty SOURCE CLIP header goes; the card
and Settings ask the server again once a cold launch's sign-in lands.

**Verified 2026-09-23** — Mac bench (scratch root bound to `letslapse-two` on
picplace.test, throwaway projects) and a throwaway iPhone 16 Pro Simulator:
refused before the upload; refused on a tampered server hash (claim
released); Remove originals (records byte-identical, presence `preview`, the
next check silent); Remove blends (stills); the Settings run; Download back
byte-exact; a blend added after the upload refused → *Upload* sent it → then
removable; export refused; the phone card and Settings rows screenshotted in
every state. Bench data wiped (`letslapse:wipe-account`), bench token
revoked, bench Simulator deleted. Hooks: `LL_PICPLACE_REMOVE`,
`LL_PICPLACE_FREEUP`, `LL_PICPLACE_UPLOAD_ALL`, `LL_PICPLACE_ASK_REMOVE`,
`LL_SCROLL=picplace` on the project screen (CLAUDE.md).

**Owed:**

1. **The server asks** — for Steven to hand to the PicPlace developer:
   [picplace-free-up-space-server-asks.md](picplace-free-up-space-server-asks.md)
   (storage checks the SHA-256 on every PUT; a *Recently Deleted* window for
   objects; batched asset lists if the run is slow). Until Ask 2 lands the
   delete confirms say "for good". **Round 2 answered 2026-09-24** in the same
   doc. **Round 3 (the server's answers, the same day):** all three asks are
   built; the app now requires `verified` before letting a file go (built,
   tests, picplace.test round trip). The server's refusal to replace
   confirmed originals is a per-server switch, off, and goes on when Steven
   says his devices run this build. Owed from it: the delete confirms can say
   *can be restored until …* (`restorable_until`, `POST
   /projects/{uuid}/restore`), and the Settings estimate can read every
   project in one `POST /projects/assets`.
2. **Steven's look on a real iPhone** against picplace.co (Release build),
   then the **SVG mirrors**: `components/picplace-status.*` (the two lines,
   the note, the confirm, the removing progress, preview-only with its Blends
   line), `components/picplace-account.signed-in.phone.svg` (estimate,
   running, result, not-yet + Upload), the Mac narrow group. INDEX rows 🟡.
3. **The pager's two delete paths** (the uncommitted 2026-09-21 work, not
   touched here): the Gallery tile menu's *Delete…* (`GalleryGridContent`,
   no confirm at all) and `EditorPager`'s delete should both carry
   `picplace.deletionWarning(for:)`, the tile menu asking when it is non-nil.
4. **Big transfers on the phone** — removing is local and quick, but *Upload*
   / *Download* of gigabytes still stop when iOS suspends the app: the
   background `URLSession` (the first-connection entry's owed 1).
5. A video preview's hero keeps its *ORIGINAL · 00:04* pill, and an interval
   preview's Originals section still offers *View all photos* — pre-existing
   for pulled previews, now common.
6. Blend stills are made only when a blend is removed; one per blend at push
   time would give pulled previews pictures everywhere (handover item 4).
7. The Collections builder could offer a blend whose file is on PicPlace
   (never at removal time — collection members stay — but one added later).

### PicPlace first connection — done with failures, Try again, transfer retries, a background assertion

**Raised:** 2026-09-18 (Steven's first run against picplace.co with S3: 669 of
670 sent; one poster PUT lost to "The network connection was lost" during an
app switch; the auto-sync switches never appeared on the phone) · **Built:**
2026-09-18 · **Size:** small, with owed follow-ups

What the phone's records showed: the first connection was only marked done
with zero failures, and *done* gates the switches, the check and the check's
retries — one lost poster hid the whole of auto-sync. The poster's PUT was a
standard session with no in-place retry, unlike the JSON calls.

Built: (1) the first connection is marked done when the run completes;
failed pushes keep `lastError` and the check retries them; (2) *Try again*
on the card's first-connection row — a run that could not start goes again,
one that finished with failures runs a person's check, which retries every
failed push at once; the row reads what still stands failed, live; (3)
presigned PUTs and GETs retry in place — a dropped connection, a timeout,
`429`/`5xx` — four attempts, 2 s × attempt (`PicPlaceTransfer`); (4) a push,
a download and the first connection hold a background task assertion on iOS
(`PicPlaceBackgroundActivity`), App Nap off on the Mac.

**Verified 2026-09-18 on the Mac bench** (`tools/picplace-bench/launch_wait.sh`
on a scratch root against picplace.test, a personal-access token minted with
`tinker` for `LL_PICPLACE_TOKENS`, throwaways cloned and tombstoned after): a
push made to fail (its folder read-only) leaves *initial sync done · finished
with 1 failure(s)* and the card's **Try again**; pressed by accessibility it
ran *check (manual) — 1 retried* and the project landed; a 30 s
`LL_PICPLACE_TRANSFER_OUTAGE` window shows *PUT poster.jpg — -1005; trying
again* at 2 s, 4 s and 6 s before the fourth attempt gives up as designed.
Not exercised: the background assertion itself (no crash, no log), and the
phone — relaunch it once and the pending first connection re-runs and marks
itself done. The library "retry-bench" stays on picplace.test as a bench
leftover.

**Owed:**

1. **A background `URLSession` for the originals** — the durable answer:
   hours of uploads must survive the phone locking. Libraries plan "later".
2. **Upload all originals now** — built 2026-09-23 as Settings' *Upload*
   beside free up space (a person's press, any network; see the free up space
   entry); still a foreground transfer until 1 exists.
3. **The in-app LUT fold on iOS** — the phone's library still carries 212
   legacy cube copies (~199 MB); a script cannot reach it. See
   [lut-library-assets.md](lut-library-assets.md).
4. The design mirror of the first-connection row states (pending · running
   · done · done with problems + Try again · failed + Try again) beyond the
   one row drawn in `components/picplace-account.signed-in.phone.svg`.

### LUTs as library assets — one cube per library, referenced by hash

**Raised:** 2026-09-18 · **Detail:** [lut-library-assets.md](lut-library-assets.md)
· **Server ask:** [lut-library-server-asks.md](lut-library-server-asks.md)
· **Size:** stage A built 2026-09-18; B and C owed

The review of the per-project `luts/` copies (172 files for 8 cubes, 160 MB
here; 265 objects for the same 8 on the server, never downloaded) reversed
the spike's §4.4 rule: a LUT is a library asset identified by its content
hash, a project names it and carries nothing, the cube is materialised into a
`.lapse` or a transfer for the trip and folded into the receiving library.
Stage A (the client: no more copies, export/transfer materialisation, import
into the store with the preset from the snapshot, resolver order + miss cache
+ re-rooting, `project_luts` in the index with the delete guard, the sync no
longer sends `lut` objects, the fold script) is built.

**Owed:**

1. **Stage B — UI, design first.** The editor's missing-LUT state ("Terra 4.1
   isn't in this library" + Import) and the Manage Presets LUT row's count by
   cube with the delete copy. Ask the design-sync question before starting.
2. **Stage C — server.** The account-level, content-addressed LUT surface,
   `features.library_luts`, the cleanup of the 265 per-project objects; then
   the client's push-on-import and fetch-by-hash. The ask is written.
3. **Run the fold on the volume library** (`tools/fold_luts.py --apply`, app
   quit) once Steven has read its dry run.

### Auto rename & tag in the Gallery — shipped 2026-09-16 (macOS), owed follow-ups

**Raised:** 2026-09-16 (Steven's brief, with his own
`docs/design/macOS/gallery.batch.autorename.svg` as the spec) · **Shipped the
same day:** the analysis/generation split with the per-project cache
(`App/AI/AutoRenameEngine.swift`, Kit `SceneAnalysisRecord` as
`Projects/<id>/scene-analysis.json`, Kit `SceneTagReconciler`), the batch
review list in the grid's place (`App/AutoRenameReview*.swift`), the row above
TAGS in both Gallery panels, `CaptureProject.nameWasUserSet`, the Settings
toggle, ⌘Z undo. Verified on the Mac against a scratch library; the brief's
acceptance list is met on the Mac bar the items below.

- **iPhone / iPad look.** The compact layout compiles (the list full width,
  the panel as a bar under it) but has not been run on a phone and has no
  mirror: `iOS/gallery.batch-sheet.portrait.svg` is ⚠️ for the new row and a
  `gallery.autorename.portrait.svg` is owed. Test imports/analysis on a
  throwaway simulator library only (auto-sync pushes edits).
- **Gemma on a phone.** Verified on the Mac only; the 8 GB-iPhone kill at
  first inference (Phase 0) still applies — the review list must be tried on
  a device with the entitlement build before it is trusted there.
- **Edit ▸ Undo.** Disabled for the whole app on the Mac: nothing in a SwiftUI
  window's responder chain answers `undo:` unless a text field is being
  edited, so the Gallery's key monitor answers ⌘Z/⇧⌘Z for its own actions
  (the warp editor has the same gap; its chip is what works). A proper fix
  is a `CommandGroup(replacing: .undoRedo)` fed by a `@FocusedValue` — one
  job for every screen that registers undo.
- **Three-frame sampling** (brief §2.4 ↺). Stage A looks at ONE frame — the
  tile's — everywhere now, the single sheet included (it used to sample 3 or
  5). If that proves weak on long intervals, sample first/middle/last and
  merge labels; bump `SceneAnalysisRecord.currentSchema` to re-run.
- **Recognised text.** The record carries `recognisedText` per the brief but
  the Vision stage stores none (Phase 4's stance: a sign's words are not
  scene information, and this file travels with the project); `hasText`
  carries the one fact used. Reverse in `AutoRenameEngine.run` if wanted.
- **Element-derived tags.** Stage B offers up to 3 of the engine's elements
  as tags beside the taxonomy ones (the spec's Architecture / Waterfront /
  Hills); Gemma's nouns can be dull ("path", "figures") — watch the sidebar
  and tighten `AutoRenameEngine.elementTagCandidates` or the alias table.

### Import photos — classify a shoot vs a pile of photos before registering

**Detail:** [import-classification.md](import-classification.md) · **Raised:**
2026-09-15 (Steven: "Import photos…" ingests any multi-file pick as
`Interval · Imported`, which most picks are not; test the names for a
sequence, then the clock for a regular ≤ 60 s beat, and only then call it a
shoot — otherwise every file is its own photo; a set holding both asks:
import as individual photos, or cancel and tidy the folder. On review: a
shoot needs VERY high confidence or the app asks — a rendered derivative in
the folder is a cleanup, not a skip; the test shots before a real run must
never ride in; then: nominate the type in the import itself, with an
Auto) · **path E SHIPPED 2026-09-15 (code first, Steven's call; signed off
"works as expected"; mirrors drawn)** — one sheet after the pick (Interval shoot /
Photos), the row pre-selected and tagged Detected when the set is clean, an
amber line naming the files and no pre-selection when they disagree; the
classifier (a shoot is a CLEAN set: one name sequence, every frame on one
beat, pauses allowed) advises instead of deciding. Kit
`ImportedStills+Reading.swift` + 30 tests; `App/StillsImportSheet.swift`;
the branch + photo-batch path in `runStillsImport`; `LL_IMPORT_ANSWER`.
Verified on the Mac against a scratch root and an iPhone 16 Pro simulator
(doc §10): `Charles_ARW` warns (`_WEX3518-Rendered.dng`), a clean slice is
Detected and lands in the blend flow, `china` → 117 photo projects on the
list. Mirrors: `design/{macOS,iOS}/stills-import.question*.svg`. **Still
owed:** the batch's toast + Undo, *Leave these out* on the amber line,
`lapse classify`, an iPad run · small.

### PicPlace sync v1 — sign in, push a nominated project, show its status

**Detail:** [picplace-sync-v1.md](picplace-sync-v1.md) · **Raised:** 2026-09-14
(Steven: "add the authentication to the LetsLapse app and sync of a nominated
photo — or video or interval — project to the picplace server, with some
indication of status inside the app") · **IMPLEMENTED AND LIVE 2026-09-14** — v1 (sign in + push one project) works
end to end; picplace.co is live (Hetzner storage, scheduler, APP_DEBUG=false).
The transport is done; the LetsLapse product flows (first-time connection,
accounts across libraries, auto-sync, restore, sign-out, presence/eviction) are
handed to the repo owner in [picplace-integration-handover.md](picplace-integration-handover.md).
The flows are now planned as v2 (next entry). Owed on this side: close the Mac inspector mirror (🟡). · medium · seams:
`App/SettingsView.swift` (a PICPLACE card between Storage and Advanced),
`App/ProjectDetailView.swift` + `App/GalleryPreviewPanel.swift` (the status
card / inspector group), `App/ProjectsView.swift` (a thumbnail pill),
`App/Info.plist` (the `letslapse` URL scheme), new `App/PicPlace/*` (PKCE
sign-in, Keychain tokens, the API client, the sync task, device-local state).

The server side is built and verified (the `picplace` repo, phases 0–4): PKCE
sign-in, a project registry keyed by the project's own UUID, single-device
write claims, presence, and presigned uploads negotiated in batches. The app's
half is a Settings sign-in, one Sync button per project that claims, PUTs
`project.json` as the manifest, negotiates every file under the project
folder (sha256 from `assets.ndjson` where it has one), PUTs them straight to
object storage, confirms, posts presence and releases — and a six-state card
(signed-out · not-synced · changes · syncing · synced with the other devices
that hold a copy · failed) drawn once as components and placed on the iPhone
detail and the Mac inspector, plus a media pill on the Projects thumbnail.
Nothing touches a record, a file format or the index; a device that never
signs in sees no difference. Out of v1: downloads, multi-project or automatic
sync, force-taking a claim, background transfers, production hosting.

### PicPlace sync v2 — the library binds to an account, the minimal dataset syncs, libraries merge

**Detail:** [picplace-sync-v2-plan.md](picplace-sync-v2-plan.md) (the model,
the flows, the stages, the test rig, the traps) · the asks handed to the
PicPlace developer: [picplace-sync-v2-server-asks.md](picplace-sync-v2-server-asks.md)
· **Raised:** 2026-09-14 (Steven: self storage is always the starting point;
after Sign in, a clean account is offered "centralise your gallery", a fresh
device retrieves, a non-fresh device merges; the minimal dataset — everything
except the assets, above all the sources — syncs first, heavy assets
one-by-one for now, auto-sync later; a thumbnail goes up so the second device
sees the gallery; S3 holds only sources and blends; sign-out before sync needs
care) · **plan agreed 2026-09-14; stage 1 LANDED the same evening** (plan §9:
binding file, state homes, Keychain per account, the guards, Mac nest by
rename + marker + relaunch, root-relative thumbnail keys; verified on the
play-pen: signed in, connected, two projects synced) · **stage 2 built
2026-09-14 late** (plan §10: `SyncPolicy.minimal`, registry-classified
inventory, deterministic `records.aar`, `poster.jpg`, originID as the server
key, the manifest cap; committed 8cf8b41 after the play-pen re-sync) · **stage 3
built 2026-09-14 night** (plan §11: the first connection's cases, the pull,
preview-only; verified on the play-pen and the Simulator as device 2; committed
1cd2552) · **stage 4 built 2026-09-15** (plan §12: the check at launch /
foreground / on demand over the whole index, the §4.4 rows with the base,
conflicts + the sheet, tombstones both ways, uuid_taken re-mint; every row
verified between two scratch devices; committed 08cc5c4) · **stage 5 built
2026-09-15** (plan §13: upload / download originals per project, resumable
downloads in pages of presigned URLs, presence tiers, the card's Originals
line; 1,480 files in 8 s on the bench) · **Stages 1–5 + auto-sync done and
committed 2026-09-15 (`52a078d`…`6178c06`)** — settled edits pushed after 20 s,
a 3-minute timer check, the originals queue, only on Wi-Fi for everything
automatic, unchanged copies of deleted projects trashed, posters converging ·
**HANDOVER for the next agent: [picplace-sync-v2-handover.md](picplace-sync-v2-handover.md)**
(next: a real-world run on picplace.co, iOS background transfers, eviction,
per-blend posters, the mirrors) · **pacing + recovery 2026-09-15 afternoon**
(handover §7: the first load — 117 photos imported at once — fired 117
pushes together, 96 refused with `429` and never retried; now every request
takes its turn under the server's per-device budget, `429`/`5xx`/dropped
requests retry in place, pushes go through one serial queue, the check
retries failed pushes with a backoff, a preview-only copy re-fetches records
when the server's asset count moved; verified: the storm against the real
limiter with 0 failures, a 60 s outage recovered by the check) · **code-first by
decision** — mirrors follow per screen once the sync logic holds · **Size:**
large (five stages) · seams: `App/PicPlace/*` (binding, sync state, Keychain
per account, `SyncPolicy`, the pull, the merge), `App/StorageLocation.swift`
(the nest by rename + marker + relaunch; `PicPlace` in `libraryItemNames`),
`App/ProjectThumbnailCache.swift` (root-relative keys; the poster),
`Kit/…/Library/ProjectFileRegistry.swift` (register the ramp and live-blend
logs; the bundle derives from the table), `Kit/…/DirectoryArchive.swift` (the
records bundle), `App/SettingsView.swift` (Server row macOS-only; the
first-bind and conflict screens), the Projects/Gallery tiles and detail cards
(the `previewOnly` state).

The twelve decisions are in the plan's §1; the ones that shape the code:
the library binds to `(server.id, user.uuid)` through a file in the library
(`<root>/PicPlace/account.json`), never the path or `UserDefaults`; the Mac
nests by rename into `<root>/<host>/<username>/` and relaunches, iOS binds in
place; sync state moves into the library keyed by `originID` and doubles as
the merge base; the server key becomes `originID`; per project the server
holds the manifest, one records bundle (Apple Archive of the registry's
edit-class files and capture sidecars), one poster (`Projects/<id>/poster.jpg`)
and hash-deduped LUT/ref objects — sources and blends later, per project;
`previewOnly` is a rule over files (listed source frames missing on disk),
not a field; merge is three-way per project with auto / manual / Keep both
and a fresh revision for the winner; replace-local and replace-server wait
for presence tiers (in the minimal era they always destroy originals that
exist nowhere else); sign-out keeps the binding and every file, the hard
gate ships with eviction.

Stages: **1** binding + state homes + nest + thumbnail keys (no server
change) → **2** `SyncPolicy.minimal` (needs a `records` kind, `origin_uuid`)
→ **3** first-bind decision, fresh pull, `previewOnly` → **4** merge (needs
tombstones) → **5** originals up/down per project (needs batch URLs). Test on
`picplace.test` + Garage with the play-pen (the default location) and scratch
roots through `-storage.libraryRootPath` / `-letslapse.deviceID`; the
Simulator is device 2; `/Volumes/letslapse` is never a target; physical
devices only against `picplace.co` after confidence. Server-side status of
each ask is tracked in the asks file.

### Libraries — several on a Mac, one on a phone until it connects, the server learns what a library is

**Detail:** [libraries-plan.md](libraries-plan.md) (decisions L1–L12, the
model, the flows, stages A–D, the rig, the traps) · the server contract:
[libraries-server-asks.md](libraries-server-asks.md) · **Raised:** 2026-09-16
(Steven: Settings ▸ Storage ▸ Library location can only *move* a library into
a folder or *adopt* one that is there — no way to start a new, empty library,
which testing needs; "Move back to the default location" now offers to copy
the 431 GB volume onto the internal disk because the default location became
a container the day the play-pen nested. Direction agreed the same day: a
client works 100 % before any server integration; iPhone/iPad hold ONE library
until they connect; a Mac can create, open, switch and move several; several
libraries per account all backed up — so the server gets libraries as rows;
once connected a phone works in any of them, captures landing in the active
one; a finished job moves without its originals when PicPlace holds them;
sharing a library with a client is a later FR the model must not close) ·
**code-first by decision, server ask included** · **stage A LANDED 2026-09-16** (plan §9) · **Steven's first test the same evening mixed two libraries in one account (plan §10) → decisions L13–L20: session per Mac not per library, one Sign In / Sign Out, switching never disconnects, one-screen switch/create, names required, connect never automatic, the nest retired (recommended), preview-only projects show their poster; **stage A′ LANDED the same evening (plan §12: L13–L20 — session per Mac, one Sign In / Sign Out, Disconnect in the row menu, one-screen switch/create, names with the unnamed state and the connect question's name field, merge refused until the server scopes libraries, no automatic connect question, nest retired, poster in the hero + disabled editor buttons + Finder reveals the folder); the server's stage B was BUILT the same night (picplace `5786a9e`, `docs/letslapse-libraries.md`); **stage C1 LANDED 2026-09-16 night (plan §14: the connect sheet — new / take over unfiled / link — with the numbers, scoped passes with departure notices, `library` on creates only, rename sync, Add Library from PicPlace…, verified end to end on picplace.test with a throwaway account); C2 (iOS active library) owed; the mixed volume library was cleaned up with Steven's go (plan §13); **Steven's phone walk 2026-09-17 (plan §17): the connect sheet counted pulled previews, disconnect kept them, L11 (iOS library = a filter) REVERSED → L21–L25: iOS gets the Mac's folder model (`Libraries/<id>/`, one open, switch by replacing the model), disconnect evicts previews (never a tombstone), counts originals-only; **step 0 LANDED 2026-09-17 afternoon (plan §17.7: counts originals-only, disconnect keeps previews with the numbers, eviction at a connect elsewhere, the sheet leads with the former library, a preview's failed push retried, `LL_PICPLACE_OFFER`); **C2a LANDED the same evening (plan §17.8: iOS `Libraries/<id>/`, `storage.activeLibrary`, the folder registry, the marker-guarded one-time move, logs at the container); **C2b LANDED the same night (plan §17.9: `ModelHost` switch in-process, stand-down, stores re-rooted, the retired model made light — UIKit keeps it); **C2c LANDED the same night (plan §17.10: Settings ▸ Libraries on the phone — Switch, Add from PicPlace, New Library on PicPlace, Remove with its originals guard, Rename; `LL_LIBRARY` hook); **C2d LANDED 2026-09-18 (plan §17.11: the Projects header's library menu on the phone; every mirror drawn, INDEX rows ✅ on iOS/iPadOS/macOS; the staging hook's demo values made obviously staged) — the programme's stages A → C2 are closed; stage D (move without originals) remains this entry's open item; **2026-09-18 the card's numbers simplified (plan §17.12): *518 of 879 projects · bytes* with *originals for N · N not on PicPlace yet* under it, other libraries never named, previews filed elsewhere removed by the check** · large · seams:
`App/StorageLocation.swift` (identity file, registry, `check` outcomes,
create), `App/SettingsView.swift` (the Storage section → a Libraries list with
Create / Open / Switch / Move, a `create` sheet mode), `App/LetsLapseApp.swift`
(the fallback alert's Open… rows), `App/PicPlace/PicPlaceController.swift` +
`PicPlaceAutoSync.swift` + `PicPlaceSyncState.swift` + `PicPlaceViews.swift`
(per-library session pointer and switches, new libraries signed out, the
replica rule, `library` in the binding), Kit `Library/LibraryIdentity.swift` +
tests; stage C adds `PicPlaceLibrarySync.swift` / `PicPlaceChangeSync.swift` /
`PicPlaceAPI.swift`, `ProjectDocument.library`, `ProjectQuery.library`, the iOS
active-library picker; stage B is handed to the PicPlace side (the asks file).

Stages: **A** (client, local, unblocks testing now) identity file + heal,
`check` by documents (closes the M4 adopt trap), the registry, Settings ▸
Storage ▸ **Libraries**, the fallback alert, per-library PicPlace state, the
interim rule "one bound library per account per install" → **B** (server)
`letslapse_libraries`, nullable `library_id` on projects (null = the default
library), `/libraries`, `?library=`, `library` on the PUT and row,
`status.libraries[]`, `features.libraries`; object keys untouched → **C**
(client) the connect target chooser, the fresh-device chooser, scoped checks,
the iOS active library, the rule narrows to one copy per server library per
install → **D** move without originals (per-project gate on server truth,
sources stay, blends move, `previewOnly` at the destination), then per-project
"Free up space" on the same gate. Mirrors owed per screen (🟡): macOS
`settings-libraries`, the retitled `settings-library-location(.moving)`, a
`.create` and a `.without-originals`; iOS Settings ▸ PicPlace and the Projects
toolbar menu. `/Volumes/letslapse` is only ever a *switch* target; scratch
roots never write the registry.

### Post-crop vignette centring — the still and blend paths centre the vignette on the whole frame

**Raised:** 2026-09-12 (editor-controls redesign, stage D2) · known
limitation, by decision · **Size:** medium · seams: `PhotoGrader.engineRender`
(`App/PhotoPreset.swift`), `SceneAwareCompositor.bakeExportFrameBody`
(`App/Overlay/SceneAwareCompositor.swift`), `VideoGrader.composition`

The Crop panel (`PhotoAdjustments.crop`, a `FrameCrop`) is cut AFTER the
colour engine on the still path — `engineRenderFlat` → `rotated` → `FrameCrop
.apply` — and after the per-frame bake on the stills blend (a tail pass over
the finished clip, `VideoCanvasCropper.croppedCopy(of:crop:…)`). The vignette
is part of the engine, so on both paths it is centred on the FULL picture and
its falloff reaches the full picture's corners; a crop then takes an
off-centre slice of it. Lightroom's post-crop vignette centres on the crop.
The order was kept on purpose: the engine keys its spatial footprints (NR,
texture, sharpen) to the whole picture's long edge (`GradeEngine.encode`,
`reference.longEdge`) and grading a crop with the crop's own edge changes
their scale — the trap the engine's comment warns about. The video path
(`VideoGrader.composition`, `VideoCanvasCropper`) crops BEFORE it grades and
has the Lightroom behaviour already, so a cropped still and its blended clip
disagree on the vignette.

The fix is a vignette that knows the crop: pass the crop rect into
`GradeRecipe`/`GPUVignetteParams` (centre + half-diagonal of the crop in
texture space) and into `DisplayGrade` (`CIVignetteEffect` has a centre), and
put the same numbers on the masked-grade stage. Kit change with GradeEngine
parity tests; the `lapse` CLI recipe would need the rect too.

### Crop through the Adjust screen — a preview crop twin, and the punch-in reframe composed with the crop

**Raised:** 2026-09-12 (stage D2) · **Size:** medium · owner: `App/
AdjustPreviewLevel.swift`, `App/ReframeVideoCropper.swift`, the blend
orchestration in `App/AppModel.swift` (the reframe tail pass and
`SegmentNormalization`)

`AdjustPreviewLevel` levels the Adjust and Guided screens' source-frame
previews (`WarpPreviewLoader`, `ExactFrameLoader`, `GuidedFramingBox`) so a
punch or a canvas box is composed on the picture the render will crop. It has
no crop twin: with a project crop set, those previews still show the whole
levelled frame, so the canvas box and the punch-in keys are authored over a
picture the render then crops out from under them. Two consequences today:

- **The canvas** composes honestly but blind: the render cuts the project
  crop first and fits the canvas box inside what is left
  (`VideoCanvasCropper`, "crop first, then the canvas on the cropped clip"),
  while the Adjust preview drew the box over the uncropped frame.
- **The punch-in reframe is not composed with the crop at all.** When a
  `ReframeTrack` runs (the tail pass, or per segment in
  `SegmentNormalization`), the project crop is SET ASIDE: it cannot go before
  the punch without remapping every key (`ReframeMath.baseCrop` and the keys'
  `cx/cy` through `FrameCrop.mapPointIn`, `sourceSize` becoming the cropped
  size), nor after it without cutting a rect measured over a frame that no
  longer exists. The summary says " · crop not applied (punch-in reframe)" so
  nothing is dropped silently.

The job: an `AdjustPreviewLevel.crop` (provider + `apply` cutting after the
level) so the previews show the cropped picture; then either author the
reframe keys in the cropped frame and cut the crop first in
`ReframeVideoCropper.croppedCopy` (pass the crop, remap `rects` once), or
decide the reframe wins and keep today's set-aside. Design mirrors for the
Adjust and Guided screens follow whichever is chosen.

### Time-slice poster fast path ignores the project crop

**Raised:** 2026-09-12 (stage D2) · **Size:** small · owner:
`AppModel.renderPosterFastPath`, `StillsWindowProvider`

A run that keeps nothing but a time-slice poster (`sliceSettings.output ==
.image`, no regular clip) renders its master frames through
`StillsWindowProvider` + the stacker's frame hook, which write every frame at
the source's size — the crop cannot be cut per frame there, and this path
never reaches the tail pass that cuts it on the clip. The poster is therefore
built from UNCROPPED frames. The full render (clip + poster from the clip)
slices the cropped clip and is right. Fix: cut `grade.crop` on each master
frame as the provider hands it over (`FrameCrop.apply(_:to: CGImage)` after
the overlay bake — the same order `stackPhotos` uses), and let the ladder
sizes follow the cropped frame. Since 2026-09-13 the poster's summary says
" · crop not applied (poster fast path)" so the drop is not silent.

### Editor controls redesign — review leftovers (design fidelity, low)

**Raised:** 2026-09-13 (the six-lens review's fix stage; everything high /
medium and every correctness low was fixed; extended 2026-09-13 with what
the screenshot and mirror stages found) · **Size:** small each · owner:
`App/PhotoAdjustmentsPanel.swift`, `App/EditorControls/*`,
`App/PhotoViewerView.swift`, `App/Overlay/MasksCard.swift`,
`App/SettingsView.swift`

Taste items and design calls the review and the screenshot pass listed
that were not trivially safe to change, kept here rather than lost:

- **Sliders mode uses the native `Slider`** for every row but Temp / Tint
  (boards 6e / 3b draw a 4 pt track with an accent fill and a 26 / 20 pt
  knob for all of them). `GradientTrackSlider` wants a plain-track mode and
  every `sliderRow` routed through it — a11y (the native slider is what
  VoiceOver knows) decides whether the native one stays anywhere.
- **Touch chrome sits inside the safe area** (`.padding(.vertical, 12)`):
  the iPhone back disc / tab pill land at safe-top + 12 ≈ 71 pt against the
  board's 60; the iPad floating layout's at 36 against 16, and its foot row
  36 pt off the bottom against 16. Either let `floatingEditorBody` ignore
  the safe area (the board is edge-to-edge) or record the delta in the
  mirrors when they are redrawn.
- **Tool chip labels shrink** (`minimumScaleFactor(0.75)`) before they
  truncate; the board ellipsises at a fixed 11.5 / 11 pt.
- **Elements on no board:** the `PresetStatePill` in the panel title row,
  the "Save as Preset" footer + Lightroom card + save offer under the tiles,
  and the Crop hint's third string ("Original · the whole picture" where
  the board reads "Locked to Original · …"). Keep and add to the mirrors,
  or fold the save affordance into ✓ / long-press. The screenshot pass
  (stage G) added the **⤢ expand button** on the picture's edge — right,
  mid-height on the iPhone; bottom-right of the Mac pane — which no board
  shows either.
- **Presets ring while Edited.** `PresetState` is Original / named /
  Edited, so once a value moves NO tile carries the accent ring, while
  board 5a / 3b ring the named preset regardless of edits (and have no
  Edited pill). Decide which; the mirrors draw the app and their INDEX rows
  say ⚠️.
- **Readouts print an ASCII hyphen** (`%+.2f` / `%+.0f`) where the boards
  use a true minus (U+2212). A one-line format change, but it touches every
  readout, the pad readouts and the slider rows alike.
- **Mac panel header keeps a "Reset" text button** beside the state pill,
  Revert and Done (boards 3b / 6c draw Revert / Done only); at 330 pt that
  is what once wrapped the Presets title, since fixed by hiding it on the
  Presets card. The WB illuminant menu is the native macOS pop-up (white,
  black chevron) rather than the board's accent chevron square.
- **iPad Crop margins.** The floating layout centres the picture inside 48
  pt sides / 68 pt top / 144 pt foot while Crop is open (chrome- and
  foot-clear, deliberate, so every handle can be grabbed); board 5a says
  48 all round. The boards or the code move; the mirror draws the app.
- **Touch chrome offsets, restated from the screens:** the boards seat the
  back disc and tab pill at top 60 / 16; the app at 71 / 74 on the phone
  (12 pt under the safe area). Same job as the safe-area bullet above.
- **The iPhone-landscape rail's chips truncate** — "Exp ·…", "High ·…",
  "Shad ·…" — at the ~276–288 pt of card content a 16 Pro's rail offers
  (drawn as shipped, ⚠️ in the iOS INDEX). Drop the icon, drop the diamond,
  or shorten the labels on the phone rail. While there: the rail measured
  315 pt with 288 pt of content against `railWidth(in:)`'s
  `min(340, 0.42 × width)` and 16 pt padding — a 2–3 pt gap; check which
  safe width the function is handed. (Since 2026-12-11 the rule is
  `EditorRail.width(in:)`, `min(340, max(308, 0.42 × width))`: the floor
  stops a narrower landscape — the Duo folded and turned — spilling the
  button row over the picture. The chips still truncate at 308.)
- **Settings › Advanced › Layout vs board 6d.** The rows are separate
  `Form` sections with footers (the neighbouring rows' idiom, kept by the
  review's call) where 6d draws one grouped LAYOUT card with dividers on
  an "Advanced" page; the toggles are accent-tinted where 6d's are green;
  the row reads "Enable Scans menu", the board "Enable Scans Menu". Settle
  the idiom once, for the whole Advanced page.
- **The marquee badge reads "VIDEO · 13 s"** through
  `EditorMarqueeBadge.durationLabel` ("2 h 14 min" / "14 min 3 s" / "45 s")
  where the video brief wrote a literal m:ss; a parameter on the badge if
  m:ss is wanted.
- **The WB pad's Y axis is non-linear in Kelvin** (presented = −mired), so
  at the as-shot 6500 K the knob sits about 80 % of the way up and the
  crosshair is not where an untouched white rests. Per spec §2; worth a
  look once the pads have been used for real.
- **`presetStore.lastError` has a home only in the rail stack** (Mac,
  iPhone landscape); the phone sheet and the iPad floating card show a
  failed preset save nowhere (the old panel showed it under "Save as
  Preset").
- **The Mac Masks card's compact rows** deviate from the brief's literal
  "dim the group's other tools": every touched tool is lit and ONE lead
  tool per silent section dimmed (≤ 7 icons — dimming all seven reachable
  tools is 130 pt and does not fit beside the name at 330 pt); row spacing
  8 vs the board's 10; the shared `MaskTile` ring 2.5 pt vs the board's 2;
  no add tile in the compact list (a second grade is added from Manage ›).
- **The SVG mirrors** were drawn 2026-09-13 (stages F / G) for iPhone, iPad
  landscape and the Mac; what is still undrawn — iPad portrait's rail
  layout, the Mac video editor, the iPhone Masks page — is listed under
  *Design mirrors for the tabbed editor rail* below.

### Editor controls redesign — code fixes owed after the screenshot pass

**Raised:** 2026-09-13 (stage G's captures of the shipped build on the
iPhone 16 Pro / iPad Pro 11" simulators and the Mac, and the mirror stages
that drew them as shipped) · **Size:** small each, one medium · owner:
`App/PhotoViewerView.swift`, `App/VideoEditorView.swift`,
`App/PhotoAdjustmentsPanel.swift`, `App/EditorControls/*`,
`App/Overlay/MasksCard.swift`

Each of these is a screenshot with a wrong thing in it, not a taste call:

- **iPhone Crop: the top corner handles are unreachable.** Opening the
  panel fits the picture into the room above the foot (the 2026-09-13 fix
  for the BOTTOM handles), but that room starts at the safe-area top, so a
  tall picture's top handles land under the back disc and the tab pill,
  which take the touch. `phoneEditorBody`'s crop room should start under
  the chrome row (safe top + `touchChromeHeight`, 60), the way
  `floatingPictureFrame` already does on the iPad. The mirror
  (`iOS/project-photo.viewer.crop.portrait.svg`) draws the corrected fit —
  a 282×376 picture at (55.5, 119) — so re-verify `iphone-crop.png`
  against it after the fix.
- **Mac Crop card: the six aspect chips overflow the card.** At the 330 pt
  rail's 274 pt of content, Original · 1:1 · 4:5 · 16:9 · 9:16 · Custom do
  not fit: "Original" and "Custom" lose their side padding and Custom is
  flush with the card's edge (`mac-crop-rail-crop.png`). Board 3b sets the
  chips at 10.5 pt with 5 / 0 padding and a hairline border, inside the
  card; `photo-viewer.crop.svg` draws them there.
- **Mac Presets card shows two save affordances at once** — the "Save these
  edits as a preset?" prompt card (`saveOffer`) AND the "Save as Preset"
  row — and the same prompt card is also appended under "Reset
  adjustments" in every OTHER group's card while the state is Edited
  (`mac-presets.png`, `mac-light.png`; boards 3b / 6c have neither).
  `photo-viewer.presets.svg` draws one row. One affordance, in one place.
- **Detail › Noise pad: the knob is clipped at neutral.** Both of the Noise
  pad's fields are unsigned with neutral 0, so the crosshair sits in the
  bottom-left corner and the 30 pt knob is three-quarters outside the
  pad's clip, with no crosshair visible (`iphone-detail-noise.png`). Sharpen
  has the same geometry. Inset the knob's travel by its radius, or draw
  the knob above the clip — `XYPad` decides for every pad at once.
- **The Mac masked-grade editor still draws the old sections.** The
  compact rows are redesigned, but `MasksCard.expandedPanel` (the card a
  row opens into) is the pre-redesign White Balance / Light / Color /
  Effects slider stack (`mac-masks-row.png`; `photo-viewer.mask-grade.svg`
  draws it as shipped, row ⚠️). Regroup it into the groups / tools / pads
  — `MaskGrade.sections` already maps its fields onto `EditorTool`s for
  the row icons — or route it through `PhotoAdjustmentsPanel` with a
  masked-grade `EditorPresetsContext` of nil, which is what the panel's
  doc comment anticipates. Medium: a masked grade has no timeline, its
  White Balance is the legacy `temperature` / `tint` offset pair (not an
  owned white), its Exposure travels ±2 EV rather than ±5, and it holds
  nine fields where the panel's groups hold twenty-odd — the sections
  would be Light (Exp · Con, Highlights · Shadows), Color (WB, Saturation)
  and Effects (Clarity, Dehaze) with the rest absent, not dimmed.
- **Video editor: no crop frame over the player.** The Crop group's aspect
  chips and Angle slider work on a movie, but nothing draws the crop over
  the player — `VideoGrader.composition(cropped:)` defaults to FALSE for
  exactly that reason, the player shows the whole movie and the hint under
  the chips ends "· shown on export" (`cropNote`). The job is
  `CropFrameOverlay` over the player (the viewer's `cropBinding` +
  `cropEditing` arbitration, `imagePane`'s gesture masks), centring the
  player inside the iPad floating layout's 48 pt inset while Crop is open
  as the viewer does, and then dropping the note. Until then a cropped
  movie is only ever seen cropped in the motion preview and the export.
- **The Mac video editor auto-plays on open** — the transport showed the
  pause glyph as soon as `LL_EDITOR=video` landed (`mac-video-light.png`).
  Decide whether the editor should open playing; the photo editor's
  timeline opens parked.
- **Hook fidelity for the mirrors** (`PhotoViewerView.applyKeyframeHook`,
  `applySectionsHook`; the same two in `VideoEditorView`):
  `LL_KEYFRAMES=sunset` parks the playhead at 30 % unsnapped, while the
  iPad keyframed mirror is drawn in the boards' snapped state (52 %,
  1:09:41) — a value for the snapped state would make that screenshot match
  one-to-one; the hook also keyframes `shadows` and `vibrance`, so all
  three Light chips carry diamonds where the boards mark Exposure,
  Highlights and Temp only. `LL_EDITOR=latest` and `LL_VIEWER=1` may not
  resolve to the same "largest interval shoot" (the iPhone landscape
  capture opened a different project from the portrait runs). And
  `applySectionsHook`'s doc comment still says the band suffix is "parsed
  and dropped" — it has been honoured (`initialBand`) since the review's
  fix stage.
- **A preset tap still drops the owned white.** `applyPresetValues` now
  re-attaches the crop and the rotation (review fix, 2026-09-13) but not
  `whiteMired` / `whiteTint` — pre-existing, outside the review's
  findings, and worth the same treatment: a preset is a look, a white is a
  correction.
- **Smaller, from the stage reports.** The Mixer pad and its band slider
  fire no `onFieldEditing` (band values are not `PhotoAdjustmentField`s),
  so a mixer edit is persisted only by the editors' 2 s safety net and
  never floats the loupe — as the old mixer rows behaved; a band-level
  editing callback would close it. `gradeToken` keeps the crop, so at 1:1 a
  crop drag re-keys the detail patch and the loupe although both render
  uncropped — drop the crop from the token if the extra full-resolution
  renders show. `PhotoAdjustmentsPanel.isNeutral` is asked for every group
  on every body pass (`nonNeutralGroups`) — cheap today; memoise the group
  bar's dots first if the Presets tiles' re-render on scrub ever hurts.

Already listed above as their own jobs, and part of the same redesign:
*Post-crop vignette centring*, *Crop through the Adjust screen* (the
`AdjustPreviewLevel` crop twin and the reframe composed with the crop) and
*Time-slice poster fast path ignores the project crop*.

### Editor controls redesign — device verification owed

**Raised:** 2026-09-13 (stages B–D and the review's fix stage could only
compile, screenshot or drive by MCP taps, which are too slow to form a
double-tap) · **Size:** one session on an iPhone and an iPad, plus a Mac
run · owner: the `/run-letslapse` skill on a physical device

Everything here compiles and was seen on the simulators; none of it has
felt a finger:

- **Gestures.** `XYPad`, `GradientTrackSlider` and `CropFrameOverlay` attach
  their drags as `.highPriorityGesture` (so the `.page` `TabView` of a
  multi-frame project no longer steals a horizontal move) with the reset as
  a trailing `.simultaneousGesture(TapGesture(count: 2))`. Confirm on a
  device that the double-tap still resets both fields, that a crop
  corner / body drag and the crop pinch work with the pane's own pan and
  magnify standing down (`cropEditing`, and the magnify mask while Crop is
  open), and that paging between frames still works with a pad on screen.
- **A movie on the touch layouts.** The phone (2a / 6a) and iPad floating
  (5a / 6b) layouts of `VideoEditorView` were code-mirrored from the photo
  editor and never seen with a movie: `LL_EDITOR=video` stops at the
  project detail on iOS. Two things to look at: AVKit's bottom-anchored
  transport sits under the phone's foot stack (the strip's play / scrub is
  the transport there — if it reads wrong, inset the player by the foot
  height the way the viewer's `EditorFootHeightKey` does), and a portrait
  movie runs under the foot exactly as a tall photo does.
- **A cropped mixed-resolution ramp shoot through export.** The review's
  canvas-box change (`runsCanvasPass` / `cropCanvas` nil when a project
  crop exists and no canvas was chosen; `SegmentNormalization.canvas`
  optional) compiles and follows the cropper's existing nil-canvas body,
  but no cropped ramp shoot was rendered end to end.
- **The mirrors' own captures.** `iPadOS/project-photo.viewer.landscape.svg`
  is drawn from `floatingPictureFrame`'s rule, not a screenshot — the iPad
  session had no PHOTO capture (`LL_EDITOR=<uuid> LL_SECTIONS=light:expcon`
  on one); the iOS `project-photo.viewer.portrait.svg` /
  `.landscape.svg` are derived from interval captures minus the card and
  strip — a `LL_VIEWER=1` run over a photo project confirms them;
  `macOS/photo-viewer.mixer.svg` was drawn from the card idiom without a
  Mixer capture (`LL_EDITOR=latest LL_KEYFRAMES=sunset LL_MIXER=demo
  LL_SECTIONS=color:mixer:orange`). The Mac captures are 1× (the window sat
  on a non-retina display at 1440×1125 pt; light appearance forced per
  process with `-NSRequiresAquaSystemAppearance YES`) — re-capture on the
  retina display at the 1000×720 default if pixel-exact comparison is
  wanted. iPad simulator rotation: Cmd-L did nothing and the
  brightness-strip heuristic misdetects the dark editor; the recipe that
  worked is the Simulator's Device ▸ Rotate Left menu click, the window
  size as the check (1052×807 = landscape) and `sips -r 90` on the native
  buffer.

### Server as the source of truth — sync-ready records (Part 3 of the data-model audit)

**Detail:** [data-model-server-portability-2026-09-12.md](data-model-server-portability-2026-09-12.md) ·
**Raised:** 2026-09-12 (Steven: a Lightroom alternative with its own cloud;
records canonical on the server, originals moving between devices, previews
everywhere) · **AUDIT DONE 2026-09-12, no implementation** · large; the client
half (phases 1–5) precedes any server

Verdict: today's model cannot sync (no cross-device id, no revisions, delete =
folder removal, path-keyed thumbnails); the Parts 1–2 model can, with five
additions — revisions + tombstones on every edit-class record, a per-device
NDJSON change journal behind ONE `apply(change)` funnel (the 35 persist sites),
asset keys `(originID, fileName)` + SHA-256 content hash, presence tiers
original / proxy / preview per device, and a class for every store (capture
fact · edit · derived · cache · device state). One metadata edit moves a few
hundred bytes: journal line → server revision + feed → each client rewrites
one project's asset record and one index row; no media, renders or caches.
Two brief constraints change and are listed as Steven's decisions: per-field
last-writer-wins for metadata/grades with a server lease only for structural
edits; server canonical for records, client canonical for the bytes it holds.
Also: `metadata.json` + `assets.ndjson` per project, folder = `originID` for
synced projects, the LAN transfer kept as the originals transport, and a
journal-replay test that reproduces the materialised files byte for byte.

**Decisions taken 2026-09-12 (Part 3 §10):** conflicts = per-field LWW + lease
for structural edits; the server owns originals once a device is signed in,
devices hold storage-sized leases and evict to previews only after the server
confirms the bytes by hash; folder = originID for server-arrived projects only,
existing folders never renamed; previews made by the last device to edit
(needs an original or proxy); Lightroom retired after a verified one-time
migration with its folders pinned until then; accounts = Laravel auth (Sign in
with Apple + email), offline use allowed, one account per device, sign-out
refused until originals are confirmed, plain quota, sharing in v2. **Build
order (§12):** local phases 1–5 first, server-ready but standalone; the server
is milestone 6. **Phase 1 spec written 2026-09-12:**
[data-model-phase1-spec-2026-09-12.md](data-model-phase1-spec-2026-09-12.md)
— twelve work items (`lapse audit` first, then identity + manifest v4 as a
JSON-level migration in the Kit, one version-gated persister, the
undecodable-manifest guard, tombstones + `Projects/.trash/`, revision stamps,
whole-file SHA-256 into per-project `assets.ndjson`, project id minted at run
start so `capture_log.json.sessionID` = origin id, the experiment log as NDJSON),
with Kit tests and a before/after audit on both real libraries.

**Milestone 1 landed 2026-09-13** (W1 + W5 + the Part 2 §4 metadata import as a
vertical slice; commits from 7fd0a0a): `lapse audit <root> [--json] [--plist]`
reproduces Part 1 Appendix A on `/Volumes/letslapse` (3 orphan folders, 1 record
over an empty folder, 7 unlisted renders, 77 `.json` names; reports saved in
`docs/data-model-audit-reports/`); `ProjectFileRegistry` in the Kit is the one
table of per-project files and `ProjectArchive.transferableFiles/Subfolders`
derive from it; per-project `assets.ndjson` (bytes, whole-file SHA-256,
`imported` + `edited` metadata layers, per-field `editedAt`) written at
registration and by the idle-only, resumable launch backfill (`AssetRecordStore`
— pauses on thermal serious, low power or a busy library), plus `metadata.json`
for the project-level record; `MetadataFieldMap` (JSON key ↔ XMP path ↔ IIM ↔
ImageIO) read through `MetadataReader` (sidecar over embedded XMP over IIM/Exif);
tags are keywords (`sceneTags` stays as the searchable cache, seeded from the
files); the Gallery panel's INFO and METADATA groups with from-file / edited-here
markers, revert, and a Whole project / This frame scope for interval shoots;
`lapse metadata <image>` headless. Verified on the Mac app, the iPhone 16 Pro
and iPad Pro simulators with the four Part 2 §2 files. **Signed off and
mirrored 2026-09-13** (Steven: "Milestone 1 looks good", then design-sync the
same day): the panel is ONE set of shared components —
`docs/design/components/metadata-scope.*`, `metadata-info.*`, `metadata-fields.*`
and `tag-field.imported.*` (components/README.md "Metadata record") — placed by
macOS `gallery.svg` (interval, at rest), `gallery.metadata.svg` (the imported
photo), `gallery.tags.svg` (scrolled to Keywords, picker open) and iOS
`gallery.preview.portrait.svg` (the iPhone sheet); the iPad row leans on the Mac
files. Found while drawing: a project tagged before the records existed showed an
empty Keywords row (the manifest's `sceneTags` were never a layer) — fixed the
same day, they read as "edited here" until the first edit writes them into the
record. **Owed from M1:** metadata
EXPORT (record → XMP packet in JPEG/HEIC/TIFF/DNG exports and `.xmp` beside
raws, through the same table); the "Copy contact block from…" convenience
(Part 2 §7); QuickTime metadata for video imports (Part 2 §9.2); the
`lapse import-lightroom` tool.

**Milestone 2 landed 2026-09-13** (commits 71ae326 → d866dfc, one per work
item): W2 `DeviceIdentity` (`letslapse.deviceID`, Appendix B row 84); W3
`originID` / `originDeviceID` / `derivedFromOriginID` with duplicate detection
by origin (a crafted second-hop archive is caught) and `PTProjectInfo.originID`;
W4 `ManifestMigrations` step 4 on the JSON before decode (verified on a copy of
the Mac manifest: schema 4, `.json` names 77 → 0, originID 256/256, four clone
links; `registerSequenceCapture` no longer lists `sequence.json`, installs strip
`.json` names); W6 `LibraryPersister` + Kit `VersionGate` (one queue, older
snapshots dropped, flush on terminate/background); W7 the set-aside
`library.json.unreadable-<stamp>` + refused writes + banner; W9 tombstones,
`Projects/.trash/`, launch sweep, 30-day purge, Settings ▸ Storage Trash line +
Empty trash; W8 `revision`/`modifiedAt`/`modifiedBy` on all three record types
+ `editedBy` per field on the asset records; W10 the run's project id minted at
start (staging folder, `capture_start.projectID`, blend `sessionID`, experiment
header `originID`, registration keeps it); W11 `NDJSONWriter` + the `.ndjson`
experiment log with the document written once at finish, logs pruned to 50; W12
`.jobs/` scratch with relative paths and removal at completion, branded
`LetsLapse-Models`, `.gps-backup` sweep. DEBUG hooks added: `LL_IMPORT_ARCHIVE`,
`LL_EXPORT_ARCHIVE`, `LL_DELETE`. **On-device checks done 2026-09-13** on
Steven's iPhone 16 Pro (Release build he installed; driven over the remote
link with `shoot.py`, evidence pulled with `devicectl … copy from`): **W10 ✓** —
after a 60 s Basic interval run (2 s, 5-frame blend, 30 outputs) the project
`EB0F1B6A` has `capture_log.json.sessionID == capture.id == originID`, its
`originDeviceID` is the id the launch printed, no `.json` names, and its 30
assets were hashed + read at registration within 0.4 s; a run killed at
window 13 left an orphan `CaptureLogs/capture-C449EE1E….log` whose
`capture_start.projectID` (`F9A1AFA7…`) names both its staging folder
`tmp/liveblend-F9A1AFA7…` (13 frames) and its experiment log's `originID`.
**W11 ✓** — the finished run's `liveblend-…150123.ndjson` (header + 30 outputs
+ summary) rebuilds its `.json` document field-for-field; the killed run's
`liveblend-…150515.ndjson` is 14 parseable lines (header + 13 outputs), ends
on a newline, and has no `.json` — exactly the shape a crash leaves. **W5's
thermal pause was NOT exercised:** the phone's library is fully recorded, so
there is nothing left for a backfill to pause on, and heating the device on
purpose is a bench session of its own; the pause loop also fires on "library
busy", which the registration path (never paused) was verified around. Still
owed: the Mac → iPhone → Mac transfer round trip (the archive
path was verified; the transfer shares the installer); the ten
`.hasSuffix(".json")` filters come out one release after W4; the Phase 1 §5
after-audit on both real libraries once a build with the backfill has run
against them (the Mac volume was audited unchanged after M1 — no build ran
against it). The W7 banner and the Settings ▸ Storage Trash row were mirrored

**Phase 2 landed 2026-09-13** (commits 40fcbb1 → 864a637, one per work item):
W1 every persist also writes `Projects/<id>/project.json` (`ProjectDocument`,
format 2, ISO-8601 to the millisecond, slashes unescaped) — `ProjectDocumentWriter`
on the persister's queue rewrites only the documents that differ from the last
written, a tombstoned project's document follows its folder into `.trash`, the
one-time launch pass (`reconcileDocuments`) brought 258 documents up in 0.07 s and
confirms them in 0.03 s on the next launch; `project.json` is registered in
`ProjectFileRegistry` (kept out of `travellingRootFiles` because the installer
reads and re-keys it). W2 `lapse audit --rebuild-index` reconstructs the manifest
from the documents (live + `.trash`) and diffs it in canonical form; `lapse
project-diff` for two documents. W3 export and transfer send the on-disk document
after one `persistAndWait`; the `.lapse` round trip differs only in `id`,
`importedFromID`, `addedAt` and the blend re-keying. The `ProjectArchiveManifest`
type is gone; the installer accepts formats 1 and 2. Mac → iPhone → Mac transfer
round trip still owed (needs a device install — ask first).

**Phase 3 landed 2026-09-13** (c91f8c4, fb02c62): Kit `LibraryIndex` over the
system SQLite at `<root>/Index/library.sqlite` — a cache rebuilt from every
`project.json`, `assets.ndjson` and `metadata.json` (258 projects in 0.13 s;
`verify` proves deleting it loses nothing): one row per project / blend / asset,
FTS5 over names, titles, captions, keywords, tags, elements, creator, place and
camera; `projects(query)` pages by capture / added / edit / size / name with
kind, scanner, chip-tag and text filters; `search`, `tagCounts`. The app keeps it
current (document writes upsert, asset-record writes re-index once per job, a
fresh database is rebuilt at launch, a stale row re-indexed by file date) and
`lapse index <root>` reads or rebuilds it headless. **Still open from Phase 3 —
the read-side switch:** the grids and the Projects search still render from
`AppModel.captures` / `SceneQuery` (substring matching). Making `captures` a
window over `LibraryIndex.projects(query)` and the search FTS-backed is a UI
milestone of its own: the seams are `ProjectsView` (sort + `CaptureFilter` +
`SceneQuery` → one `ProjectQuery`), `GalleryView.sortedCaptures`, the transfer
picker, and every `captures.first { $0.id == … }` lookup that would become
`project(id:)` + a document read; FTS prefix matching changes what a typed word
finds, so it needs Steven's call and a design pass on the search field.

**Phase 4 landed 2026-09-13** (78becec, 7af6901, 70a4f6f): `Collections/
collections.json` (every collection, tombstoned included) so a manifest rebuilt
from the folders keeps them; the W7 dead end became a repair — an undecodable
`library.json` is set aside AND rebuilt from the documents, the library carries
on, the banner tells the story (a manifest with one capture's `kind` corrupted
came back with all 258 records, 140 blends and the collection); launch
reconciliation from folders — a UUID folder with no record is adopted from its
own document (live even when the document is tombstoned: a folder dragged out of
`.trash` is a folder someone wants back), a folder with media but no document is
registered as "Recovered · <id>", an empty folder and a record without a folder
are logged; `Projects/.lock` on macOS (pid, host, build, heartbeat) — a second
instance opens read-only with the banner, a dead holder is taken over — plus a
foreground check that `library.json` was not written by something else; `.lapse`
archives unpack under `Incoming/` so installs are renames on a custom root. The
`LibraryNoticeBanner` now has three stories — **SVG mirrors for the rebuilt and
read-only stories owed after sign-off**. **The first launch of this build against
`/Volumes/letslapse` will adopt the 3 orphan folders (44623568, 5968F261,
894519E4) as "Recovered" projects** — keep or trash them from the list.

**`lapse import-lightroom` landed 2026-09-13** (a16b242) — see the entry below.
**Handover brief for the switch (documents as the truth, SQLite as the index,
`library.json` retired) written 2026-09-13:**
[data-model-switch-brief-2026-09-13.md](data-model-switch-brief-2026-09-13.md)
— the evidence that the ground is ready, the reading order, the five
milestones (M1 truth flips → M2 read side over the index → M3 no arrays → M4
retire `library.json` → M5 the `apply(change)` funnel and journal) with their
acceptance tests, the rules, the recipes, the traps and the decisions to take.
Owed across the programme: the device checks from M2; the transfer round trip;
the `.hasSuffix(".json")` filters (one release after W4 — not yet); the iPhone
library's after-audit (the Mac volume's is in `docs/data-model-audit-reports/
mac-after-backfill-2026-09-13.txt`: hash coverage 100 %, `.json` names 0,
origins 258/258). One pre-existing Kit test fails unrelated to this work:
`ShapeDetectionModeTests.testExternalEnginesKnowTheirRigDetector` (a set-order
assertion in the shape-detection area).
2026-09-13 after sign-off: `components/library-banner.unreadable.*` placed by
iOS `create-home.library-unreadable.portrait.svg`, and iOS
`settings.storage.portrait.svg` (the Mac shares both — INDEX rows say how).
**2026-09-13, first launch over the real library:** the backfill's hash loop
kept every 1 MB chunk in an undrained autorelease pool (`FileHandle.read`), put
the Mac into swap in six seconds and died on a 2315-frame DNG project; fixed in
8a63c4c (POSIX reads, a pool per file, the backfill on its own queue so an
import's records land at once, the decide-walk off the main actor).

**M1 landed 2026-09-14 — the truth flips** (538dbb1 the Kit, 77116f1 the app;
report `data-model-audit-reports/scratch-m1-switch-2026-09-14.txt`): the app
loads every `Projects/<id>/project.json` (live and `.trash`, one strict decode
each — `App/LibraryDocumentLoader.swift`) plus `Collections/collections.json`
and no longer decodes `library.json`; the persister writes the documents first
and `library.json` after them as a generated compatibility export marked
`"generated": true` (Kit `LibraryExportFormat`; `lapse audit` reports it as
such and lists the kept copies; `--rebuild-index --out` marks its output too).
A missing, unreadable or pre-switch export — or one whose ids no longer match
the documents — is regenerated at the end of the launch; the first launch that
meets a manifest without the marker keeps it as
`library.json.pre-switch-<stamp>`. Rules: a document under `Projects/` is live
whatever its tombstone says, one under `.trash/` is deleted (stamped if
undated); an undecodable document is reported, left byte-for-byte alone and
kept out of the folder reconciliation; a live folder with no document takes
its record from the manifest once; a library with no documents at all
bootstraps from its manifest and flips on that launch; the loader seeds the
document writer so an adopting launch's persist writes one document (28 ms)
instead of everything (8 s). Verified on scratch roots built from the Mac
volume's manifest and 366 documents: the flip rewrites no document, reads 366
in 0.16 s, `--rebuild-index` IDENTICAL and `index --verify` CONSISTENT after
every launch, the pre-switch copy against the export differs only in a
half-millisecond `addedAt` (µs → ms) and the folder-order tie of two twins
with identical `createdAt`; a deleted export regenerates byte-identical with a
pixel-identical Projects list; a corrupt one is set aside, bannered (the
Phase 4 "rebuilt from N folders" story, unchanged copy — no SVG applies) and
regenerated; a manifest-only root bootstraps and reads IDENTICAL on launch two;
six edge faults at once behave. **Owed from M1:** the real Mac library's first
M1 launch and its read-only `lapse audit` after (this session could not point
`lapse` at the volume); the iPhone 16 Pro launch time at 518 projects (a device
install — ask first); the banner's "regenerated" wording for an unreadable
export (a copy change, with M4 when the story goes). **§9 decided 2026-09-14** (2fc20c0):
FTS prefix-per-word everywhere; the export stays one release and the Python
readers move to the index; no Recovered badge; collections stay the in-memory
document.

**M2 landed 2026-09-14 — the read side moves to the index** (spec
[data-model-m2-spec-2026-09-14.md](data-model-m2-spec-2026-09-14.md); f7eb131
the Kit's schema 2 — `category` by the app's own rules with the scanner sidecar
read once, `edited_at`, the SHAPES counts, tag labels in FTS, `Sort.edited`,
tie order turning with the sort, `projectIDs`/`categoryCounts`/`tagCounts
(excludingScans:)`; 298ff6c the list hooks `LL_FILTER` / `LL_QUERY` / `LL_CHIPS`
/ `LL_DUMP_ORDER`; 00a7513 the Projects list, Gallery and clip picker over
`ProjectListQuery` → `LibraryIndex` with `capture(id:)` per card and the arrays
kept as the fallback for a library with no index; 3fc7a85 the 56 by-id lookups
→ `capture(id:)`/`blend(id:)` and the single-project mutations through
`updateCapture(_:edited:persist:_:)`, plus `LL_APPLY_PRESET`). Report:
`data-model-audit-reports/scratch-m2-lists-2026-09-14.txt` — 36 launch-hook
cases per platform, 33 identical before and after on the Mac and the iPhone 16
Pro simulator (36/36 simulator = Mac), the three differences the search
decision's own ("idge" mid-word → 0, "13:49" a dated display title → 0,
"photo" +34 unnamed interval shoots via `originalName`); a grade settle rewrote
one document, the export and one index row. Mirrors: desc-only updates to the
three iOS `projects.*.svg` and `macOS/gallery.svg` + INDEX paragraphs (nothing
drawn changes) — **Steven's look owed**; if the field should say it searches
words, that is a design pass. **Owed from M2:** the transfer picker's "Hide
imported" still walks the arrays (M3, with `projectID(originID:)` ready in the
Kit); `refreshShapeSummaries` still runs on each Gallery visit (it now also
keeps the index's counts); the device checks. **M3 landed 2026-09-14 — no whole-library arrays** (spec
[data-model-m3-spec-2026-09-14.md](data-model-m3-spec-2026-09-14.md); d6b40e7
the Kit's whole-library queries; a5fdebc `App/ProjectStore.swift` — an LRU of
512 documents behind `capture(id:)` / `blends(for:)` / `blend(id:)`, every
write one document through `store.update` / `insert` / `remove`, the
persister per project with a `VersionGate` per id, `library.json` regenerated
from the documents at launch when stale and at quit / background rather than
per persist, `App/LibraryReconciler.swift` — the launch as one block per
folder on the persister's queue (a stat against the row, a read only when the
index does not know the document as it is on disk, M1's rules applied and
written back, an unreadable document dropped from the index, a fresh index
rebuilt whole first), the trash sweep / purge / Empty trash / `existingImport`
/ transfer catalogue / probes over the index; 283fd0a every screen off the
arrays, the pre-M2 array pipelines and `SceneQuery`'s substring matcher gone;
W4 the export's marker and record counts read from the file's last kilobyte
(`LibraryExportFormat.readTrailer`) and the lists driven by the index's rows
with one record per visible row or tile). Report:
`data-model-audit-reports/scratch-m3-arrays-2026-09-14.txt` — the walk: 366
in 0.25 s, 10,000 in 1.5 s; bootstrap, six faults, registration / grade /
delete each one document; 36/36 identical to M2 on the Mac and the simulator;
resident memory 117→140 MB (Create) and 123→183 MB (Gallery) from 366 to
10,000 projects. **Owed from M3:** the Projects tab's macOS `List` instantiates
every row eagerly (1 GB at 10k) — a paged ForEach ("lists take pages") is the
fix and a visible change past N rows, so a design call; a "Preparing the
library…" state for the one launch that rebuilds a fresh index (the lists show
the empty state for those seconds — pre-existing since M2, a design call); the
export's one-time regeneration on a big library builds a 73 MB JSON tree in
memory (M4 retires the export); `refreshShapeSummaries` still stats every
register on each Gallery visit; the real library's first launch (walk + the
schema-2 index rebuild, ~8 s on the queue) and audit; the device timing.
**M4 next** (one release after M1, by decision): stop writing the export,
retire `LibraryManifest` and the manifest-level migrations, per-document
`formatVersion` migrations, `lapse audit` over documents, the Python readers
to the index. **M4 trap (2026-09-14):** `StorageRoot.check(destination:)`
recognises a library to ADOPT by `Projects/library.json`; once the export is
gone, re-nominating `/Volumes/letslapse` would be offered as a *move* — a
431 GB copy onto the internal disk. Teach `check` that a `Projects/` folder
holding documents is a library BEFORE `library.json` stops being written
(the PicPlace v2 plan's §7 records it too). **M5:** the `apply(change)` funnel and the journal —
`updateCapture` / `store.update` is its seed.

### Asset metadata (IPTC Core), the index at scale, and the Lightroom catalogue

**Detail:** [data-model-scale-and-metadata-2026-09-12.md](data-model-scale-and-metadata-2026-09-12.md)
(Part 2 of the data-model audit) · **Raised:** 2026-09-12 (Steven) · **AUDIT
DONE 2026-09-12, no implementation** · large (metadata + panel + index + import
tool), with a design-first pass owed for the Gallery panel

Steven's brief: user-editable metadata in the Gallery's right-hand panel
(title, caption, copyright, creator, rating, copyright status and URLs,
contact address through website), imported from files that carry it, camera
and GPS preserved; sustainability at 100k–1M projects; the Lightroom
catalogue migrated in. Findings: the field list IS IPTC Core in XMP, and every
example file's descriptive metadata already survives an import on disk but
nothing reads or shows it; the Lightroom catalogue holds 13,532 images of
which 72 % are frames of LetsLapse projects already on the volume, so
per-asset records are the migration itself; a JSON index is measured fine to
~10k projects and fails on a phone by 100k (367 MB resident) and on the Mac by
1M (4.4 s decode, 2 GB), while SQLite answers everything in < 5 ms at 1M.
Recommendation: per-asset `metadata.json` with an `imported` and an `edited`
layer and one XMP mapping table in the Kit; tags become keywords; the index
becomes SQLite (a rebuildable cache — the truth stays in per-project JSON);
`Projects/` stays flat because Lightroom's root folders point into it; a
read-only `lapse import-lightroom` tool that attaches per-frame metadata to
existing projects and creates Photo projects for the ~3,800 standalone images.
**2026-09-13:** the metadata half shipped as Milestone 1 of the Phase 1 work
(see the entry above) — per-asset lines in `assets.ndjson` + `metadata.json`,
the mapping table, the reader, the panel. **Later the same day:** the SQLite
index shipped as Phase 3 (Kit `LibraryIndex`, `lapse index`; the app's read-side
switch to paged queries is the open half — see the entry above) and the
Lightroom tool as `lapse import-lightroom <catalog> --library <root> [--dry-run]
[--limit N] [--force]` (commit a16b242): read-only and `immutable` on the
catalogue; frames inside `Projects/<id>/source/` get the catalogue's rating,
caption, copyright, creator, place, keywords, capture time, camera and exposure
as their `imported` layer over the file's own (a person's `edited` layer is never
touched); every other still or movie becomes a project folder holding a COPY of
the file plus its record, `metadata.json` and a `project.json` (develop settings
→ the whole-picture grade through `LightroomImport`, keywords → tags) that the
app adopts at its next launch; collections become a keyword each; the pinned
projects and every action go to `<root>/Lightroom/migration.ndjson`, which makes
a re-run idempotent; it refuses while the Mac app holds the library's lock. Four
Kit tests over a synthetic catalogue with Lightroom's own table names. **Not yet
run on the real catalogue** — by instruction it was not opened this session;
the run is Steven's: `--dry-run` first (it lists the root folders and which
LetsLapse projects they are), then `--limit 20` as a trial, then the whole
thing with the Mac app quit, then a launch to adopt the created projects and
`lapse audit --rebuild-index` / `lapse index --verify` after. Part 2 §6's
verification (per-root counts, the four example files, an export read back
through ImageIO and Lightroom) is owed with that run; metadata EXPORT (record →
XMP in exports) is still not built, so the last of those cannot pass yet.

### Shape-mation · Match, Sort and Timing — shipped 2026-09-11, owed follow-ups

**Raised:** 2026-09-11 · **Size:** small (what is left)

Designed in the morning (signed off), built in the afternoon — code from the
mirrors. Kit: `ShapeMatch` (per-family strictness, oval ratio/angle,
rectangle aspect class + orientation), `DetectedShape.rectifiedAspect` from
the register's new `Representative.horizontalFieldOfView` (Zhang–He via
`NormalizedQuad.rectifiedAspectRatio`; `family` now judges the effective
aspect), `ShapemationTiming` (fps 24/25/30/50/60, holds in seconds or frames,
ramp start → middle? → end interpolated on exact anchors, whole frames per
photo), `ShapemationSort` (share of the frame), the plan's per-family
transforms (circles un-tilted, ovals turned level, quads placed by homography
onto the class rectangle), per-item holds in the renderer; 8 tests. App: the
Match and Timing steps, Sort on the projects step, the estimate on Output,
the record carries match/sort/timing; the lens reaches the register from the
shutter (`CameraController.currentHorizontalFieldOfView`, zoom-aware) and from
EXIF `FocalLenIn35mmFilm` on import; the Masks-tab save re-rectifies. A
7-photo render came out at exactly the estimate (159 frames · 6.36 s at 25).

Owed:
- **A device run** for the lens: a fresh capture's register should carry
  `horizontalFieldOfView` and its quads a `rectifiedAspect`; the Rectangle
  Match footer then reads "N of M" instead of "0 of M". The zoom-aware FOV
  (constituent's format narrowed by the crop above its switch-over factor)
  is derived, not measured — check it against a known rectangle.
- The Mac reports no field of view (`videoFieldOfView` is iOS-only), so Mac
  captures are matched as seen; imports still get EXIF.
- The oval Custom chip seeds 0.65 and steps 0.30…0.85; the rectangle Custom
  steppers run 1…32 — both unstyled Steppers for now.
- ~~The Sort's "Newest first" keeps the builder's capture order (oldest → newest
  as loaded); rename or reverse if that reads wrong in use.~~ **2026-09-19:**
  renamed `ShapemationSort.captureOrder`, "Capture order" (shapemation WP0);
  saved records still decode the old `newestFirst` value.

### Auto shape mode — shapes found live on the Photo viewfinder, recorded at capture

**Raised:** 2026-09-11 · **Size:** medium · **Status:** in build (code first, by Steven's call)

Shooting for a Shape-mation deliberately: with the capture screen in **Photo**
mode, a toggle in the shutter cluster (slot 4, where the Hand was) arms a live
shape pass on the preview tap; found ellipses and quads are traced on the
viewfinder in amber; tapping one removes it; the shutter records what is still
on screen into the new project's `shapes.json`, and a background pass on the
captured file snaps each kept shape to its full-resolution fit. Decisions taken
2026-09-11 (Steven):

- **The Hand (capture when steady) is retired everywhere.** It only ever gated a
  blended Photo burst and Bulb (`firePhotoCapture` / `fireBulbCapture`); in
  Interval and Video it toggled a flag nothing read. Blended bursts and Bulb now
  fire at once. `SteadinessMonitor` stays for the Interval tail-frame log and the
  Scanner's veto.
- **Provenance, not exclusion.** Shapes left on screen are written with
  `source: .captured`; shapes the full detector finds in the file that were never
  on screen are written as `.detected`; a photo detection that overlaps a
  dismissed live shape is dropped. Find shapes keeps captured shapes the way it
  keeps drawn ones.
- **Reset is the toggle.** Turning the button off and on again forgets every
  dismissal and re-shows everything. An undo control can come later; this is a
  field-test build first ("before true engineering focus and UX").
- **Live profile.** One contour pass per sample (dark/light alternating), 384 px,
  plus the rectangle request; one sample in flight at a time; a shape is held
  ~1 s after it was last seen so the overlay does not blink between samples.
  The on-device rate is the open measurement (Mac estimate: a full eight-pass
  sweep is 1–2 s per frame, so the sweep itself is not live).

**First field test, 2026-09-11 (16 Pro, Steven):** 25–95 ms per contour pass —
ten times faster than the estimate, the 5 Hz cap is the limit. Three things the
test found and the same day fixed: `VNDetectRectangles` reads a round coaster
as a rounded square (a spinning "cage" per circle) → an **edge-support gate**
on quads (fraction of the perimeter with an edge under it; windows 0.55–1.0,
cages 0.00–0.20, gate 0.45) plus "an ellipse beats a quad over the same
bounds"; a matte disc on a pale table is lost at contour contrast 2.0 → the
live sweep is `[1.0, 2.0]`; a tap anywhere *inside* a traced shape was a
dismiss, so a facade's windows swallowed the focus taps and the misses pinned
the lens for the 5× that followed → **dismiss is a tap on the amber line**
(22 pt corridor), the picture inside still focuses. Also: the finder is
`@Observable` so its samples re-render the overlay and not the capture body
(the stutter Steven saw), and `lapse shapes <image> [--live] [--family …]
[--sensitivity …] [--size …] [--verbose]` runs the same machine on any file
(`LAPSE_SHAPES_DEBUG=1` prints each quad's support, `=<path>.png` dumps the
edge map).

**Field-test dials (Steven's brief, 2026-09-11):** with the toggle on, three
dials join BLEND — **SHAPES** All / Circular / Rectangular, **SENSITIVITY**
High / Medium / Low, **SIZE** All / Large / Mid / Small (`ShapeSearch` in Kit:
family skips the other half of the machine — Rectangular ~2.5× cheaper;
sensitivity is the contrast sweep and the gates — Low one pass; size is a
floor/ceiling on the short edge AND the live resolution — Large 256 px, Small
512 px; the file pass looks for the same family and size at its own gates).
Steven is torn on SIZE; it stays until the field says.

**Textured circles — the edge-point pass (built 2026-09-11 afternoon).**
`EdgeCircleDetector` in Kit: Sobel (vDSP) → percentile threshold + thinning →
gradient-direction Hough (both signs, every radius) → vImage max-filter peaks
→ per-centre radius histogram of *radial* edge points → support (share of
2πr), coverage (36 bins, filled from 40 % of the rim's own median bin) and
largest angular gap ≤ 6 bins (an arch has 18) → Halir–Flusser fit on the rim's
points. Accepted rims claim their edge points; the tracer's ellipses claim
theirs first (a marble coaster's veins + a third of its rim read as a circle
otherwise). Finds the facade medallion live (0.68 support at 384 px) and in
the file; 7 ms in release, ~50 ms in a Debug build after the hot loops went
through unsafe buffers. Synthetic sunburst + arch test pins it. Known: one
0.36 phantom on the marble coaster's bevel in the file pass (`.detected`).

**Performance regression found by Steven's 13:21 recording:** the viewfinder
ran at a steady 8.3 fps with the toggle on (30 fps in the 09:24 recording).
Cause: the tap only spaced sample *starts* 200 ms apart, so once a Debug-build
sample (4 contour passes + Hough at -Onone) outgrew that, the tap queue ran
back-to-back at `.userInitiated` and iOS throttled the camera. Fix: a
duty-cycle governor in `ShapeFrameTap` (rest ≥ 1.5× the sample's own time),
`.utility` QoS, and a log-only `systemPressureState` observer while the tap is
attached (`shapes: camera pressure …`). Also the SENSITIVITY menu pulsed while
open — the documented UIMenu-cross-fades-on-re-render trap — fixed by making
each dial its own `Equatable` view with `.equatable()` like BLEND.
**Verified on the phone the same afternoon — and the 8 fps had a different
cause than first thought.** The tap now logs the camera's own period from the
frames' presentation timestamps: the tele ran at exactly 10 fps because the
app remembers a per-lens frame rate (`captureSettings.…Telephoto…frameRate =
10`, an Interval acquisition rate) and applied it to Photo mode's viewfinder;
the wide ran at 25. Fix: `CameraController.setPhotoViewfinder` — Photo mode's
viewfinder asks for the format's own rate (≤ 30) and never persists it
(`photo viewfinder: 30.0 fps (stored 10)`); this also stops the ISP using
100 ms exposures that blurred every rim at 5×. Two more bugs the same run
found: tracks expired (0.8 s hold) faster than a slow sample cadence could
confirm them — hold and the sightings-to-show now follow the measured sample
period; and a shutter with nothing kept skipped the file pass entirely — every
shutter with the toggle on now runs it (the 15:01 photo: `0 kept, 1 found in
the file, register 0 captured + 1 detected`). A window pane with curtain folds
read as a circle (four tangent clusters, four ~40° holes) → at most two holes
wider than 30° around a rim. Tap-to-focus: a tap whose hunt never began is left
on continuous auto-focus instead of pinned where it was. **Field-test with a
Release build**: Debug samples were 200–1000 ms (`-Onone` Kit) and heated the
phone to `camera pressure serious`; Release samples are 35–50 ms at 5 Hz on the
same scene (`xcodebuild … -configuration Release -derivedDataPath <scratch>`).

**Field-test intelligence (2026-09-11, Steven from the street: "the more that
we log, the more that we can know has a good strike ratio").** Every capture
made with the toggle on now writes a `viewfinder` block into its
`shapes.json` — `ViewfinderTrail`: the dials, the lens, samples landed and
samples that found anything, kept/dismissed, and `ShapeDetector.Diagnostics`
for the live pass's last sample and for the file pass: counts (quads offered,
contours, fits, rim peaks, ms) plus the 24 nearest-miss refusals with the
gate each failed ("residual 0.093 > 0.080", "rim support 0.29 < 0.35", "4 wide
holes in the rim > 2"). Written even when nothing was found — a viewfinder
that was on and never sampled records that too. Read it back with
`lapse shapes <project>/source/frame-00001.jpg --trail` (and `--verbose` to
re-run any profile on the file with the same explanations). The console
logs the last sample's refusals when a sample finds nothing, and the file
pass's when it does. Owed: the clock-dial miss from the street (5×,
All/High/All) — pull the log and the photo, run `--trail`, tune from it.

**Review of the 37 "Shape testing" shots (2026-09-11 evening, Mac library, read
only).** Provenance: 20 registers with `captured` shapes (toggle on), 11
`detected`-only (Find shapes / the file pass), 6 empty; no `manual` shapes in
the Mac copies. Today's file pass finds the main round target in ~26 of the
30 pictures that have one (medallions ×3, rose windows, round signs, manholes,
the wheel, the doorbell, the oval window, the camera lens); of the 50 shapes
kept on the viewfinder only 17 (34 %) are confirmed by the file pass — the
live 384 px pass is generous and the 5 s hold keeps skewed quads (cobbles,
building corners) that a person did not tap away; the older Find-shapes
registers' extras confirm at 57 %. Explained misses (from `--verbose`): the
Bohemia sign's rim is broken by its bracket ("rim gap 70° > 60°"), the small
no-parking sign at 1/8 frame has 0.24–0.26 support (< 0.35; SIZE Small would
look at 512 px), the valve's ellipse residual is 0.056 (> Medium's 0.040,
< High's 0.06), the clock dial is found on the still by the live profile but
was never sampled at 5× in the street (the trail will say why next time).
False-positive classes: tram windscreens (an arc + roofline), building corner
+ sky, cobble rings, the yellow doorbell box read as circles. **A rim-polarity
gate was tried and rejected** (share of rim points whose gradient agrees on
which side is brighter): real rims score 0.50–0.79 (stone relief lit from one
side, a black lens with a bright ring, signs with a dark border) and the false
ones 0.52–0.72 — no threshold separates them; reverted.

**Photo captures now write `capture_log.json` (2026-09-11 evening, Steven:
"a lot more information is captured in interval shoots, but not in photo
shoots").** The plain still path (Photo one-shot/burst/Bulb and unblended
Interval) writes the same session document the blend pipelines always did,
with a new `conditions` block on every path: the stop ("5×") and whether it is
optical / sensor-crop / digital-2x, the physical lens, zoom and crop relative
to that lens (the wide at 2×, the tele at 10×), field of view and 35 mm
equivalent, format (jpeg / jpeg-flat / dng), thermal state at the shutter and
at the end, camera pressure, battery, low-power, focus mode + tap pin + lens
position, exposure mode/lock, stabilisation, pose, app/OS, and the shape dials
when the toggle was on; `frames[]` carry each still's own EXIF (ISO, shutter,
aperture, EV). **Capture Flat used to strip the camera EXIF** (the re-encode
wrote orientation + GPS only — every flat shot in the review has no lens,
focal length, ISO or shutter): EXIF/TIFF/ExifAux/MakerApple now ride through.
`lapse shapes --trail` prints the conditions; `tools/shape_field_report.py
<projects> [--tag "Shape testing"]` joins register + trail + conditions + a
fresh pass per shot and groups strike ratios by stop, lens kind, format,
thermal, pressure, dials and focus — the tool the next field shoot is read
with. Note iOS gives a thermal *state*, never a temperature.

Owed after the field test: design mirrors (the six `shutter-cluster.photo-*`
component states lose the Hand and gain the shapes glyph; `capture-photo.shapes`
mirrors in both orientations with the three dials; the idle Interval/Video
cluster states lose slot 4; INDEX rows ⏳), an undo for a dismissed shape, the
Mac's Photo mode (the tap is not iOS-gated and it compiles, but only the iPhone
is verified — the Mac takes the fitted fallback mapping since
`CameraController.previewLayer` is iOS-only), persisting dismissals into the
register so a later Find shapes run does not resurrect them, and a control run
for the 5× blur with the toggle off (focus-tap, then 5×) to confirm it is the
existing lens-pin-survives-a-lens-switch behaviour.

### Shape register schema v2 — adopt the benchmark's run blocks in the app

**Raised:** 2026-09-11 · **Size:** medium

The offline benchmark (`tools/shapebench`, brief and findings in
`docs/shape-benchmark/`) writes one file per project in schema v2: `{ schemaVersion: 2,
projectId, runs: [ { detectorId, detectorVersion, paramsHash, params, runAt, durationMs,
assets: [ { assetId, frameWidth, frameHeight, shapes: [ … ] } ] } ] }` — shapes carry
primitive/subclass (rectangle/square, ellipse/circle), centre, extentRatio + sizeBand,
aspectRatio ≥ 1, orientationDeg in [0,180), vertices or axes, confidence, and the §3
rule figures. Runs are keyed by detectorId + detectorVersion + paramsHash; "already
analysed" means that key already ran; nothing is ever flushed. The rig's
`work/results/<id>.json` files are shaped to drop into `<project>/shapes.json` the day
`ShapeRegister` learns v2: decode `runs[]`, migrate a v1 register into an
`apple-vision-register` block with per-shape provenance (captured/detected/manual), key
the Find shapes skip (`ShapeFinder.swift`, today `existing.isAnalysed`) on the run key,
map the SHAPES/SENSITIVITY/SIZE dials onto the §3 bands and thresholds, and keep the
Masks tab, Gallery SHAPES rows and the Shape-mation builder reading one chosen run
(a "which run" choice on Find shapes needs its two SVG mirrors updated). **The decision landed
2026-09-11 evening** (`docs/shape-benchmark/report.md`): no ranking layer — the §3 rules + size
floor accept a median of 2 shapes per picture; the gap is recall (57 % for the geometric
reference, 19 % for the shipped Find-shapes pass against 68 hand labels), on ornate rims and nested
shapes. **2026-09-12: the reference's proposal maps are ported into the still-photo pass**
(`Kit/…/Shapes/RegionProposals.swift`, on by default in the file profile, off live): with the
floor at 0.10 of the short edge and the **flat nest policy** (decided 2026-09-12: every member is
a shape, Shape-mation takes the biggest — merging is near-identical only, `sameShapeIoU` 0.9) the
Kit passes the reference: on the completed 37-picture / 153-label set 72 hits against the
reference's 66 (recall 47 % vs 43 %, precision 52 % vs 61 %). SIZE = All's file floor is 0.10
of the short edge (decided 2026-09-12). Run in the Mac app (Find shapes over the 37): 19 % → 46 % of the labels in the
registers themselves. Next: bump `currentDetectorVersion` (Find shapes re-analyses older
registers — 199 in the Mac library carry version 1), a phone run (time, heat), then this
adoption.


### Shape-mation — from spike to feature: timing, accuracy, design mirrors, collections

**Raised:** 2026-09-10 · **Size:** medium

The spike (`tools/shapeseq`, findings in `docs/shape-sequence-spike/report.md`)
became a product spike the same day: Create ▸ *Create Shape-mation* opens a
sheet with **Find shapes** (one representative picture per project through
`ShapeDetector` → `shapes.json`, only projects without a register), **Create
shape slideshow** (family → projects and the instance in each → mode → output
size from the picked pictures → render) and **List Shape-mations** (play, share,
delete; videos in `<root>/Shapemations/`). Kit: `Shapes/` (geometry, fit,
detector, register, `ShapemationPlan` + renderer, unit-tested). Verified on the
Mac and the iPhone simulator against a 13-project scratch library (registers
identical on both); 1 s per photo, hard cuts, no rotation for circles.

- **Design mirrors drawn 2026-09-11** (code first by Steven's call, mirrored the
  next morning from the iPhone 16 Pro simulator and the Mac Debug build): the
  Shape-mation screens (`docs/design/iOS/shapemation*.portrait.svg`, nine files,
  referenced from the macOS/iPadOS rows), the Masks tab's `photo-viewer.masks.svg`
  (macOS, refreshed: three rail tabs, **＋ Shape** in the toolbar, the **Shapes**
  card under the mask detail card) plus `photo-viewer.masks.shape.svg` (a register
  shape selected: amber handles, the shape detail card with name, caption, Use as
  Radial mask, Remove), the Gallery sidebar SHAPES section in all three Mac gallery
  mirrors and the new iPhone `gallery.library-sheet.portrait.svg`. Still undrawn,
  🟡 Planned in the INDEX files: the Find-shapes progress card and the builder's
  rendering card (both finish before a screenshot can land; a hook to freeze them
  would fix that), and the Masks tab on iOS (no iOS photo-viewer mirrors exist yet).
  `LL_SHAPETOOL=ellipse|rect|square` arms the shape tool; `LL_SHAPES=…` lights
  Gallery rows.
- **Small things the mirror pass saw in the shipped screens** (reported by the
  drawing agents, none fixed): tapping *All Collections* in the iPhone Library
  sheet switches the tab underneath but never dismisses the sheet; the builder's
  Mode summary says "Canvas 3949×4032" while Output and the record say
  "3948×4032" (two roundings of one width); the family card draws a hairline
  after its last row; the Find-shapes paragraph will re-wrap on a 393 pt phone
  (its first line is 335 pt wide against 329 available); Find shapes backs to
  "Shape-mation" while the list backs to "Back" (the long title leaves no room);
  `LibraryFilterRow` fixes the symbol's width but not its height, so rows with a
  tall symbol run 1–2 pt taller. Also the iPhone 16 Pro simulator is 402×874 pt,
  not the README's 393×852 canvas, and the app's tab-presented sheets land at
  safe-top + 10 (69 on the canvas) where the older design-first sheet mirrors draw
  56 — worth a README note and a sweep of those files.
- **Rectangle shapes as masks.** Only an ellipse can become a mask today (a Radial
  copy); a quad needs a polygon mask kind through `MaskShapeRenderer`, the
  thumbnails and the export bake.
- **Timing and logic** (Steven: "we will work on the timing and logic later"):
  per-item duration, transitions, ordering choices (chronological / by size),
  and asking for the output frame *first* so it filters which photos qualify.
- **Accuracy** (Steven: "we will optimise this"): circles that are not quite
  circles and rectangles that are not square. Known levers from the spike: the
  residual gate (0.04 here), an edge-point ellipse detector for textured dials,
  a texture gate on quad interiors (blank sky and night shadows still pass
  `VNDetectRectanglesRequest`), a `CVPixelBuffer` overload for a live viewfinder.
- **Collections** cannot hold a Shape-mation yet — they hold blended clips, not
  photo assets; adding photo-asset support is the route to putting one in a
  collection.
- **Mode 2 (crop) refuses an empty intersection** with a message rather than a
  fallback; a picker that shows the crop live would let people trim the outlier.
- **An iPad run and a device run are owed**; the Mac was verified on a Debug
  build pointed at a scratch root via `-storage.libraryRootPath`.
- **Gallery SHAPES rows (2026-09-11).** The Gallery sidebar / Library sheet lists
  Ellipse · Rectangle · Square · No Shapes under COLLECTIONS, read from each
  project's `shapes.json` (`AppModel.shapeSummaries`, `ShapeFilter`). Owed: the
  three gallery mirrors, an iPhone run of the sheet, and — if wanted — counts
  on the rows and a Circle / Oval split (the register already knows the family).

### Batch import / export between devices and the Mac library

**Raised:** 2026-09-10 · **Size:** medium

A one-off filesystem import proved the shape on 2026-09-10: 77 Photo-mode
projects shot on the iPhone 16 Pro since 2026-09-07 were pulled with
`xcrun devicectl device copy from` (whole project folders, ~909 MB) straight
into `/Volumes/letslapse/Projects/<newUUID>/` and registered by hand the way
`AppModel.installStagedProject` does — record copied verbatim, fresh `id`,
`importedFromID` = the phone's id, `addedAt` = now, `createdAt` kept — with
the Mac app quit for the `library.json` write and relaunched after. Every
file was checked against `devicectl device info files --json-output`
(recursive, with byte sizes).

**What the feature should do:** select many projects (a date range, a mode,
"everything since my last pull") on either side and move them in one job —
the network transfer (`ProjectTransferClient`) already installs a staged
tree per project, so the work is a multi-select picker over the catalogue,
a queue with per-project progress and resume, and the matching batch `.lapse`
export. The cabled fast path (USB via devicectl) is a Mac-side nicety, not
the product path.

**2026-09-18:** the picker half shipped in its smallest form — a **Select:**
menu on the device-import list (Custom · Today · Yesterday · This Week · All)
over the existing tap-order batch and Hide imported, both platforms, mirrors
redrawn, `LL_TRANSFER_LIST` stages the list with no peer. Still open: a queue
with per-project progress and **resume** (a failed pull keeps what landed and
stops), the matching batch `.lapse` export, and the same presets on the
archive door.


### Presets — the photo × preset matrix's remaining doors

**Raised:** 2026-09-08 · **Detail:**
[presets-lut-spike.md](presets-lut-spike.md) · **Size:** medium (staged)

The spike, the design pass and the code landed the same day: a *Manage
presets* row under *Interval ladders* opens the **Presets** sheet
(`App/ManagePresetsView.swift`) — a preview frame every row is rendered on,
LetsLapse / Your presets / LUTs, import of `.cube` LUTs and Lightroom preset
`.xmp`s, a preset's screen with a draggable before/after, rename, what it
changes, duplicate and delete, a LUT's screen with strength and file facts.
The Kit renders a `.cube` as the last colour operation (`CubeLUT`,
`GradeRecipe.lut`, 11 tests); a LUT preset is a `CustomPreset` at Original so
it is a chip everywhere; a graded project carries its own copy of the cube.
Verified on the iOS simulator through `LL_PRESETS=list|preset|lut|import`.

**Open, in order:**

1. **The Edit screen's LUT row** — strength per project (the LUT detail's
   footer promises it). Design first: an Effects-section row with the
   preset's name and a strength slider; `PhotoAdjustments.lut.strength`
   already renders and keyframes as a value.
2. **Use case 1 across projects** — multi-select in Projects/Gallery and a
   batch *Apply as starting point* with a progressive before/after sheet
   (spike §3, product shape 3). The state model needs nothing new.
3. **A real `.cube` through the Files picker on a physical device**, and the
   Mac app against the real library (`/Volumes/letslapse`, seven saved
   presets). The picker path is verified on the simulator (Steven's
   Teal_and_Orange.cube through Files → On My iPhone, 2026-09-08); a device
   adds iCloud Drive and third-party providers, and the share sheet's
   "Open in LetsLapse" is a separate door not built yet (a document type for
   the cube plus an `onOpenURL` branch).
4. **A Lightroom preset `.xmp` fixture** for the import (none on this Mac;
   Lightroom CC exports one from a preset's context menu) — the parser is the
   sidecar's, the mapping drops masks and says so.
5. **Used on → the filtered Projects list**, and thumbnails in the preview
   picker; both are plain counts / plain rows today.
6. **Log-input LUTs**: the amber note is there; a Capture Flat clip as the
   preview frame would let such a LUT be judged honestly.

### Lightroom parity — second pass done, controls need their sliders

**Raised:** 2026-09-07 · **Detail:**
[lightroom-parity-handover.md](lightroom-parity-handover.md) · **Size:** medium

The handover's ranked list was worked through on the evening of 2026-09-07
(see the handover's "Second pass" section for the numbers). Done: the mask
inside/outside rule verified by render; the masked stage and the shape
renderer moved into the Kit so the bench scores whole renders; Dehaze and the
HSL panel built as real controls (model, import, every render path) and the
straighten angle carried on import; two silent bench bugs fixed (the straighten
sign was inverted, and Lightroom's mask geometry is in the sensor frame).

**Open, in order:**

1. ~~**Sliders for Dehaze and HSL.**~~ Built 2026-09-08, code first at
   Steven's call: Effects has a Dehaze slider, the panel has a **Color Mixer**
   section (Hue | Saturation | Luminance picker over eight swatched band
   rows), the masked-grade card has Dehaze too. macOS mirror drawn from the
   running app (`docs/design/macOS/photo-viewer.mixer.svg`), **awaiting
   Steven's macOS review**; the iOS stacked-card mirror is still owed (the
   iOS viewer files were already stale from the Rotation section).
2. **Sky masks in the bench.** Three files carry an AI sky mask the CLI
   cannot draw (no segmenter outside the app); they are marked † in the
   ledger. Either teach `lapse` to load the CoreML segmenter or let it take a
   mask PNG per file.
3. **The crop rect.** The straighten angle imports as the level; the rect
   still does not — the import says so ("the crop rect itself is not
   carried; the level's inscribed crop stands in"). Since 2026-09-12 there IS
   a crop control (`PhotoAdjustments.crop`, a `FrameCrop` in the levelled
   frame's unit square, the Edit screen's Crop group), so the mapping is now
   just `CropLeft` / `CropTop` / `CropRight` / `CropBottom` into that
   rectangle — with one thing to establish first on a straightened AND
   cropped sidecar from the corpus: whether Lightroom's rect is expressed in
   the frame before or after `CropAngle`, since ours lives in the levelled
   frame. Nine of twenty files are cropped.
4. **HSL is not keyframe-blended** (held from the earlier keyframe) and the
   post-engine passes skip the pixel-peep loupe (a patch-local airlight
   estimate would not match the frame's). Both are documented in the code.
5. ~~**Post-crop vignette (8/20)**~~ and **grain (2/20)**. The vignette is
   built (2026-09-12: signed intensity, a midpoint, `PostCropVignetteAmount`
   imported sign-flipped with `PostCropVignetteMidpoint`; feather, roundness
   and style are reported as unsupported) — but the still and blend paths
   centre it on the whole frame rather than the crop, which is the
   *Post-crop vignette centring* entry above. Grain remains the next unbuilt
   control by usage.

---

### Render variants — wire the app to the switch, and get masks into the bench

**Raised:** 2026-09-07 · **Size:** medium

The apparatus shipped 2026-09-07: `RenderVariant` / `RenderAxes` /
`RenderVariantRegistry` in the Kit, `lapse variants`, `lapse lightroom
--render --variant`, `tools/render_bench.py`, and a ledger in
`docs/render-variants/`. The contract — append-only registry, results in git,
one command to regenerate — is `docs/render-variants/README.md`. First run on
`batch1` took the baseline from ΔE 12.76 to 7.78.

**Open:**

- **The app does not honour the selected variant.** `RenderVariantRegistry.current`
  exists and round-trips through `UserDefaults`, but only the CLI reads it.
  `PhotoGrader` needs to consult it for decode path, exposure trim, slider
  scales and the tone curve, plus a Settings picker and an `LL_VARIANT` hook —
  the way `RawDecodePath` already does all four. Until then "test A against E
  inside one build" is true of the bench and not of the editor, which is the
  weaker half of what was asked for.
- ~~**The bench cannot see masked grades.**~~ Done 2026-09-07: the masked
  stage is the Kit's `MaskedGradeStage`; preview, export and bench share it.
  AI sky masks remain app-only (see the Lightroom parity entry).
- **The remaining ~7.8 ΔE is structural.** It varies with tone and position,
  which is a profile's tone-dependent hue map and is not reachable by any
  global axis now in `RenderAxes`. The next honest variant is a real profile
  application (hue/sat map included), not another scalar.
- **`exposureOffset −0.47 EV` is fitted to five files.** It is the single
  largest win so far and also the one most likely to be a property of this
  camera, this ISO range, or this corpus. It wants a second corpus before
  anything ships depending on it.

---

### Lightroom import — measure the gap, then decide what to close

**Raised:** 2026-09-07 · **Size:** the measurement is small; what it implies
may not be

Reading a Lightroom `.xmp` shipped 2026-09-07: `LightroomSidecar` parses it,
`LightroomImport` maps it, the editor offers it where a sidecar sits beside a
frame, and `lapse lightroom <file.xmp>` prints the whole report headless.
Verified end to end on `_WEX3825.ARW` (Sony A7 IV, Lightroom 17.5) — ten
settings and a radial mask carried, three things named as lost.

**MEASURED 2026-09-07** against Lightroom's own full-resolution sRGB export of
the same file, with `tools/lightroom_compare.py` (mean-luminance offset in
stops, CIEDE2000 distribution, an eleven-band tone table and a region grid).

The headline: **mean ΔE2000 9.1, median 7.8, and only 2.5% of pixels under
ΔE 1.** Visually the two are plainly the same photograph and the same edit,
but ours is flatter and cooler — Lightroom's sky keeps its drama and its
orange; ours washes out. Exposure is close (+0.14 stops); colour is not.

What the attribution runs showed, in the order they were tried — **none of
them is the answer**:

| tried | ΔE2000 |
|---|---|
| as imported | 9.13 |
| + Adobe Color's own look curve | 8.89 |
| decode path `ciraw` | 9.13 (identical — with no WB offset the two paths coincide) |
| decode path `dcp`, the real *Sony ILCE-7M4 Adobe Standard.dcp* | 9.27 (worse) |
| best-fit Highlights/Shadows calibration (shadows ×0.7) | 7.83 |
| + a perfect per-channel white-balance gain | 7.82 |

So the tone curve is worth ~0.25, the camera profile nothing, slider
calibration ~1.3, and a global colour correction ~0. **The residual is
structural** — it varies with tone and with position, which is what a
profile's tone-dependent hue map does and what no global scalar can imitate.
That is the same conclusion the DCP work reached from the other direction.

Two honest limits on the measurement:

- **It excludes the masks.** `lapse grade` renders the whole-picture grade
  only, and the radial covers the sky. The clean number is therefore the 57%
  of pixels OUTSIDE the mask: **mean ΔE 6.5**, and that one no omission can
  bias. Inside the mask reads 12.6 and is not attributable until an
  app-rendered export exists.
- **Getting one is now the first job.** The app applies masked grades in
  `SceneAwareCompositor`; the CLI cannot. Either give `lapse` the masked
  stage (it is pure Core Image and has no app dependencies) or add a headless
  full-resolution export, then re-run the comparison.

What this means for the feature: the importer carries the *intent* faithfully
and the numbers exactly. It does not, and on this evidence will not without
new machinery, reproduce Lightroom's render. That is worth saying in the
product rather than implying otherwise — the report sheet's footnote already
does.

**Open, in the order the measurement would rank them:**

- **The `Flipped` / `MaskInverted` composition is INFERRED, not documented.**
  `LightroomImport.appliesOutside` assumes a radial's grade lands inside when
  exactly one of the two flags says so. Get it backwards and the grade is on
  precisely the wrong pixels. One reference render settles it, and it is one
  line to correct.
- **A tone curve is still worth having, but it is not the gap.** Measured at
  ~0.25 ΔE on this file (see above), so build it because a curve is a control
  people want, not because it closes the distance to Lightroom.
- **AI masks: sky is SUBSTITUTED (done 2026-09-07), the rest are still lost.**
  A `Mask/Image` whose `MaskSubType` is 2 (or whose name starts "Sky") is now
  routed onto this app's own `MaskRef.sky`, so the correction transfers and
  only the boundary differs. Subject, background and object masks have no
  region here and are still reported as lost.

  **What the `crs:Table_<MaskDigest>` payload actually is, measured
  2026-09-07** — so nobody repeats the analysis:
  - 229,183 characters, exactly **85 distinct**, from an XML-safe alphabet:
    standard Ascii85 (`!`…`u`) with the 8 characters unsafe in an attribute
    (`"` `&` `,` `;` `<` `>` `\` `_`) replaced by `v`…`}`.
  - It is **NOT Ascii85-of-bytes.** Under every alphabet order, digit
    direction and offset tried, ~3.3% of 5-character groups exceed 2³²−1 —
    which is precisely the fraction expected of *uniformly random* base-85
    digits (85⁵ − 2³²)/85⁵ = 3.2%. A real Ascii85 encoder emits none.
  - Entropy is **6.408 bits/char against a 6.409 maximum**, flat across the
    whole payload. The underlying data is already compressed before encoding,
    so there is no structure to grab onto from the outside.
  - Conclusion: it is a whole-block or large-chunk base-85 radix conversion of
    a compressed stream, and cracking it means identifying Adobe's container
    as well as their base-85 variant. Open-ended, and brittle even if it
    lands — an undocumented format they are free to change. The payload is
    kept in `LightroomSidecar.maskTables` should anybody want to try.
  - **The substitution is arguably the better answer anyway for this app**: a
    bitmap is one frame's sky, and a timelapse re-segments per seam.
- **The camera profile is available and unused.** `Sony ILCE-7M4 Adobe
  Standard.dcp` is installed on the bench Mac, and `RawDecodePath.dcpProfile`
  can read it. An import that names a profile should probably select that
  decode path rather than leaving the user on Bradford.
- **Local coverage is 8 fields of Lightroom's ~20.** This file only used two
  (Clarity, Temperature) and both carried. Dehaze, Texture, Sharpness, Moire,
  Defringe and the toning pair have no local equivalent.
- **Design mirror owed.** The "Lightroom settings found" card and the report
  sheet are new UI in the Editor tab and are not in `docs/design/macOS/`.

---

### Masks as adjustment layers — iOS design pass, and a device check

**Raised:** 2026-09-07 · **Size:** small–medium (one design decision, then two
SVGs and a touch-sizing pass)

The feature shipped 2026-09-07 from the Claude Design handoff *"Masks as
Adjustment Layers"*: Linear and Radial parametric masks, and a `MaskGrade` that
applies any mask's own adjustments after the whole-picture grade and before the
text overlays. It is universal — same model, same rail, same card on iPhone and
iPad as on the Mac — and the macOS mirrors are drawn
(`docs/design/macOS/photo-viewer.masks.svg`, `photo-viewer.mask-grade.svg`).

**Open:**

- **Decide how a shape is drawn and nudged on a phone, then mirror iOS.** The
  handoff sketches only the *collapse* behaviour for a small ellipse ("small
  mask · handles collapsed — zoom in to edit") and says nothing about creating
  or dragging one where the picture is the smaller half of a stacked layout.
  Drag-to-adjust is already gated off there (`supportsDragToAdjust`) for the
  same reason, so a phone can add and grade a mask but cannot comfortably draw
  one. Two files are owed once that is settled — the Masks tab and the Editor
  tab's Masks card. iOS has never had a Masks mirror at all, so there is no
  stale file to fix, only new ones to draw. **Since the 2026-09-13 editor
  redesign the card's home on the touch layouts is a stopgap:** boards 2a /
  5a have no Masks card on the Editor page, but the Masks tab's "Grade this
  in Editor" still lands on the Editor tab with a grade expanded, so the
  viewer shows `touchMasksCard` in the panel's slot only while a grade is
  expanded and no group is open (a scrollable dark sheet ≤ 50 % of the
  height on the phone, 400 pt wide bottom-right on the iPad). The Mac rail
  keeps the card, now as compact rows carrying the tool icons of the fields
  each grade moves. The real touch home is part of the same decision.
- **Verify on a device.** Everything here was checked on the Mac. The handles
  are a pointer-sized target (14pt drawn, 22pt hit area) and want a real finger
  on them; the masked-grade composite adds one Core Image pass per enabled
  grade to every preview render, which wants measuring on a phone before
  anybody stacks four of them.
- **Keyframing a MaskGrade is deferred, by the design's own decision.** The
  fields are `PhotoAdjustments` and the geometry is numbers, so both can ride
  `GradeTimeline` later; nothing in the model prevents it.

**One thing to know if the render is ever revisited:** masked grades run
**display-referred**, through `PhotoGrader.adjust` (the Core Image chain the
video path uses), not through the Metal tone engine. That is deliberate and
documented in `SceneAwareCompositor.composited` — it is the only stage the
preview and a stills-blend export share, so it is what makes the two agree. The
cost is that a masked grade cannot recover a highlight the whole-picture grade
has already clipped. Moving it into linear light means giving the engine a
masked-recipe pass and moving both callers together.

---

### Gallery item view (macOS) — the editor as a mode of the Gallery, not a window

**Raised:** 2026-09-13 · **code shipped the same day, signed off by Steven
("feel great"), design mirrors DRAWN the same evening — uncommitted** ·
**Size:** what is left is decisions, seams:
`App/GalleryView.swift` (`wideLayout`, `itemHeader`, the item-view actions),
`App/GalleryItemView.swift` (`GalleryFocus`, `GalleryItemEditor`,
`GalleryFilmstrip`), `App/GalleryPreviewPanel.swift` (`.inspector` style,
`outputSection`), `App/EditorLaunch.swift` (`EditorExitRequest`),
`PhotoViewerView` / `VideoEditorView` (`exitRequest` / `onExit`)

Steven's brief: on the Mac, Edit / Text / Shapes opened a second window, which
felt like the wrong model. Built code-first so it could be felt before it was
drawn. What the code does now:

- **Open, ⏎, a double-click, Edit, Text, Shapes and the tile menu's Edit** all
  put the project in `GalleryFocus` (owned by ContentView beside
  `galleryPath`, so a tab round-trip lands back on it). The same three-column
  `HStack` changes mode: the left column swaps the Library for the project's
  **inspector** (the preview panel in its `.inspector` dress — title/date,
  TAGS, INFO, METADATA, the Rename/Finder/Delete footer, then an **OUTPUT**
  group: New clip, Share project, the blended-clips list; no thumbnail, no
  action grid, no PRESETS), the grid and its pane swap for the editor with
  its own 330pt rail, and a **filmstrip** of the grid's current result set
  runs under everything at full width.
- **Widths:** pane 300 → **330** so the right divider never moves; the left
  column animates 200 → 330 on the way in (`GalleryColumns` — set `sidebar`
  to 330 to try the version where nothing moves). ▤ collapses the inspector
  in the item view (shared `gallery.showSidebar`).
- **Keys:** grid — ⏎ opens the selected tile; item view — ← → walk the
  filmstrip, ⎋ leaves. Arrows are now read by key code and ignore the
  `.numericPad`/`.function` flags a real keyboard puts on them (the grid's
  arrows were checking `flags.isEmpty`, which a physical arrow key never
  satisfies).
- **Exit path:** the host never tears the editor down under it. Back sends
  `EditorExitRequest(offersPresetSave: true)` (the Back button's preset
  offer applies); a filmstrip move sends `offersPresetSave: false`; both run
  the editor's own `finishExit` (persist, overlays, library flush) and then
  `onExit` — where the Gallery goes back or on to the next project. The
  page carries over on a move (Masks → Editor for a video).
- Verified on the Debug build over a scratch library (`LL_TAB=gallery
  LL_ITEM=latest`, the run skill's `hid` keys and clicks): photo → interval
  (timeline strip, Frames tab) → video (AVKit player, Editor/Text) in one
  window; ▤; Projects-and-back; ⏎ / ← → / ⎋.

**Owed / open:**

- ~~**Design mirrors.**~~ DONE 2026-09-13 evening: `macOS/gallery.item.svg`,
  `.item.interval.svg` (inspector at OUTPUT), `.item.video.svg`,
  `.item.collapsed.svg`; `components/gallery-filmstrip.<focus>.svg` and
  `output-actions.<state>.narrow.svg`; the `narrow` component set widened
  272 → 302 in place (no 272 column exists any more) and the six
  `gallery.*.svg` re-based to the 330 pane at 1310×800. Two pre-existing
  mismatches the captures showed, noted in `macOS/INDEX.md` and not fixed:
  tag chips are ~31 pt in the app vs 33 drawn; the floating tab bar is 395 pt
  wide in the app vs 358 drawn everywhere.
- **Decide the left width.** 200 → 330 slides the divider on entry; making the
  Library 330 too keeps every divider still (one constant) at the cost of
  130pt of grid.
- **Decide what "Open" means now.** Open, ⏎ and double-click all enter the
  item view on the Editor page, the same as Edit — the panel's full-width
  Open button is redundant with Edit on the Mac. The project screen
  (`ProjectDetailView`: source clips, rotate, DNG archive, review photos,
  notes) is no longer reachable from the Gallery on the Mac, only from the
  Projects tab and `requestedProjectDetailID`.
- **Export.** Steven plans an Export entry in OUTPUT; there is no graded-still
  export on the Mac yet (see "Graded still export"), so none is drawn.
- **iPadOS.** Regular width takes the same `HStack`; the item view is gated to
  macOS (`gridEditHandler` / `paneEditHandler` return nil) because the iOS
  editors carry cover chrome (`preferredColorScheme(.dark)`, the disc back
  button) a column cannot host. Same argument applies there; design once.
- **Smaller:** the inspector keeps its scroll position across a filmstrip
  move (a Lightroom habit; may want a reset to top); the header repeats the
  project's name that the window title also carries; a tab round-trip
  rebuilds the editor (the video restarts) — the tab's view is rebuilt on
  every switch, as before; the `WindowGroup(for:)` editor scenes remain and
  still serve the Projects tab's hero Edit pill.

---

### Gallery redesign — SVG design files

**Raised:** 2026-09-06 · **macOS DONE 2026-09-07** · **Size:** small (what is
left), plus one design decision

`GalleryView.swift` was rebuilt in 394e48e with the 2a layout — sidebar, 4:3
grid, preview panel, timeline mode — and shipped with no design files.

**Done 2026-09-07:** `docs/design/macOS/gallery.svg` (grid mode, all three
panes) and `docs/design/macOS/gallery.timeline.svg` (timeline mode, no
selection, selected-tag sidebar), both authored from the source; `macOS/INDEX.md`
rows added; the stale `iOS` row marked ⚠️ with what changed. The panel did not
need a file of its own — it is a pane of the Gallery screen, not a screen, so it
is drawn in place rather than in the `gallery-preview-panel.svg` this entry
originally imagined.

**Open:**

- **Verify the two macOS mirrors against the running app.** Every measurement in
  them is computed from the SwiftUI layout, not read off a screenshot: a Release
  Mac app was running and holds `library.json`, which has no serialised writer,
  so a second instance could not be launched safely. Both files are ⚠️ until
  this happens. The header-overflow arithmetic below is the part that most wants
  a real window behind it.
- **Decide the compact `galleryHeader`, then mirror iOS.** `iOS/gallery.portrait.svg`
  is stale and cannot be truthfully redrawn yet: the compact branch reuses the
  Mac header verbatim, and it is ~691pt of content in an iPhone's 361pt. Design
  decision first, then `iOS/gallery.portrait.svg` plus the sidebar and preview
  sheets.
- **iPadOS** — regular width takes the same three-pane layout as the Mac; nothing
  records that today.

**Two code fixes the mirroring surfaced** (drawn as shipped, not silently
corrected):

- **The Mac's default window cannot draw its own header.** `galleryHeader` is one
  `HStack` of eight children with no compact form and nothing that collapses
  (~691pt intrinsic). The centre column is the window less 201pt of sidebar and
  301pt of preview, so it needs a ~1193pt window; at the 760×680 default it
  overflows by ~430pt with the preview open and ~130pt with only the sidebar —
  and `gallery.showSidebar` defaults to **true**, so that is the first-run state.
  The same header is what blocks the iPhone mirror.
- **Bottom clearance is double-counted, 140pt instead of 58.** `ContentView`
  already applies `.safeAreaInset(edge: .bottom) { Color.clear.frame(height: 58) }`
  to the tab `Group`, and all three of the Gallery's scroll views then append
  their own `Color.clear.frame(height: 82)`.

Smaller things noted while drawing: the Mac window title repeats the header's own
"Gallery" (`.navigationTitle` retitles `Window("LetsLapse")`); the zoom `Slider`
is never `.tint()`ed, so its fill is system blue — the one accent-coloured
control on the screen that is not `LL.accent`; and `TimelineGalleryGrid`
hard-codes 5 columns, so the zoom slider is live but inert while Timeline is on.

---

### Blended clips list + tick-chip filter — DONE, design + code, both parts

**Raised:** 2026-09-07 (Steven — "Smarter Components in LetsLapse design") ·
**Part 1 DONE** · **Part 2 DONE** (design, code, and live verification, all
2026-09-07) · small–medium

Two-part job, both parts shipped the same day. **Part 1:** the BLENDED CLIPS
list — one row per `AppModel.BlendProject`, which can be a rendered blend, a
stacked photo/interval image result, or a time-sliced image/video export —
was drawn inline by hand in three iOS `project-detail.*.portrait.svg`
mirrors (two of them byte-identical). It is now the shared
`docs/design/components/blended-clip-row.<state>.<width>.svg` design
component AND a matching `App/BlendedClipRow.swift` shared SwiftUI view, used
by both `ProjectDetailView` and a new section in `App/GalleryPreviewPanel.swift`
(replacing the old one-line "Variations · N blended clips" meta row with a
real list).

**Part 2:** a filter over that list —
`docs/design/components/blend-list-filter.<state>.<width>.svg` and
`App/BlendListFilter.swift` — **four independent tick chips**, Blends /
Slices / Image / Video, styled like the existing preset strip rather than a
segmented control (see components/README.md's "Blend list filter" section
for why, and for the segmented-control first draft this replaced same day,
prompted by Steven: ticking every chip already means "All", so no separate
All control is needed). `BlendListFilter.matches` filters on
`blend.timeSlice == nil/!= nil` and `blend.kind`; the section header shows
the FILTERED count, not the project's total; `BlendListEmptyState` (simpler
than the design note first proposed — a generic "try ticking another chip
back on" rather than naming the specific excluded facet, since several chips
can be off at once) replaces the card when a combination matches nothing.
Wide (iOS/iPadOS project-detail, 361pt+) fits all four chips in one row;
narrow (macOS Gallery preview, 272pt) wraps to two via `ViewThatFits` — one
shared view, no per-platform layout code. `ProjectDetailView`'s
`blendedClipsSection` is already used by both its narrow (phone) and wide
(Mac/iPad ≥860pt) bodies, so this one change covers all three platforms.

One new `blended-clip-row` state (`sliced`) was added along the way to give
the design demo (`project-detail.video.filtered.portrait.svg`) something real
to filter down to. That demo also surfaced a real bug in Part 1's row
component, fixed in passing: a title-column clip-width bug (the clip must
clear "Open"'s own left edge, not its `text-anchor="end"` anchor point — see
components/README.md's "Clip-width trap").

**Verified live, both platforms, 2026-09-07:** iOS Simulator — toggling a
chip live re-filters the list and updates the header count in both
directions, and the empty state renders correctly. macOS — built fresh and
tested against a REAL project with a mixed blend + time-slice list (not a
hypothetical): unticking Blends correctly dropped the regular blend and kept
the time-sliced result, header count 2 → 1, chips re-wrapped to two rows at
the panel's narrower width. Nothing left open on this job.

### Data model — split `library.json`, stable origin ids, append-only experiment log

**Detail:** [data-model-audit-2026-09-06.md](data-model-audit-2026-09-06.md) ·
**Raised:** 2026-09-06 (Steven, audit brief) · **AUDIT DONE 2026-09-06, no
implementation** · phases 1–4 in the report's §7 · medium (phase 1) to large
(phases 2–4)

The audit inventoried every persisted store (about 35 file kinds, 83 defaults
keys, no keychain or database) against the code and both real libraries (the
Mac volume and the iPhone container). The recommendation is to keep JSON and
fix five things: per-project `project.json` with `library.json` reduced to an
index (it is 2.3 MB today, 92 % frame-name strings, rewritten on every grade
tick); `originID` / `originDeviceID` / `derivedFromOriginID` so a project keeps
one identity across devices (today every import re-mints, one hop only); the
live-blend experiment log to NDJSON (it is a full rewrite after every output,
14–19 GB of writes on a 5,000-frame shoot); a launch-time folder ↔ index
reconciliation (three orphan folders and one empty-folder record exist now,
and an undecodable manifest is overwritten by the next save); and one
serialised manifest writer with persist-before-delete ordering. Migration is
additive first, dual-write second, index third, each phase verified by a
`lapse audit` tool that diffs a rebuilt index against the real one.

### DNG archive conversion — raw → lossy / resized DNG, in-app one day

**Detail:** [dng-archive-spike-brief.md](dng-archive-spike-brief.md) (the
brief) · [dng-archive-spike/README.md](dng-archive-spike/README.md) (the
report, with `matrix.csv` / `matrix.md`) · `tools/dng-spike` (the CLI) ·
**Raised:** 2026-09-05 (Steven) · **SPIKE DONE 2026-09-05** · next step
**medium** (fold into the app), large only if third-party raws on iOS matter

Long-term: convert third-party camera raws (ARW, CR2, …) and LetsLapse's own
captured DNGs to smaller DNGs — lossy JPEG XL and resize to N megapixels, the
way Adobe DNG Converter does — inside LetsLapse on iPhone, iPad and Mac, fast
enough that storage stops being the bottleneck on long shoots.

**What the spike found (2026-09-05, M4 Max + iPhone 16 Pro probe):** there is
no JPEG XL *encoder* in any Apple framework — not ImageIO, not VideoToolbox,
not on iOS 26.6 on an A18 Pro — so libjxl (BSD-3) is the encoder. With it,
the chosen direction (report §6.1) is **camera-native LinearRaw JPEG XL**:
Kit parse (or LibRaw) → Metal demosaic → Lanczos → gamma table / cubic →
libjxl d0.5–1.0 e5 in 512-px tiles → the new `DNGArchive` writer.
1.28 MB per 8 MP frame at d0.5 (49 dB against lossless, 0.4% from Apple's
render of the source, Adobe re-decodes within 0.3%), 0.46 s per frame and
6 fps with three in flight on the Mac (486 frames in 81 s) — Adobe's size
at Adobe's quality, reading correctly in Apple's decoder *directly*.
Lossless JPEG XL on the Bayer plane is a free 9% over the Kit's lossless
JPEG (15.6 vs 17.1 MB, 90 ms). Lossy on the mosaic drifts at night. The
8-bit JPEG route (no third-party code) is the proxy tier, not the archive.
Apple's decoder rules that decide the container shape are in the report's
§4 (per-sample levels on LinearRaw; table vs polynomial depends on the
codec; no whole-frame tiles; one crashing tile layout).

**Folded into the app (2026-09-05 evening):** the pipeline moved into the
Kit (`Kit/Sources/LetsLapseKit/Archive/`, `DNGArchive.Converter` /
`Strategy`, tests in `DNGArchiveConverterTests`), libjxl + LibRaw travel as
one static `CLetsLapseCodecs.xcframework` binary target (`Kit/Binaries/`,
19 MB, one module map for both — Xcode cannot take two static xcframeworks
each with a root module map), and an interval project's ⋯ menu gained
**Duplicate as DNG archive…** (`App/ProjectDNGArchive.swift` sheet — size
Keep/12/10/8/6 MP, quality standard d0.5 / compact d1.0 / lossless /
lossless mosaic — and `AppModel.duplicateAsDNGArchive`, which clones the
manifest, sidecars, notes, masks, fonts and overlays, converts the frames
two in flight, writes a `dng-archive.json` ledger and registers the new
project). `LL_DNGARCHIVE=<id>|latest` (+`_MP`, `_DISTANCE`, `_LIMIT`,
`_INFLIGHT`) runs it headless and prints per-frame timings. **iPhone 16 Pro
measured:** 0.50 s per 8 MP frame (libjxl 280 ms), 1.9–2.1 frames/s, 12 MP
at 1.6 frames/s — seven times faster than the 3.6 s shoot cadence. **iPad
Air M3:** 0.4 s per 8 MP frame (libjxl 185 ms), 2.5–3.2 frames/s on its own
night DNGs. **Mac clone of `E854D311` (483 ARWs → 10 MP standard):** 483
frames, 8.8 GB → 707 MB, registered as "Vltava_ARW · DNG hook", 2.8–7.5%
from Apple's ARW render (the Sony-profile gap), Apple opens every frame
directly. **Mac clone of `F6387DFA` (207 blended DNGs → 8 MP standard):**
3.6 GB → 287 MB as "nature · DNG hook", 0.4–0.7% from Apple's render of
the source, blocks within 8% (the demosaic difference at 8 MP). Design
SVGs for the sheet and the menu row are OWED after the Mac sign-off
(app-code-first by Steven's instruction).

**Validated against Adobe (2026-09-05 late, report §8):** the first in-app
clone of an iPhone 16 Pro project (105 frames in the unregistered folder
`5968F261-…`) was refused by Lightroom — the writer carried the single-IFD
Apple original's CFA and 4224-wide crop tags into a 4032-wide LinearRaw.
Fixed and fenced: raw-owned tags filtered, ActiveArea crop, 2-component
tiles, the OpcodeList3 GainMap baked (Metal) or carried, and
`DNGArchive.validate` on every write (`dngspike validate --adobe` for the
Adobe verdict). Measured with Adobe DNG Converter as the yardstick, in
camera space: the lossless mosaic is bit-exact, the demosaiced archive
within 1% of Adobe's own linear conversion, and the lossy carrier moved
from a gamma table over a 2048 pedestal (−4.6 counts of bias in the noise
below black) to a slope-matched toe table over a 12288 pedestal
(`Curve.toeLUT`, +0.0), now at or better than Adobe's own lossy JPEG XL.

**Still open:** Steven's own Mac / iPad pass over the sheet and the SVG
mirrors; Lightroom itself (Adobe DNG Converter accepts every shape now, the
application was not driven); the in-app viewer renders a lossy archive of a
*noisy night* frame ~8% differently from its uncompressed twin through
Apple's raw pipeline (noise texture; Adobe's decode does not) — decoding
our own JPEG XL for the viewer would remove that; deleting the orphan
`5968F261-…` folder (~300 MB of invalid frames, not in the library);
Float16/UInt16 intermediates for the iPhone memory budget (Float32 today);
the BaselineExposure source for third-party raws
(`DNGArchive.Strategy.knownBaselineExposures` holds the ILCE-7M4's 0.35 for
now); a "Delete originals" companion once an archive has been checked; the
iPhone 12 Pro / iPad Air 5 probes (`LL_DNGPROBE=1`); a flicker report over a
converted sequence.

### Settings ▸ Display: blackout, reduce brightness, and the scheduled peek

**Detail:** `docs/design/iOS/settings.display.portrait.svg`,
`capture-interval.running.blackout.portrait.svg`,
`capture-interval.running.peek.portrait.svg` ·
**Raised:** 2026-09-05 (Steven) · **SHIPPED 2026-09-05 (design first, then code, signed off between) — device sign-off owed** · medium

Design-first pass, signed off on the SVGs before any Swift. The problem
Steven put: a blacked-out shoot gives no sign it is going well, and the only
way to look is to touch a phone that is on a tripod — which is how a run gets
knocked out of frame.

**Settings.** "Dim screen during shoot" leaves ADVANCED for a new top-level
**DISPLAY** section between RECORDING and LOCATION, renamed **Blackout
viewfinder** — the row floors `UIScreen.brightness` *and* covers the
viewfinder, so "dim" was never what it did. Two levers, split because they are
opposite on the two panel types: on the OLED iPhones almost all the saving is
the **cover** (black pixels are off, so the slider is nearly free once the
panel is covered), and on the LCD iPads it is the **brightness**, because the
backlight burns whatever is drawn. New **Reduce brightness** (OFF) is that
second lever, and it is also the level a lifted curtain returns *to* — which
is why the two are independent rows rather than one three-way picker. Then
**Scheduled peek** (ON) / **Trigger** (Interval | Clock, default Clock, a
Clock peek inside the first 60 s of a run suppressed) / **Every** (5m default,
10m, 15m), shown only while the blackout is on.

**The peek shows a status card, not the viewfinder.** A restored preview
answers "is it going well?" badly at three metres, and costs the OLED exactly
what the blackout was turned on to save. The card is legible across a room and
~94 % black: latest frame + its age, frame count as hero, a cadence verdict
(On schedule / Falling behind), ELAPSED · THERMAL · SPACE chips, `runExposureLine`
verbatim, the short blend readout, and a footer saying when the screen goes
back and when the next peek is — a screen that blacks itself unannounced reads
as a crash. No controls on it: a tap anywhere is the existing
`ShootScreenDimmer.wake` (30 s of real screen), which is the only route to stop.

**Two fixes to the blackout itself, in the same unit of work.** (1) The
brightness floor comes off absolute zero to **0.05** — `UIScreen.brightness`
caps every pixel on the panel, so at 0 the alive-signal cannot be seen, and on
OLED the difference between 0.05 and 0 with a black cover up is noise.
(2) The heartbeat becomes a 6pt `LL.amber` dot resting at 0.12 and **pulsing
per captured frame**, replacing the 5pt red-at-30 % dot that is invisible in
the field. It says more than the system indicator can: green means the camera
is powered, a pulse means LetsLapse took a picture.

**Steven's green-light question, answered and recorded in the blackout
mirror's `desc`:** the app cannot brighten the system camera indicator.
`UIScreen.brightness` is a panel-wide hardware write with no per-element
exemption, so at the floor the dot is dimmed, not off. It reads clearly on
Dynamic Island phones (the dot sits on the island's black surround at maximum
contrast) and poorly on the 12 Pro's notch — the difference he saw between the
two devices. `CaptureView`'s `.statusBarHidden()` is not the cause: it applies
whether or not the blackout is engaged, and the dot is visible undimmed. The
app's answer is the heartbeat, not the system's dot. **Worth one dark-room
confirmation on both phones before the code lands.**

*Shipped: `ShootPeekSchedule` in the Kit (`interval` / `clock`, the 60 s
opening grace, 14 tests — 578 Kit tests green); `ShootDisplayPlan` +
`ShootPeekCard` beside a rewritten `ShootScreenDimmer` (one `apply(_:)` entry
point rather than four setters that can disagree; `runBeganAt` because
`captureRunStartedAt` is written on the session queue and is not published, so
the first plan of a run can arrive with it nil); `displayCard` +
`peekTriggerRow` in Settings; `CameraController.latestFrame`, published from
the stills write path and mirrored off the blend snapshot's new
`lastOutputURL`; `DurationFormatter.compactAge`; `LL_PEEK=card`. Four defaults
keys are new and `ShootScreenDimmer.defaultsKey` is NOT — nor are
`setDimDuringShoot`, the `dimDuringShoot` state-frame key or `shoot.py --dim`,
so no bench script breaks; only the Watch row's label moved (Dim Screen →
Blackout). Verified on the iPhone 16 simulator (393 pt) and both mirrors
re-measured against it.*

**Three SwiftUI traps the mirror only caught once the app drew it**, all worth
remembering: a settings `Toggle` needs `.labelsHidden()` or it claims half the
row and squeezes the subtitle column to ~117 pt against its neighbours' 207 pt
(every other row in `SettingsView` has it); every settings toggle here carries
`.tint(.green)`; and a SwiftUI `Menu` label renders in `LL.accent` whatever
`menuValueLabel` asks for, which also makes `settings.advanced.portrait.svg`
stale for its two field-test values (noted in the INDEX, not fixed).

**Owed:** device sign-off, and specifically the dark-room check of the green
indicator on both phones — the reasoning above is sound but unverified. Then
the peek's alert form (🟡 in the iOS INDEX), the collapsed Display card (🟡),
and three mirrors this pass found stale and deliberately did not fix:
`settings.portrait.svg` (missing the ON-DEVICE AI section entirely, and it now
needs DISPLAY too) and both watchOS controls mirrors (the Dim toggle has never
been drawn, and now carries the renamed label).

### Lossy DNG stage 2 — a camera-space decode that renders like Lightroom

**Raised:** 2026-09-05 (Steven — archival Sony ARW → Adobe DNG Converter
lossy JPEG XL at 10 MP, projects `E854D311` ARW / `93F772E0` lossless DNG /
`8E67730E` lossy full / `B91FD599` lossy 10 MP) · open · **medium**

Stage 1 shipped the same day: `LossyLinearDNG` (Kit, `Grading/`) repacks an
Adobe lossy DNG in memory — ImageIO decodes the JPEG XL tiles, the Kit runs
the DNG stage-2 arithmetic (per-plane black, white, `MapPolynomial`) itself
keeping sub-black noise negative, re-quantises onto a uniform 2048 pedestal
and hands an uncompressed LinearRaw DNG to `CIRAWFilter(imageData:)`. That
routes around Apple's decoder, which mishandles `BlackLevel` whenever
`MapPolynomial` opcodes are present (green wash; measured identical on macOS
15.6, iOS 18.6 and iOS 26.1 simulators). Every raw decode — editor, blend,
thumbnails, framing measurement, `lapse` — opens its converter through
`LossyLinearDNG.rawFilter(for:)`. `LossyLinearDNGTests` holds the lossy
containers to the ARW gold standard within a few points of what the lossless
DNG achieves.

Stage 1 renders a lossy frame the way Apple renders the lossless conversion
of it, which is what the app shows for every other DNG. It does not render
the way *Lightroom* does: Apple's profile handling, not Adobe's, and the
embedded Adobe Standard hue/sat map and look table go unused. The files are
already demosaiced and carry ForwardMatrix1/2, so a genuine camera-space
decode needs no demosaicer: tiles → stage 2 (as stage 1 does) → AsShotNeutral
white balance → ForwardMatrix (`ForwardMatrixDecoder` already interpolates
by illuminant) → XYZ D50 → linear P3, with the embedded profile tables
applied through `DCPProfileApplier.Tables.lookAndHueSat` — the "genuine
camera-space decode" the DCP path was scaffolded for. Also on iOS, where no
Adobe profile directory exists, because the tables are in the file.

Open questions for that job: where dng_sdk clips the noise floor (stage 1
keeps negatives through to Apple's matrix, which matches the ARW; Lightroom
may clip earlier), whether the legacy 8-bit lossy JPEG flavour (compression
34892) decodes right through stage 1 — it is accepted but only JPEG XL was
verified — and a Settings-level way to see which decode a frame took.
Related memory: `adobe-lossy-dng-apple-decoder-bug`.

### Ramp readout runaway on a non-driving ramp — measurement, readout honesty, Ladder EV, logging

**Detail:** [fieldtests/2026-09-04-ladder-readout-runaway.md](fieldtests/2026-09-04-ladder-readout-runaway.md) ·
**Raised:** 2026-09-05 (Steven — 12 Pro Ladder dusk shoot 2026-09-04, project
`8BC64DBE`) · open · **high** (a false alarm stopped a good shoot; the Ladder
re-paced the clip on a phantom EV)

The ramp never drove the 12 Pro's virtual camera (`ramp commanded nothing`
at window 0, refusal reason console-only), the run shot on AE — and the
engine then chased itself: the JPEG path measures
`EV(commanded pair) + log2(luma/0.18)`, which is scene-referred only while
the camera obeys, so every phantom step was read back as the scene moving.
Target 1/305 → 1/71429 s, "scene EV" 11.6 → 19.6, while the frames went
1/296 → 1/121 and EV 11.2 → 8.8. The amber line printed the target, the red
"past the sensor's limit" fired on it, and the Ladder stepped Fading →
Daylight at 17:37:53 (pacing 2 s × 5 → 3 s × 10, in the finished clip). All
three Ladder runs that evening ran on AE; the second project (`0F387359`)
walked the other way (1/45 → 1/26 while AE went 1/121 → 1/50) and opened on
Dusk then stepped to Fading at window 1 from two disagreeing EV scales. Dim
only hid it. Side finding:
`sceneExposureValue()` adds `log2(ISO/100)` where EV100 subtracts it (3.2
stops low at ISO 33, 10 stops high at ISO 3200) — the Ladder's arming EV and
the idle light panel read it, and the Scanner torch threshold is tuned to it.

*Shipped 2026-09-05 (uncommitted, Kit tests green, iOS build green):*
**(1)** the luma measurement reads through the DELIVERED pair — each
video-tap frame's own EXIF off the sample buffer (`BlendWindowScene`), never
the engine's target — with five regression tests including the runaway
itself; **(2)** `HolyGrailState.isDriving` + delivered pair + reason: the
amber line prints `1/121 · ISO 71 · EV 8.8 · ramp not driving`, never red,
the reason behind the Info toggle; mirror
`capture-interval.holygrail-running.refused.portrait.svg`,
`LL_HOLYGRAIL=refused`; **(3)** the Ladder resolves on the AE's scene EV and
`sceneExposureValue()`'s sign is fixed (the torch threshold was written on
the right scale — no re-tune); **(4)** `capture_log.json` gains per-window
`ramp` records, `divergenceReference`, `rampDriving`/`rampRefusals`,
refusal/recovery/rung-change issues on both pipelines (device facts on the
refusal line), `frames.timestamps` carries the delivered pair, the
experiment log keeps its `liveblend-` name, and `Logs/console-<launch>.log`
keeps every `LLog` line; `tools/ramp_audit.py` reads it all.

Owed: **(5)** the 12 Pro run — the refusal reason now lands in `issues[]`
with the device facts, so one Ladder run and `ramp_audit.py` on its project
answers what the 2026-08-27 hypothesis could not; the simulator check of the
amber line's fit; Steven's sign-off of the mirror; and the product call on
whether a run whose ramp is refused should say so in a toast at arm time
rather than only on the readout.

### Encode quality — ProRes master, constant-quality mode, and the encode-path secondaries

**Raised:** 2026-09-04 (Steven — Lightroom → Resolve vs LetsLapse comparison on
`E33ED216` / `76BEF654`) · open · medium · policy:
`Kit/Sources/LetsLapseKit/VideoEncodePolicy.swift` · tests:
`VideoEncodePolicyTests`

*Shipped 2026-09-04: the bitrate budget is per pixel per FRAME again — the
`min(fps, 30)` in the rate term had halved what every 50/60 fps frame got
(4032×3024 @ 60 measured 0.12 / 0.09 bits per pixel; an encoder-only test on a
clean reference kept 36 % (H.264 88 Mbps) / 21 % (HEVC 10-bit 66 Mbps) of the
finest-band detail, 56 % at 250 Mbps, 100 % for ProRes). Ceilings are now
200 / 160 Mbps.*

Still open, in order:

1. **ProRes 422 HQ master output for blends.** `OutputCodec.prores` exists in
   the Kit and the CLI (`VideoBlender.swift`), but the app offers only
   H.264 / 10-bit HEVC. A grade-elsewhere workflow (Resolve) wants a master;
   48 MP sources cannot be H.264 or HEVC at all (Level 6.2 caps at 8192×4320).
   `.mov` file type, `blends/<uuid>.mp4` naming, thumbnails and share paths
   all assume MP4 today.
2. **Constant-quality encode mode.** `kVTCompressionPropertyKey_Quality` is
   honoured only by some encoders and an unsupported key raises at
   `AVAssetWriterInput.init` — probe with `VTCopySupportedPropertyDictionary`
   first, then expose Standard / High / Maximum.
3. **Secondaries found in the audit:** `VideoBlender.swift` (~:338-343, :476)
   and `TimeSliceRenderer.swift` (~:281-286, :395) feed a `32BGRA` pool into
   a Main10 writer and tag 709 primaries on a P3 stream (8-bit pixels inside
   the "10-bit" path); `MacVideoJobRunner.swift` (~:696) hardcodes
   `.h264High8Bit` and ignores the user's HEVC choice; `CollectionExporter.swift`
   (~:91) still uses `AVAssetExportPresetHighestQuality`, which chooses its
   own bitrate, writes no colour tags and can bin frames.

### Graded still export — full-chroma JPEG or a lossless format choice

**Raised:** 2026-09-04 (Steven) · open · small–medium · writer:
`PhotoGrader.renderJPEG` (`App/PhotoPreset.swift`), `LinearFrameDecoder.cgImage`

A graded copy of a Lightroom JPEG (4:4:4, q≈95, 5.9 MB) leaves the app as
4:2:0 at quality 0.95 (5.1 MB): luma detail is fully kept, chroma resolution
halves (spectral power at 0.5–1.0 Nyquist keeps 13–26 %). ImageIO writes
4:4:4 only at quality 1.0, which is ~2.5× the size (11.6 MB) — Steven ruled
that out. Shipped 2026-09-04: the copy is tagged in the source's space (sRGB
for a display-referred source, Display P3 for raw). Owed: a 4:4:4 writer at
Lightroom's size (a non-ImageIO JPEG encoder), or an Export… format choice
(JPEG max / 16-bit PNG / TIFF) with its design SVGs.

### DNG neutral look — re-fit against Apple's render across the clip, and raw capture sharpening

**Raised:** 2026-09-04 (Steven — the Lightroom comparison) · open · medium ·
engine: `ToneMath.baseCurvePoints`, `LinearFrameDecoder` (`boostAmount 0`,
`extendedDynamicRangeAmount 2`)

The hidden base look was quantile-mapped from ONE calibration frame onto
ImageIO's default render of that DNG. Across `E33ED216` the untouched render
sits flat next to Lightroom's defaults: for frame 2401, ImageIO's own render
reads p50 181 / p95 229 against the app's 165 / 196 (that export carries
Steven's grade, so the gap is an upper bound). Two candidate moves, both
changing every existing DNG project's look: re-fit the curve across frames
(or promote the look to a visible preset and make neutral honest), and add a
Lightroom-style default capture sharpening for raw (amount 40 / radius 1 /
masking 25 has no counterpart — `sharpen` defaults to 0, and Apple's boost,
which carries its own sharpening, is off). Give the `lapse grade` rig a
stored expectation first so the re-fit is measurable.

### Framing lock — resample quality of the per-frame lock

**Raised:** 2026-09-04 (Steven; measured on `E33ED216`) · open · small ·
engine: `FrameRotation.levelled` · doc: [framing-lock.md](framing-lock.md)
("sub-pixel resample vs integer copy")

`levelled`'s bypass keys on `rotating || shifting || insetting`, and the
inset is a whole-shoot constant — so with a lock committed EVERY frame,
the reference frame included, takes a bilinear sub-pixel translate followed
by a ~0.7 % `CILanczosScaleTransform` upscale: a full-frame low-pass with no
magnification benefit. Measured drift inside one 8-still window is 1.2 px
(frames 2401 → 2408), so an unlocked blend smears by about a pixel anyway;
the question is how to lock without softening. Options: integer-pixel blit
(≤ 0.5 px residual, no resample, size unchanged) or one Lanczos pass that
translates and crops without scaling back (output at the cropped size,
~4004×2994 for a 0.7 % crop — needs design sign-off). Steven 2026-09-04:
follow-up, not part of the output-quality fix. A/B today: Adjust › Advanced ›
Apply stabilisation.

### Display-referred neutral — the accepted behaviour change

**Raised:** 2026-09-04 · **shipped 2026-09-04** (engine version 6) · note only

Every JPEG/HEIF/PNG project — imported and captured (Mac interval is always
JPEG, iOS JPEG mode) — now renders "Original" as its own pixels on every
surface; before, the engine's DNG base look lifted them (median gray 198 →
228 on a Lightroom export, blue clipped). Grades and presets saved on such
projects were authored against the lifted look and now sit on identity —
darker and flatter than the day they were made. Not migrated: there is no
correct slider translation of "lift by the base curve", and the old look was
a bug on these sources. DNG projects are pixel-identical (guarded by
`GradeEngineTests` and `DisplayReferredNeutralTests`).

### Framing lock — post-capture stabilisation of interval shoots

**Raised:** 2026-09-03 · **Engine, design files and app wiring shipped
2026-09-03 (uncommitted) — Steven testing on the Mac; screenshot
verification against the SVGs, the viewer/preview/motion-player lock and
an iOS timing check owed** · medium · design + engine notes:
[framing-lock.md](framing-lock.md) · tools: `lapse framing`, `lapse stack
--lock`, `tools/framing_lock_report.py`

*Decided by Steven 2026-09-03: engine first → design → UI; lock everything.
Product shape agreed: on the interval project detail's Originals card, a
**Review photos** row (progress, then a report of the knocks and the plan —
human copy and the numbers in one `source/framing.json`) and a **Stabilise
photos** row, disabled until a review exists, that commits the plan as
metadata — never a pixel on disk; in Adjust › Advanced an **Apply
stabilisation** switch, ON by default once stabilised, OFF and disabled
before. The Kit engine, the `lapse` commands and 14 tests are in; the E33
plan is committed and `lapse stack --lock` renders its 803–810 window crisp.
Owed: the SVGs, the app wiring in every stills consumer, the sidecar in the
export/import/transfer lists, an iOS timing check — itemised in the doc.*

A tripod on a bridge moves when a tram crosses. `E33ED216` (16 Pro
telephoto, DNG, 5030 frames, sunset → night) has **25** bounce events of
2–10 px — pure vertical translation, no rotation, no scale, zero issues in
the capture log, never thermal-critical — and at speed 8 every one of them
ghosts the edges inside its 8-still window and wobbles the framing between
windows. Locking the whole shoot to one reference framing costs a **0.76 %**
crop (4001×3001 of 4032×3024). Unlike the 12 Pro OIS park below, nothing at
capture can prevent this; it is post-capture by nature.

The job: a measurement pass (Vision translational registration or the Kit's
own `FrameAlignmentGate` correlation at stride 1–2, anchors chained every
~30 frames, reduced-scale raw decode) into a `frames.alignment` sidecar;
then a per-source-frame translate + fixed inset + scale-back applied through
the one decode closure of each stills path (`PhotoPreset.blendSupport`'s
`decode`, `stackSequence`'s `loadFrame`, and the poster fast path's texture
provider — same `BlendWindowRenderer`, so posters stay identical), composed
with `FrameRotation` so a levelled and locked shoot resamples once. UI: a
*Lock framing* switch in the Adjust (photos) ··· drawer with a cost line,
and a real "Measuring framing…" processing phase. Decisions owed first:
lock-everything vs bounce-only, sub-pixel vs integer, the crop cap — all
laid out in the doc with the measurements behind them.

### Light Ladder — a fourth Interval MODE (Basic · Dynamic · Scanner · Ladder)

**Raised:** 2026-09-03 (Steven — Claude Design handoff "Light Ladder
interval profile", Turn 2) · **Built 2026-09-03** (Kit model + 21 tests,
store, engine hook, capture screen, list/editor/rung, test-card ramp; two
16 Pro runs — the pressure-floor fix from the first is unproven until a run
reaches serious) · **Mirrored 2026-09-03** (the seven SVGs + the Create row,
`LL_LADDERS=list|editor|rung`, rung title inline). Owed: the §9 card bench,
one real dusk, device sign-off of the mirrors. Plan, model, decisions and the
bench: `docs/light-ladder.md`.

A shoot follows a user-authored table of **rungs** keyed on scene EV; each
rung fixes ISO, shutter, WB, interval and blend depth. The servo stays in
charge — a rung is a box of constraints handed to the Holy Grail engine, so
exposure never steps; interval and blend step at the boundary. Built-in
"Bright & Fast, Dark & Slow" (13 · 8 · 4 · darker), cloneable, never edited
in place; `light_ladders.json` beside `custom_presets.json`. Twelve
decisions taken 2026-09-03 by recommendation (Night shutter auto ≤ 1 s not
pinned; governor may lengthen a rung's interval, never shorten; WB auto =
tracked; ribbon editor; iPhone + iPad first). "Mac hidden" was taken by
recommendation too and **reversed the same evening** (Steven: never
intentional) — the Mac has Ladder **stepped by hand**: availability is per
mode, the rung's spacing and blend apply, exposure stays the camera's own,
the operator steps the rung from a RUNG dial in the row — armed, and under
the run's readout — and ladders are authored on the Mac (D13, §6.7;
`macOS/capture-interval.ladder*.svg`).
Acceptance bench = the monitor test card's brightness ramp, designed before
the engine hook. The seven SVGs and the Create-row edit are mirrored (iOS
INDEX ✅, sim screenshots); the device pass that signs them off is not, nor
is a real-camera Mac run that steps mid-run, nor the macOS SVG's sign-off.

---

### Time-slice poster fast path — what is still owed

**Raised:** 2026-09-02 (Steven) · **Implemented 2026-09-02** (Kit, CLI,
app, Adjust cost line; Mac-verified against the 1,480-frame library —
`docs/time-slicing-poster-fast-path.md` carries the numbers). Left open:

- The §7 stage-6 iPhone run at depth 1 with DNGs, for the RAW-decode-per-
  band number and the thermal picture.
- Sign-off on the four §9 decisions taken by recommendation (cost line
  only; iOS chunks of 4; the `lapse poster` CLI kept; fast posters not
  bit-identical to tail-pass posters), and on the code-first mirror
  `docs/design/iOS/adjust.timeslice-poster.portrait.svg`.
- Video sources (§8) — a second job with its own plan.

---

### Time-slice variation batches: run one in the app

**Raised:** 2026-09-01, out of the variations + grid-mode build

The whole feature is built and the engine is proven — grid geometry and
four-variation batches render end to end through `lapse slice`, and 22 new Kit
tests cover the layout, the ladders, the poster mapping and the batch
generator — but the **app-side orchestration has never actually run a batch**.
The Mac used for the build had its screen locked, which puts a Window Server
shield over everything and blocks synthetic input, and the headless routes
(`LL_ADJUST_CREATE=1`, `LL_AUTO=process`) failed to start a blend *even with
slicing switched off entirely*, so the harness — not the change — is what
stopped it.

What to check, on the Mac, against a real interval or video shoot: arm
`LL_TIMESLICE="segs:24,lag:2,vars:4,mode:mixed,seed:305419896"` inside
`LL_ADJUST` (it nests there — `openCapture` clears the recipe, so the hook does
nothing on its own), press Create, and confirm that one run registers four
sliced `BlendProject`s beside one regular clip; that each carries its own
recipe and `variation` stamp; that the grid members' summaries record the
derived row count and cell size; that the master temp is removed only after the
last variation has read it; and that the progress bar crosses the slice band
once rather than four times. Detail: `docs/time-slicing.md` §10.7.

---

### Out-of-app imports: follow-ups from the first build

**Raised:** 2026-09-01, out of the "Import a video" / "Import photos to stack" build

Both Create rows now build real projects rather than staging a blend.
`LetsLapseKit/ImportedStills.swift` reads every frame's EXIF and rebuilds the
sidecars a captured interval shoot writes for itself — `frames.timestamps`,
`frames.exposure`, `capture_log.json` — so an imported shoot lands on its own
capture clock with its own exposure trail. Files keep their names, the shoot's
own date becomes `createdAt`, and the raw gate (`ImportedStills.isRaw`) now
covers every camera family rather than the two extensions the app used to
write itself. Verified end to end on macOS against a 306-frame Sony ARW shoot
(18m26s span, 3.624s median interval, sub-second timing) and a 137 MB MP4.

Still open:

- **iOS/iPadOS verification.** Everything above was checked on the Mac only.
  Three things genuinely differ there and none has been run: the widened raw
  gate matters *most* on iOS (ImageIO hands back the embedded preview for a
  raw file — see the 2026-08-26 DNG finding, and the purple-frame-0
  signature), the Files picker over `[.image, .rawImage, .folder]` is
  UIDocumentPicker rather than NSOpenPanel, and the Photos-library path's
  `PHAssetResource.originalFilename` lookup needs a real library. Hooks:
  `LL_IMPORT_STILLS=<path>[:<path>…]`, `LL_IMPORT_VIDEO=<path>`.
  *Partly answered 2026-09-07*: single-file imports of an ARW, a DNG and a JPG
  ran end to end on the iOS 18.6 simulator through `LL_IMPORT_STILLS` and each
  registered, rendered its hero and read its EXIF date correctly. The two
  gestures either side of that code — the UIDocumentPicker itself and the
  Photos-library path — are still unrun on iOS, and so is a MULTI-frame raw
  set, which is where the embedded-preview question actually bites.
- **Dropping photos on the Mac's Create screen is still refused.**
  `CreateView.handleDroppedURLs` takes a `.lapse` archive or a movie and
  answers anything else with *"Drop an MP4, MOV, or M4V video, or a LetsLapse
  project (.lapse)."* — so the one gesture a Mac makes obvious for a folder of
  frames is the one that doesn't work, while the row beside it imports them
  happily. `AppModel.expandStillSelection` already resolves files, folders or
  both, so the fix is to route a drop that resolves to stills into
  `importStills(from:)` and widen the refusal copy. Wants the drop overlay's
  own design mirror (macOS Create is otherwise undrawn).
- **Nothing surfaces the session log.** `capture_log.json` now travels with
  every imported shoot carrying the camera, the lens, the pixel size, the
  measured interval and per-frame ISO/shutter/aperture/EV — and the app reads
  exactly one field out of it (`captureFlat`). The same is true of shoots
  captured here. A "how this was shot" panel on the project screen would pay
  for itself twice over the moment it exists.
- **The review step, deliberately deferred** (Steven, 2026-09-01: straight
  through first). What it would add: name the project, confirm the inferred
  interval, and drop outliers *before* several gigabytes are copied. Today
  the answer to a stray frame is Bad Frames after the fact, which works
  (nomination is by `lastPathComponent`, so it is name-agnostic) but only
  after the copy.
- **Imported video is thin by comparison** — creation date, size, fps and
  codec, which is most of what an MP4 container carries. Not yet lifted: the
  QuickTime location atom (a captured video writes a `.gpx` sidecar), and any
  per-segment structure — an imported clip has no `sequence.json`, so it warps
  as one stretch. Both are only worth doing against a real source that has
  them.
- **`ImportedStills.Sequence.issues()` is written and never read.** Out-of-order
  capture times, long gaps and mixed frame sizes are recorded into the session
  log's issue trail, where the same field is already used for thermal and
  framing events. Nothing shows any of them yet.

### Text overlays: export baking for VIDEO-source blends and tail passes

**Detail:** [text-overlay-spike.md](text-overlay-spike.md) · **Raised:** 2026-08-31, out of the spike · **Narrowed:** 2026-08-31 — stills paths shipped (864c5f5)

Stills projects now bake overlays into blended clips, timelapses and long
exposures (`ImageStacker.overlayComposite` + `OverlayExportBake`), verified
end-to-end. Still open: video-source blends — the `VideoGrader`-family
composition handlers plus the `willBakeGrade` / `hasTailPass` /
`grade.isKeyframed` map gates that all assume grade-is-the-only-reason —
which only matters once `VideoEditorView` can author overlays at all; the
graded single-still export (`PhotoPreset.engineRender` full-res /
`renderJPEG`); and the Ken Burns collection export (layer-instruction path,
no CI handler).

### Text overlays: productization follow-ups from the spike

**Detail:** [text-overlay-spike.md](text-overlay-spike.md) · **Raised:** 2026-08-31 · **Narrowed:** 2026-08-31 — the Text Features build closed the multi-layer, typography, box/auto-size and custom-mask items

Closed by the "Text Features" design build: multiple layers with reorder /
visibility / onion skin, type fundamentals (family, B/I/U, alignment,
colour, kerning, line height, paragraph), Free vs Box with auto-size, the
Masks tab with project-level custom masks, and archive travel (`masks/` is
in `ProjectArchive.transferableSubfolders`; `overlays.json` was already in
`transferableFiles`).

Closed by the "Photo viewer text transitions" build (2026-09-03,
[text-reveals.md](text-reveals.md)): **font upload** (Import font… in the
picker, `fonts/` travels), **draggable range-band handles** (the lanes under
the strip), and the iOS layout pass in the simulator (stacked lanes, the
keyboard accessory bar, the typing layout).

Still owed, roughly in value order: **VideoEditorView overlay rendering**
(its Text tab is still an honest placeholder — and the reveals, exits and
sequencing above only bake through the stills path); **device pass** — the
reveal panel, the lanes' finger-sized trim handles and the accessory bar
were exercised in the iPhone 16 Pro simulator, not on a phone; promote
`overlays.json` into a `CaptureProject` field; detail-patch/loupe render
without overlays; SceneMasks **and the per-project `masks/` and `fonts/`
folders** on the storage card's clear-cache path; SegFormer-B0 ADE20K
conversion for true sky probabilities (DETR is 0/1 argmax).

Follow-ups from the reveals build itself: the **Blur** style renders each
unit through a Core Image pass (a 4000 px character-unit blur on a long
line is the slow case — measure on an export before shipping a blur-heavy
title); per-word styling needs iOS 18 / macOS 15 for the caret read-back
(`TextSelection`) — on the 17/14 floors the bar acts on the whole layer;
`LL_EDITOR` on macOS opens the editor window **two or three times** over the
same project (each hook route opens one), which the persist guard tolerates
but a screenshot run has to trim; and playback runs at the newest blended
clip's output length only once one exists (14 s tour before).

### Sky mask quality: guided-filter refinement, then a better model

**Detail:** [sky-segmentation-quality.md](sky-segmentation-quality.md) · **Raised:** 2026-08-31, out of Steven's Prague skyline · **Narrowed:** 2026-08-31 — the misleading dials are fixed

Fixed already: Threshold no longer pretends to work on an argmax grid, edge
bias is bipolar and defaults to 0, the locked-off case is the assumption
rather than a coin flip, and the vote samples 25 frames so the dial has 26
levels instead of 10.

Open, in value order:

1. ~~Guided-filter refinement~~ — **shipped 2026-09-01.** The mask boundary
   now sits 4.9 px from a real image edge instead of 12.6. `CIGuidedFilter`
   is a registered no-op; the shipped version is box blurs + two
   `CIColorKernel`s, and the CIContext needs a float working format or the
   signed coefficients clip to nothing.
2. **Keep continuous alpha.** The chain still thresholds to binary BEFORE
   the refinement sees it, then feathers afterwards — it discards the soft
   boundary and fakes one. Now the biggest remaining structural item:
   threshold last, or not at all.
3. **Revisit the threshold default.** Measured on two scenes, the optimum is
   near the BOTTOM of the range (0.05–0.15), and 0.5 visibly pulls the sky
   back off the skyline. Two scenes may now be enough to move it.
4. **A better model.** 2.46 of the 2.69 IoU points of error are the model,
   not the grid — so this is the biggest single term, and also the biggest
   job. Candidates: ADE20K scene parsers with a real `sky` class (DNL,
   ISANet, FastFCN, SegFormer-B0 at 512²; ready-made Core ML conversions
   exist in the john-rocky zoo) or a sky-specific matting network. Wants a
   bake-off against the hand-drawn reference before committing.


**Do NOT** spend effort on tiled or higher-resolution inference: the ceiling
test says a perfect mask on today's 448 grid scores 0.9977, so ≤0.23 points
are available there.

### Manual mask correction — "Add to Sky" / "Remove from Sky"

**Detail:** [sky-segmentation-quality.md](sky-segmentation-quality.md) · **Raised:** 2026-09-01, Steven's proposal after the guided-filter work

Let the photographer fix the mask by pointing at what is wrong, instead of
drawing a whole custom mask by hand. Sky is the nominated region; "Add to
Sky" grows it from where you click, "Remove from Sky" takes buildings,
ground and trees back out. The stopping rule is local: keep going while the
neighbourhood looks the same, stop at a contrast line, because a contrast
line is an object.

**Most of the engine already exists.** The guided filter shipped 2026-09-01
is an edge-aware propagator — it already takes a coarse region and snaps it
to the photograph's own edges. Pointing it at a user's scribble instead of
the model's output is a step, not a subsystem.

**Design notes, in rough order of how much they matter:**

1. **Corrections must be stored as INTENT, not as pixels.** A stroke list
   ("sky at 0.4,0.2", "not-sky along this path") re-applies against whatever
   mask the engine produces next; a baked mask dies on the next re-vote,
   grade change or model swap — and a model swap is on the roadmap. Getting
   this wrong means asking people to redo their corrections to get a better
   model. The tempting shortcut — seed a custom mask from the current Sky
   mask and let people edit that — works next week and severs the model link
   permanently. Don't.

2. **Click-to-correct before paint.** Every measured error sits within 50 px
   of the boundary, and the boundary is now snapped by the guided filter.
   What is left is the model being confidently wrong about a REGION — a dark
   roof read as sky, a bright cloud missed. That is one click, not a stroke.
   Keep a brush for what a flood cannot express (a thin railing, the gap
   between two spires), but the click is the primary gesture.

3. **Grow locally, not from the seed.** Compare each candidate pixel to its
   already-accepted neighbours, not to the original seed colour. A sunset sky
   is a gradient from gold to deep purple: a fixed tolerance from one seed
   either stops a third of the way up or leaks through a sunlit wall. Local
   comparison follows the gradient and still stops dead at an edge.

4. **Key on luminance, but pick the frame.** Luminance separates sky from
   land almost perfectly in daylight (0.4% distribution overlap) and
   collapses at night (37%) — see the findings doc. Because the camera is
   locked off, the correction only has to work on ONE frame and then serves
   the whole shoot, so the tool should run on a bright frame. The app can
   choose it: the 25 vote samples are already decoded, so scoring
   separability across them is nearly free. Saturation is the only signal
   that does not collapse and belongs in the mix as a tiebreak.

5. **Use the vote's confidence to triage.** The 26-level vote already knows
   where it is unsure, and the uncertainty sits exactly where the errors are.
   Surfacing "here are the four places I am not confident" turns an
   open-ended painting task into a short confirm/flip pass — a much better
   fit for something done once per project.

**Cost ladder:** local flood fill + guided snap, click only (small,
self-contained, most of the value) → stroke-based corrections stored as
intent (the schema work; the part worth doing properly) → confidence triage
UI (small once the above exists) → graph cut / GrabCut (genuinely better on
hard cases, no Apple builtin, a real port).

**Wrinkle:** drag on the preview is already taken by text placement, so this
needs an explicit mode. Fine on the Mac, more intrusive on iPhone.

### Design mirrors for the tabbed editor rail — the remainder after the editor redesign

**Raised:** 2026-08-31, out of the text-overlay spike · **Narrowed:**
2026-08-31 — macOS drawn (30b5836), then rebuilt for Text Features ·
**Narrowed again:** 2026-09-13 — the Editor tab redrawn on every platform
with the editor-controls redesign

The macOS Edit window's specs are current: `macOS/photo-viewer.svg` /
`.text.svg` / `.frames.svg` / `.masks.svg`, all four carrying the four-tab
rail, verified against the running app and ✅ in the macOS INDEX
(centre-snap guides, the More… popover, model-missing and mask-file-missing
states desc-only — draw them if they matter for sign-off). The iOS
`project-photo.viewer.*.svg` family was redrawn 2026-09-13 from the
redesign's boards and the running app (portrait, buttons, keyframes,
keyframes-empty, pads-off, color.wb, crop, presets, landscape and
keyframes.landscape; `expanded` retired), and iPadOS gained its first four
Editor-tab files (`project-photo.viewer.{landscape,keyframes,presets,crop}
.landscape.svg`). Still owed, one file each:

- **iPad portrait** — the DARK RAIL layout (settled 2026-09-13 over spec
  decision 9, which said the phone sheet; the iPadOS INDEX row is 🟡
  Planned). A bespoke portrait file once the rail layout is signed off on a
  device; until then the iOS side-rail files are the nearest drawing.
- **The Mac video editor** — no file exists; the macOS INDEX's keyframes
  row says the video editor reuses the same rail and panel with the VIDEO
  badge top-left of the pane and no Auto button / no Masks card
  (`mac-video-light.png`). Draw it as its own file rather than a note.
- **The iPhone Regions page** — DRAWN 2026-10-16 as its two sections
  (`iOS/project-photo.viewer.regions.portrait.svg`, `….regions.shapes.portrait.svg`,
  the Masks | Shapes split of Steven's consistency audit). Still undrawn:
  the Editor tab's Masks card on iOS — see *Masks as adjustment layers —
  iOS design pass* for the design decision that has to come first, and note
  the touch layouts' Masks card is a STOPGAP (`touchMasksCard`, below the
  picture while a grade is expanded and no group is open) that the boards
  do not show at all.
- The stacked layout's **Frames** page, never drawn on iOS.

### iOS tab host still folds tabs 5+ into UIKit's invisible "More" controller

**Raised:** 2026-08-30, while fixing the Collections phantom back button

The six-tab `TabView` makes UITabBarController fold Collections and Settings
into its legacy `UIMoreNavigationController` on iPhone — the system tab bar is
hidden, but the fold still happens. Its glass bar floated a phantom back
button over both tabs and pushed their content down a bar's height;
`hiddenMoreNavigationBar()` (`App/LetsLapseApp.swift`) now hides that bar and
disables its pop gesture with public API. The fold itself remains: folded
tabs live inside a navigation controller nobody asked for, one UIKit
behavior change away from a new artifact. The durable shape is the macOS
pattern — a ZStack + `switch selectedTab` (only the selected tab mounted,
paths already hoisted to ContentView) — at the cost of unhoisted per-tab
@State (Projects' filter/search text) resetting on tab switches, which is
what to weigh before doing it.

### Collections wide layout: bottom Add/Export row collides with the floating tab bar on iPad

**Raised:** 2026-08-30 (pre-existing; seen while verifying the up-the-fold rework)

`CollectionDetailView.wideLayout` pins "+ Add clips | Export collection" to
the bottom of the right column with 10pt of clearance. On iPad the floating
tab bar pill is wide enough to sit on top of the Add button (Export, further
right, stays clear). Needs tab-bar clearance like the portrait layout's
140pt spacer — or the row moved above the pill's band.

### Tall clips still own the whole portrait fold in the collection builder

**Raised:** 2026-08-30, out of the up-the-fold rework

A 9:16 clip in portrait fills the screen width by design ("never letterboxed
by default"), which at ~630pt tall pushes the caption row and timeline below
the fold — the one case the 2026-08-30 rework doesn't rescue. The "Apply
letterbox" pill already shrinks it to 240pt on demand. Decide whether tall
clips should default to the letterboxed preview (or a ~340pt cap) inside the
collection builder specifically; that reverses a deliberate v1 choice, so it
is Steven's call, not a drive-by.

### Render progress publishing storm — UI staggers during any render

**Detail:** [perf-audit-2026-08-29.md](perf-audit-2026-08-29.md) (finding A +
ranked fixes P1) · **Raised:** 2026-08-29

Every render publishes per-frame progress through `@Published` state on
`AppModel` itself, so each engine tick re-evaluates the whole mounted view
tree — plus an app-root `.onChange(of: model.progress)` and, on macOS, a
whole-log-file re-read per emit. Fix at the sink (5–10 Hz gate), move run
progress off `AppModel` onto a processing-only observable, ring-buffer the Mac
job log tail, and throttle the `ImageStacker`/`TimeSliceRenderer` emitters.

### Editor sliders unusable on big interval shoots — O(frames) body work + per-settle library persist

**Detail:** [editor-performance-plan.md](editor-performance-plan.md) ·
**Raised:** 2026-08-29 · **Stages 0–3 landed same day — Mac bench 4.8 →
58.4 ticks/s; on-device A/B on the iPhone 16 Pro (real 260-capture library,
1,250-frame shoot): 0.2 → 57.7 ticks/s, ~290×. The sibling audit's 10 Hz
progress gate landed with it after the 16 Pro recording of a blend start
freezing transitions for ~a minute. Same evening, the processing-flow pass
landed off that recording (plan doc header): hero-once-per-run,
`ProcessingProgressModel` (sibling P1.2), `source(for:)` existence tickets,
blend orchestration off the main actor + `.utility` workers — Mac A/B: main
thread during a live blend 100% busy → 6%; 16 Pro A/B (2026-08-30, real
1,249-frame shoot): main-thread share 15% → 3.4%, biased against the fix
(the before window missed the launch wedge). Fixed build installed on the
16 Pro. Owed: Steven's feel-check of the recorded flow + Cancel, iPad/12
Pro installs, stages 4–6, uncommitted.**

Grading sliders miss touch-downs and catch up seconds late on every device
(iPad M3 included — the mechanisms scale with shoot length and library size,
not silicon; photo-mode stills are unaffected). Six ranked mechanisms, the
top two measured: the editor rebuilds the full frame-URL list ~a dozen times
per slider tick on the main thread (10.9 ms/call at 1,480 frames, measured),
and every 100 ms debounce settle JSON-encodes the whole library on the main
actor, clears every project's size cache, and invalidates the entire mounted
view tree — which also fires a second hidden 1400 px render of the same grade
behind the cover and a per-frame `fileExists` storm in list bodies (the same
hot stack the sibling audit's 12 Pro trace caught). Plus: ~60 MB of Metal
scratch allocated per preview render (`restage()` unused by previews),
zombie renders holding the shared 4-wide media queue, RAW-decode-per-step
scrubbing, and the video editor swapping a fresh `AVVideoComposition` per
settle. Fix is staged Mac-first in the plan doc (seeded 1,480-frame bench +
AX-driven drags + Time Profiler gates); everything is shared code, so iOS
gets each win for free. Sibling: the render-progress storm entry above —
stage 6 coordinates both on the structural `@Observable` question.

### Standalone phone↔iPad transfer — make the pairing work without a Mac

**Detail:** [perf-audit-2026-08-29.md](perf-audit-2026-08-29.md) (findings
B–D, both measured runs, the on-device profile) · **Raised:** 2026-08-29
after a 5.1 GB iPhone 12 Pro → iPad pull ran hot, thermally stalled, and died
at 4.6 GB with `NWError 60`, discarding the staged tree. The Mac relay is a
bench workaround only — the iPad exists to remove the Mac dependency, so the
radio path itself is the product surface.

Measured basis: same phone/project did 12.6 MB/s over USB (thermal ≤2) vs
7.4→1.3 MB/s over Wi-Fi (thermal critical in 3 min), ack window pinned full
both times — the radio path is the bottleneck and the heater. The data
connection is already infrastructure-only; the AWDL duty is the *three*
side-radios (client browser scanning + both idle listeners advertising).

- **Phase A (started 2026-08-29):** negotiated-interface logging on both
  ends, client browse pause during pulls, both idle listeners withdraw their
  Bonjour advert while a transfer is in flight
  (`llProjectTransferPullState`), keep-awake on both roles, per-file progress
  emit throttled. Acceptance test: the same 5.09 GB pull, instrumented.
- **Phase B — resume (plan §4):** `have` set on `requestTransfer`, keep
  partials on failure, auto-reconnect; turns a dropped hour-long pull into a
  30-second reconnect. Friendlier failure copy than raw `NWError 60`.
- **Phase D — direct peer-to-peer (started 2026-08-29):** the field case was
  broken by one missing flag — discovery was P2P-capable but `PTLink`'s data
  connection never set `includePeerToPeer`, so two devices with no shared
  network would find each other and hang at pairing forever. Flag added; the
  `via …` log names the winning path (`awdl0` = direct). Field validation
  pending (cross-SSID bench test = a no-router simulation). Later: consider a
  "direct connection" affordance if the framework prefers a bad AP over a
  good AWDL path in practice. Same gap likely exists in the camera remote's
  `LocalNetworkTransport.connect` — audit separately.
- **Learned on the bench (2026-08-29 evening):** thermal was the *casualty*,
  not the cause — a cool-pack run at thermal 0 crawled at the same 1 MB/s.
  The home network is 2.4 GHz ch11/20 MHz ("blanickaback"), and an
  infra transfer crosses that channel twice; single-digit-Mbit reality. The
  fast run was USB (wiredEthernet), never Wi-Fi.
- **Phase C:** serving-side UI churn (sharing chip out of ProjectsView's
  observation, catalogue-walk TTL), screen-dim during transfers (design
  pass: thermal/interface/rate readout in both transfer UIs), and the
  `cleanUpOnDisappear`-never-stops-the-camera backstop.

Open questions for the next instrumented run: infra band/RSSI vs yesterday,
charging-heat contribution (both measured runs were cabled = charging), and
whether advert-quiet alone recovers most of the rate.

### Time slicing — the time gradient that scrolls across the frame

**Detail:** [time-slicing.md](time-slicing.md) · **Raised:** 2026-08-28 ·
**Stages 1–4 landed 2026-08-28 (engine, orchestration, verifier, Adjust UI),
plus the same-day first-output review round (plan §7a) — UI sign-off + SVG
mirrors, the stage-5 processing loader, then feathered edges (promoted) open**

*Review round: reading order flipped to earliest-first (default
`newestEdge` .right/.bottom, UI control "Time starts"); the primary temporal
control became **Spread as % of the clip** (seeded ~25%, amber under 5%,
frames stay the stored recipe via exact two-way `TimeSliceGeometry`
mapping); the "1/10-resolution animation" and "units bug" findings dissolved
on probing — the registered files are full 12 MP and the sampler shifted
exactly the commanded 30 frames (the reviewed .mov was a transcode; the
sub-frame lag was luma-measurement degeneracy, which also forced an
overlap-floor + first-difference fix into `timeslice_report.py`).*

*Stage 3 E2E on the real Mac library: one headless Create
(`LL_ADJUST=stills LL_TIMESLICE="segs:8,lag:3,…" LL_ADJUST_CREATE=1`)
registered three blends on the newest dawn shoot — regular clip (no recipe),
329-frame sliced animation (350 − the 21-frame spread, exact) and poster,
both recipe-carrying and recipe-named. `slicing` phase + progress band,
`openBlend` rehydration, Cancel bridged to the renderer. Mirror debt for the
sliced rows' project-detail copy rides stage 4's design pass.*

*Landed: `TimeSlice.swift` + `TimeSliceRenderer.swift` in the Kit (25 tests,
all numeric — bands measured against the commanded master frames), `lapse
slice` in the CLI, `tools/timeslice_report.py` (independent ladder
measurement — `TIMESLICE PASS` at exact commanded slope on rendered slices,
INCONCLUSIVE by design on flat scenes). Real-footage E2E: the 1,587-frame
12 MP "Blended 10 long" blend sliced in 72.6 s at 265 MB peak — flat memory
measured true against a ~1.1 GB cycling spool. One real trap re-found:
`FileHandle.read`'s autoreleased Data made the spool loop's memory track
bytes read 1:1 — the transfer pump's exact bug — fixed with a per-frame
autoreleasepool. No iOS anything touched, per the sequencing decision.*

Partition the output frame into N bands, each sampling a different point on
the source timeline (per-band frame lags), so a sunrise travels across the
frame during playback; the single-frame variant is the whole-day-in-one-photo
poster. Interval and Video shoots, inside `+ New blended clip`. The plan doc
answers the brief's seven open questions from the code and overrides the brief
twice, both load-bearing: the §4.7 "bands not frames = one frame of memory"
claim is wrong for the animation (true only for the poster — the honest floor
is ~half the spread, so the design is a banded ring-file spool on disk with
flat RAM), and stage 1.5 moves from a pre-encoder tap to the **last tail pass
over the finished blended clip** — the only point where every engine converges
on uniform, final-geometry, grade-baked frames (mixed-resolution ramp shoots
are per-segment sized at the tap; the Mac runner blends out of order). That
placement also makes the parked "re-slice an existing blended clip" path the
same code minus UI, and dissolves the burst-resolution-straddling question.
Sliced outputs register as ordinary `BlendProject`s (animation `.video`,
poster `.image`), so archive/transfer/storage/delete are inherited with zero
allowlist changes. Sequencing decided 2026-08-28: **build first, macOS first**
— engine stages verified through Kit tests, a new `lapse slice` subcommand and
the Mac app, no iOS simulators downloaded for this job; UI later, code-first.
Display names carry the recipe (`timeslice-vert-left-segs_24-lag_2`; width
auto-calculated). All seven brief questions answered 2026-08-28 (offsets in
frames · trim · full-source PNG poster · master resolution, no upscaling ·
frame-space ramps), and the Adjust preview became the **§6a processing
loader**: every blend run's Processing hero builds up band by band — a real
full-source time slice of the shoot at the output's aspect, bands jumping in
with progress — with the checklist card moved above Cancel and the cancel
caption removed. Still open (plan §9): whether the throwaway master forces
`hevcMain10` when "Include regular timelapse" is off.

### Import a project from another device (local network)

**Detail:** [project-transfer-plan.md](project-transfer-plan.md) ·
**Raised:** 2026-08-27 · **Phases 1–3 landed, all uncommitted** ·
*revised 2026-08-27 — payload strategy, resume, AirDrop/USB*

**Phase 3 landed 2026-08-28 — every direction now works.** `ProjectTransferServer`
widened to `#if !os(watchOS)`, so a Mac offers its library through the same
listener, the same chip in the same Projects header, and the same Settings ▸
Advanced opt-in. Device identity is `Host.current().localizedName` on macOS
(`UIDevice` on iOS) and the model string picks the picker's glyph.

**The one genuinely different piece is the stand-down.** iOS gets one free —
the app backgrounds and the listener stops — but a Mac scene never backgrounds,
so an armed Mac would advertise its whole library until the app quit. The rule
is `ProjectTransferServer.idleTimeout`: 15 minutes with nobody connected and it
stops itself, the clock reset by anything meaning a human is still present
(arming, a peer connecting, a transfer finishing). It applies on iOS too — a
good second rule there, just not the only one.

**Verified 2026-08-28, iPad Air M3 ← this Mac:** "Blended 10 long" — 5.91 GB,
1,588 source files plus its blended clip — installed into the iPad's library.
Peak serving footprint 223 MB, ack window bounded at 33 MB.

**Serving throughput on a Mac is bounded by wherever the library lives**, and
this was demonstrated the hard way: on the old USB drive (**692 KB/s raw**) the
pump managed 0.7 MB/s with its window sitting at 1–6 MB of 32 — starved by disk,
not throttled by protocol. On the SSD that replaced it the window runs full
(27–33 MB) and the bottleneck moves to the receiving device's Wi-Fi. Worth
knowing before anyone reads a slow Mac→iOS transfer as a network problem: check
the window depth first — low means disk, full means wire.

**Phase 2 landed 2026-08-28.** The import client is now every platform that has
a library, not just the Mac: `ProjectTransferClient` widened to
`#if !os(watchOS)`, and the whole flow moved into one shared
`App/ProjectTransferImportView.swift` that macOS hosts in its `Window` and iOS
and iPadOS present as a sheet. Create's **"Import a LetsLapse project…"** row is
now the single door on both platforms — it asks *From a file…* or *From another
device…*, which keeps `.lapse` import where it has always been and gives the
network path a home that isn't a menu bar. Also in: a free-space refusal checked
before a byte moves (and flagged on the project row itself, which matters far
more on a 128 GB phone than on a Mac), and `LL_TRANSFER` as an iOS launch hook.

**Verified 2026-08-28, iPad Air M3 ← iPhone 12 Pro over Wi-Fi:** "Long psycho
i12", 7.33 GB across 2,869 files, installed into the iPad's library with
`Incoming/` swept clean afterwards; the serving phone's footprint peaked at
78 MB and the ack window never exceeded 28 MB against its 32 MB bound.
Throughput ranged 14 MB/s down to 1 MB/s and back as Wi-Fi and the 12 Pro's
thermals varied — flat memory throughout, so that is the wire, not the engine.

**Mac→iOS is Phase 3 above, and now works.**

**What Phase 1 shipped**, verified end to end (a project moved simulator→Mac
and every file matched the manifest byte for byte, and again through the real
Import window): `AppModel.LibraryActivity` and all its registration sites ·
`Shared/ProjectTransferProtocol.swift` (typed 1+4-byte framing, control /
data / cancel) · `ProjectTransferServer` (iOS) · `ProjectTransferClient` +
`Remote/ImportWindow.swift` (macOS) · `"Incoming"` in `libraryItemNames` ·
`ProjectArchive.transferableSubfolders` · the `importProject` split into
`installStagedProject` · `tools/transfer_probe.swift` · the SVG mirrors.

**Two deliberate departures from this plan, both narrowing:** the service is
`_letslapse-xfer._tcp` and the salt `…transfer.v1` (the plan says
`_letslapse-library._tcp` / `…library.v1`); and **`requestTransfer` carries no
`have` set, so there is no resume** — a dropped pull discards its partial tree
rather than stranding gigabytes nobody can spend. Resume is §4 and needs the
vocabulary to grow the `have` list; `Incoming/` already has the right shape,
the right home and the 24-hour launch sweep for it.

**Device-verified 2026-08-27 on the iPhone 16 Pro over USB:** an 11 GB project
(612 files) moved byte-for-byte in 267 s at 41 MB/s with the app's peak
footprint at **90 MB**; a client killed at 25% aborts the server in 0.7 s and
leaves it serving normally; 293 projects list in ~0.4 s; the real Mac Import
window completed a phone→Mac import end to end. The device run found three
bugs a simulator structurally cannot (§3's semaphore recipe doesn't bound
anything, `FileHandle.read`'s autorelease made memory track bytes read 1:1, and
a cabled device's two-interface race broke newest-wins) — all fixed, all
written up in the plan doc's header.

**macOS Local Network permission, learned the hard way 2026-08-27.** It is
granted per COPY of the app, keyed on the binary rather than the bundle id, so
every build from a new location becomes a new grantee and the Settings list
fills with identical LetsLapse rows — all switched on, none of them the one
running. Two consequences now handled in code: `NWBrowser` never recovers from
`.failed`, so the Import window rebuilds it every 2 s and picks up a
newly-granted permission on its own (it used to need a close and reopen); and
the refusal screen names the running copy's path, offers Show in Finder, and
opens Settings via the `privacy-localnetwork` anchor. **`tccutil reset
LocalNetwork` does nothing** — Local Network is not a TCC service on macOS
(`kTCCServiceLocalNetwork` is absent from `tccd`), so there is no CLI reset and
stale rows can only be left to age out. Running one copy from one fixed
location is what stops them accumulating.

**Thumbnail coverage — fixed 2026-08-28.** Tiles no longer ride with the list.
Each row asks for its own as it appears (`requestThumbnail` → `PTThumbnailReply`)
and the serving device GENERATES one when its cache has none, persisting it
under the same key the local grids read — so it costs one decode ever, and the
local Gallery gets it for free. That is the §2 design, and it fixes the real
problem: the old eager path was capped not by its 3 MB budget but by coverage,
because `DiskThumbnailStore` only holds a tile for an asset some grid has
actually drawn. Measured on this Mac: **79 of 79 rows drawn**, 1.5 MB of tiles,
10.3 s on the first pass and instant on the second; visually confirmed on the
Mac's picker against a serving iPad, including three projects that had arrived
by transfer minutes earlier and had never been drawn locally.

**Still owed:** iPad→Mac (every Mac-side run so far has been from an iPhone).
Settings ▸ Incomplete Transfers is not built: with no resume there is nothing
to resume, and the sweep reclaims the disk. Resume itself (the `have` set) is
the remaining §4 work.

Move a ~1–20 GB project device-to-device over the local network with no
intermediate file on either side: iPhone/iPad serve behind a six-digit code,
Mac/iPhone/iPad pull. A new `_letslapse-library._tcp` listener, deliberately
separate from `CaptureRemoteListener` (different lifetime, different grant —
serving the whole library is not the same act as driving the shutter), and a
typed length-prefixed frame format carrying JSON control beside raw payload.

**The payload is files, not an archive.** lzfse over DNG/ProRes saves close to
nothing, so the compression pass buys a rounding error and costs heat on a
thermally marginal phone — while file-by-file makes the transfer **resumable**
with the filesystem as its own ledger (stage into `Incoming/<projectID>/`,
`.part` until complete, reconnect with the set you already hold). A sequential
Apple Archive stream has no "start at entry N", so an interruption at 90% throws
away 90%; that is the trade this reverses. Phase 0 measures the real compression
ratio on Steven's own footage to confirm it before committing.

**Prerequisite for everything else:** the app has no central busy flag — capture
lives in `CameraController`, blending in `AppModel.stage`, and both archive
exports in view-local `@State` — so a `LibraryActivity` registry lands first.
Two smaller traps already identified: `"Incoming"` must join
`StorageLocation.libraryItemNames` or a storage move strands a half-finished
12 GB transfer, and the `["source","blends","notes"]` install allowlist must
become one shared constant or untransferable bytes get sent and then deleted.

**AirDrop already works** via the share sheet and needs no work — with the
caveat that it materialises the whole `.lapse` to temp first (peak disk ≈ 2×,
though `exportProject` refuses cleanly when there is no room). **USB is free**:
listening on all interfaces means a cabled iPhone is found by the Mac's browser
with no protocol change — the only work is a picker label, and what interface
type a tethered device reports is a hardware check, not an assumption.

Phased iOS-serve → Mac-import (**done**), iOS import (**done**), Mac serve
(**done**). Both phases' UI was built app-first at Steven's direction and mirrored
in the same unit of work: `iOS/projects.sharing.portrait.svg`,
`iOS/settings.advanced.portrait.svg`, `iOS/create-home.import-source.portrait.svg`,
`iOS/library-import.browse|progress.portrait.svg` and the five
`macOS/library-import.*.svg` files.

### Holy Grail ramp actuation: bench verification on both pipelines

**Detail:** [holygrail-ramp-actuation.md](holygrail-ramp-actuation.md) ·
**Raised:** 2026-08-27 · **Code landed 2026-08-27 — verification owed**

*Shipped on `ios-app`: the JPEG live-blend path now arms the ramp AFTER
`lockConstituentSwitchingForRun()` rather than ~1.3 s before it;
`applyHolyGrailExposure()` returns a named outcome instead of three unlogged
early returns, with one bounded retry folded into the existing settle hold;
and both blend controllers now report a ramped run whose commanded exposure is
nil (`RAMP NOT DRIVING`, plus `kind: "ramp"` in the `issues[]` trail on the
JPEG side).* The bug: three consecutive Dynamic runs on the 16 Pro logged a
ramp and drove nothing — engine target and delivered frames finished 4.3 stops
apart with `EXPOSURE DIVERGENCE` appearing zero times, because a nil commanded
target skipped the guard that was supposed to catch exactly this. Owed before
this leaves the list: **(a)** a bench run on each pipeline (JPEG, then DNG
output enabled) against the pass conditions in the brief — in particular
frame 0's ISO/shutter within a quarter stop of frames 1–3, which is the
regression test for the original purple frame; **(b)** confirm or kill the
hypothesis that a virtual device with constituent switching unlocked is what
refuses `.custom` — the fix does not depend on it, but the next person's
mental model does; **(c)** the product call on whether a run whose ramp cannot
actuate should refuse to start rather than only saying so in the log.

### Dim-screen-during-shoot: mirrors, Watch verification, and the composed A/B

**Detail:** [fieldtests/2026-08-25-thermal-bench.md](fieldtests/2026-08-25-thermal-bench.md) ·
**Raised:** 2026-08-25 · **Implemented 2026-08-25 (code-first per Steven) — mirrors + follow-ups owed**

*Shipped on `ios-app`: Settings ▸ Advanced ▸ "Dim screen during shoot" (ON by
default), `ShootScreenDimmer` (brightness floor + black cover + tap-to-peek +
restore on stop/exit/background; one `ShootDimming` modifier because
CaptureView's body sits at the type-checker's budget), Watch toggle in the
recording controls page, wire command `setDimDuringShoot` (the one setter
accepted mid-run, by design), `dimDuringShoot` in the state frame, and
`--dim on|off` in shoot.py run+fleet. Bench-verified: the A/B where dim-ON
completed a 20-min psycho arm the matched dim-OFF control could not
(12 Pro, veto at T+18.2).* **2026-09-05: (a) is superseded for iOS** — the row has been
redesigned into a Settings ▸ Display section and renamed *Blackout
viewfinder*; see the Display job at the head of this list, which carries the
mirrors (including the blacked-out screen itself, drawn for the first time)
and the answer to Steven's green-indicator question. Owed before this leaves
the list: **(a)** SVG mirrors after sign-off — the watch controls page, which
now waits on that rename;
**(b)** Watch-side verification on the real wrist (toggle round-trip,
pending states); **(c)** repeat the A/B under the monitor test card's
constant light (today's evening pair carries an ambient confound the
result survived but shouldn't have to); **(d)** the composed test: Safe +
dim vs psycho + dim on the 12 Pro — Safe attacks the floor load, dim the
OS margin, and the field default should be whichever pair holds a 2-hour
run.

### The 12 Pro locks whenever LetsLapse dies hot — and Never doesn't matter

**Raised:** 2026-08-25 · **Not started**

Observed ≥6× today (5 thermal vetoes + one post-collection console-detach
kill after a *clean* arm): whenever the app dies on a hot device the phone
ends up locked, despite Auto-Lock → Never, and a locked device refuses
`devicectl` launches — an unattended rig that dies stays dead AND
unreachable. Steven's correlation: it never locks otherwise; once woken it
stays awake. Mechanism unpinned. Discriminating test queued: hand-launched
short shoot + normal exit (cool, then hot) vs devicectl-launched ditto —
separates "dev-tools launch" from "app death" from "hot at death". Whatever
the mechanism, the suspension-lifecycle job (below) should treat
"post-outage device may be LOCKED" as a first-class state in its recovery
design, and the field checklist gains: physical access is the only cure.

### `collect_arm` can hand back the previous run's capture log

**Raised:** 2026-08-25 · **Not started** · small

`shoot.py`'s `collect_arm` pulls the newest `capture_log.json` on the
device; an arm that died mid-run registers no project, so the pull silently
returns the *previous* run's log as if it were this one — bit twice today
(Phase A returned the morning field log; the dim-OFF control returned the
dim-ON arm's log, nearly inverting the A/B verdict). Fix: parse the pulled
log's `startedAt` and require it inside the arm's window; otherwise report
"no capture log from THIS run — the arm died; see the liveblend experiment
log" (which the same collection already pulls and which is the honest death
record).

### Holy Grail ramp servo limit-cycles against the ISP's exposure quantization

**Detail:** [fieldtests/2026-08-25-dawn-scheduled.md](fieldtests/2026-08-25-dawn-scheduled.md) §2 ·
**Raised:** 2026-08-25 · **Implemented 2026-08-25 evening — bench validation owed**

*Shipped in `HolyGrailRampEngine`: deadband (0.12 stop) + 3-window dwell +
10-window reversal refractory + 1-stop emergency bypass, on for every
Dynamic run, zero-parameters = bit-identical legacy (33 legacy tests
untouched, 4 new gate tests). Worst case at the coarsest latch region is a
~40 s sub-visible breathing instead of per-window flicker. Owed: the
test-card scripted-ramp run through the short-shutter region, gated by
`source_flicker_report.py`, then a real dawn arm and one DNG confirmation
arm.*

The 2026-08-25 iPad dawn run carries 13 oscillation events (up-down-up
exposure pumping, ~0.09–0.16 stops per flip): at short shutters the ISP only
latches coarse discrete exposure states (0.18–0.37 stops apart at the ISO 18 /
sub-200 µs end), the wanted exposure sits between two of them, and
`HolyGrailRampEngine.advance` has no deadband, no hysteresis and a one-window
measurement delay — so the servo flips between the two latched states every
window. Fix in the Kit: commit a move only past a deadband (~1/6 stop) that
has persisted K≈3 consecutive windows in one direction (dwell), hysteresis
sized above the local actuation quantization, an emergency bypass for >~1-stop
errors. Unit tests: synthetic quantized actuator under a slow ramp → monotone
steps, zero steady-state toggles; constant scene stays a no-op. Verify on the
monitor test card's scripted brightness ramp, then a real dawn arm. Gate
before/after with `tools/source_flicker_report.py`. Policy-only change — no
bracket construction or device-write path touched, so DNG capture is
structurally unaffected; run one DNG arm to confirm.

### Dynamic (holy grail) runs must end where AE would meter the ending scene

**Detail:** [fieldtests/2026-08-25-dawn-scheduled.md](fieldtests/2026-08-25-dawn-scheduled.md) §1 ·
**Raised:** 2026-08-25 · **Implemented 2026-08-25 evening — bench validation owed**

*Shipped: the anchor drifts toward the device AE's own absolute opinion
(`exposureTargetOffset`-derived `aeSceneEV`, bias-inclusive) at a hard cap
of 1/20 stop per window with a 0.25-stop deadband and its own EMA — an
outer loop an order of magnitude slower than the servo, so the 2026-08-15
runaway class is excluded by construction; the absolute reference also
cancels the luma meter's ×1.75 crush amplification. Engine: shared, so DNG
and JPEG paths both fix at once; without an AE reading the anchor holds as
before (3 new Kit tests; `holygrail: anchor drifting` LLog when the gap
exceeds half a stop). Owed: the test-card dark→bright scripted ramp ending
within ~1/3 stop of a fresh-AE control, then a real dawn.*

The frozen-anchor dark run: `anchorsToSeedExposure` locks the seed frame's
rendering for the whole run, so a 2 h 17 m sunrise ended 6.1 stops darker than
the same scene's fresh-anchor exposure (control shoot 1b), amplified 1.75× by
the whole-frame mean-luma meter's non-invariance (residual loop gain 0.43).
Two-part fix: (a) let the anchor drift slowly (~1/20 stop/window cap) toward
consistency with the device's live AE opinion (`exposureTargetOffset`), so the
run converges on AE's rendering without frame-visible steps — designed against
the 2026-08-15 positive-feedback runaway (drift gain far below unity, Kit
regression `testAConstantSceneNeverMovesTheRamp` plus a drift-converges test;
(b) make the meter clip-aware (trimmed/percentile luma) to cut the residual
gain. Needs the test-card bench (scriptable light curve) for closed-loop
validation before a dawn. Diagnostic that found it: `measuredEV − appliedEV`
flat at −2.81 all run. Related: the scene-referred-meter note in the JPEG WB
brief.

### A suspended shoot must die honestly or resume deliberately — never zombie

**Detail:** [fieldtests/2026-08-25-dawn-scheduled.md](fieldtests/2026-08-25-dawn-scheduled.md) §3 ·
**Raised:** 2026-08-25 · **Not started**

iPhone 12 Pro, unthrottled 3 s: thermal critical at +16 min, iOS forced the
cool-down lock at ~+32 min, the app suspended for ~103 minutes (proven by
`procMs` 285 s across a 108-min wall gap), and the run neither ended nor
resumed — window advancement is frame-driven and the watchdog clock pauses in
sleep. On wake the backlog close-storm fed `consecutiveProcessingFailures`,
which killed the run one second after it had just delivered a good frame, and
the resumed camera was silently back in plain AE (frame 635). Work: detect
the outage (interruption notifications + wall-vs-monotonic gap at wake) →
`issues[]` entry with the real reason and gap; backlog catch-up windows never
count toward the kill guard; on wake either re-assert the ramp's custom
exposure or end as `endReason: systemPressure`; author EXIF DateTimeOriginal
from `capturedAt` so late-written windows carry capture time (rides the JPEG
EXIF job). Mirror in both blend controllers. Plus prevention: thermal input
to the AIMD ceiling (step down at serious, floor at critical) and the planned
starvation repace, so unthrottled degrades instead of summiting into the OS
veto; scheduled unattended shoots should warn on (or default away from)
unthrottled on OIS-class phones.

### 12 Pro OIS park at thermal critical — mitigation decision

**Raised:** 2026-09-02 · **Steps 1+2 implemented 2026-09-02 — bench envelope pending** · report:
[2026-09-02-framing-shift-pattern.md](fieldtests/2026-09-02-framing-shift-pattern.md) ·
decision + implementation notes:
[2026-09-02-framing-shift-decision-analysis.md](fieldtests/2026-09-02-framing-shift-decision-analysis.md)

*Shipped on `ios-app` (uncommitted): the blend tap streams at twice what the
depth needs instead of the pinned rate, and drops to the depth's need when
the camera's `systemPressureState` reaches serious (Apple's prescribed
mitigation); iPhones end any run at device-wide thermal critical with
`endReason: tooHot` and the last two outputs + sidecar lines dropped, and
refuse to start there; per-window camera pressure in both logs. Verified on
the 12 Pro: stream 10 → 1 fps at depth 1 @ 2 s, `simulateTooHot` (DEBUG
remote command) ended a 23-window run at 21. Owed: the 2 h × 3 warm-ambient
envelope arms, the design mirror for the idle thermal chip (never drawn),
and a decision on the open-ended depths' serious-pressure rate (3 fps).*

`tools/framing_shift_report.py` (new) swept every project with JPEG sources
(28 projects, ~17 k frames): all six persistent framing steps in the corpus
are on the iPhone 12 Pro, all land in a window at thermal **critical** (0 over
2653 serious frames), and in the three post-gate runs the step sits in the
`serious → critical` transition window itself. Each is a pure 44–64 px
gravity-axis translation with identical lens f-number and dimensions either
side, so it is the lens-shift OIS actuator dropping to its gravity stop — no
API controls it. The brief's four software suspects (geometry change, implicit
EIS, constituent hand-off, GDC toggle) are each ruled out in the report.

Decision owed (Steven), then build — no post-capture reframing by design:
keep the phone out of critical (thermal → AIMD ceiling, warn on Dynamic/
unthrottled for OIS-class phones in scheduled shoots), surface the gate's
`framingChanged` on the capture screen + Field Notes, optionally pause at
critical on OIS-class devices (the lens re-centres when the servo returns),
and a bench repro on the test card: 12 Pro virtual-triple vs physical-wide
pinned, and a 16 Pro driven to critical (never reached in any logged run —
its sensor-shift immunity is plausible, not proven).

### Pin digital stabilization off on tap connections, and log it

**Raised:** 2026-08-25 · **Not started** · small

The 2026-08-25 investigation re-confirmed the interval/blend frames can never
be digitally stabilized today (only `movieOutput` ever gets a stabilization
mode; data-output connections default off) — but that guarantee is implicit.
Set `preferredVideoStabilizationMode = .off` explicitly on the liveBlend /
test-card / framing tap connections where supported and record it once in the
session log, so the next tripod-jump investigation (they recur: Praha
2026-08-23, dawn 2026-08-25 — both were OIS hardware sag at thermal critical,
which has no API off-switch) starts from a logged fact instead of a code read.

**Raised:** 2026-08-24 · **Implemented 2026-08-24 — device verification pending**

*Shipped on `ios-app`: the frame-alignment gate (`FrameAlignmentGate` in the
Kit, wired into `LiveBlendController`; rejects confidently-displaced frames
before they ghost a stacked window — the Praha 2026-08-23 OIS-sag events,
measured at ~63 px vertical at thermal critical), honest per-window
`rejectedByAlignment` stats plus a machine `issues[]` trail in
`capture_log.json` (thermal, framing glitches, constituent hand-offs, end
reason), run-scoped constituent-switch locking, the idle thermal warning chip,
and the full Field Notes flow (audio/issue/text notes per project in `notes/`,
both entry points, on-device speech review). Kit tests + sim E2E pass.*

Still owed before this leaves the list: **(a)** bench repro on the 12 Pro —
heat to critical with back-to-back runs, tripod on a static scene, expect gate
rejections logged and clean output; and a nominal-thermal control run with
**zero** false rejections (the gate must never thin a healthy shoot);
**(b)** a `.lapse` export→import round trip carrying `notes/` (the import
allowlist fix); **(c)** the spoken-memo → transcript-prompt path on a real
device (sim lacks on-device recognition); **(d)** SVG mirrors after UI
sign-off — capture-screen thermal chip, project-detail notes rows, the
field-note flow screens (no iPadOS/macOS project-detail SVGs exist at all —
pre-existing gap).

### Interval shoots get the video "New blended clip" screen

**Detail:** [interval-adjust-unification.md](interval-adjust-unification.md) ·
**Raised:** 2026-08-24 · **Phases 1–2 implemented 2026-08-24 — phases 3–4 open, phase-2 sign-off pending**

*Phase 2 (2026-08-24, code-first per Steven): interval shoots now get the
real warp timeline — per-stretch **blend depths** ("5:1" chips, custom to the
frame count) absorbing the old slider, the capture-clock axis (frame-count
fallback), the "One long exposure" mode row, the unified estimate card, and
wide layouts. `IntervalWarp` compiles the schedule in the Kit (trivial
timeline ≡ the old constant schedule, per-stretch clock retiming);
`stackSequence`/`stackSequenceLinear` take `customWindows`. Verified: Kit
tests, three platform builds, headless Mac E2E on the real library (303
photos → 101 frames @ depth 3, timed from capture, warp in the recipe), Mac
wide + iPhone narrow screenshots via the new `LL_ADJUST=stills` /
`LL_ADJUST_CREATE=1` hooks. Owed: Steven's sign-off on the built UI, then
the SVG mirrors (`adjust.photos.portrait.svg` marked stale in the iOS INDEX;
iPadOS/macOS have no adjust SVGs — pre-existing gap), and a device pass.*

*Shipped on `ios-app`: every interval-style run now writes `frames.timestamps`
(plain photo-timer runs in `CameraController`; blend runs in both blend
controllers, off for Holy Grail where the ramp owns the file); stills projects
get probed `sourceWidth/Height` and a sidecar-derived `sourceDurationSeconds`
at registration, import, and a one-shot launch catch-up; and the shared stills
axis exists as `FrameAxis` in the Kit (photo editor lifted onto it,
`StillsPreviewLoader` staged beside `WarpPreviewLoader` for phase 2).
Deliberately invisible: badge/header lines are kind-gated so the new fields
change no screen. Side effect by design: fresh plain-interval blends now lay
out on the real capture clock (`ImageStacker` already honoured a covering
sidecar) — even pacing maps to the constant layout, so only genuinely uneven
shoots read differently, which is the sidecar's whole point.*

Verified 2026-08-24: Kit tests (13 new `FrameAxis` cases) and iOS-sim, macOS
and device builds all pass; the stills probe ran against the real Mac library
— 47/48 stills projects gained oriented dimensions (the 48th has its frames
missing on disk, correctly left nil), and exactly the 32 sidecar-backed
projects gained durations with none invented and all 14 video projects
untouched. Still owed for phase 1: one live interval run confirming
`frames.timestamps` lands in a fresh project's `source/` — the phase-1 build
is **already installed on the iPhone 12 Pro**; the phone was locked at bench
time, so unlock it and run
`./remote_probe <code> "setIntervalMode:basic,setFramesPerBlend:1,setIntervalSeconds#1,wait@1,startRecording,poll@2x6,stopRecording"`
(and once more at `setFramesPerBlend:3` for the blend pipeline).

Then phases 3–4 — spatial unification (reframe/canvas on stills renders,
codec chooser on both stills paths; grade maps turned out already unified:
the stacker's grade hook was source-anchored all along), then retiring the
`.photos` branch once Scanner is diverted to its own configure surface. Each
UI phase starts with the design-sync question.

### Field notes ↔ engine issue trail tie-in

**Raised:** 2026-08-24 · **Not started** · small

`capture_log.json` now records machine-detected issues (`framingGlitch`,
`thermal`, …) and Field Notes lets the user log the same vocabulary by hand
("Jumped frame(s)"). Two natural joints, deliberately not built yet: a
finished run whose log carries alignment/thermal issues could pre-tick the
matching Log Issue labels on the New-blended-clip screen, and the project's
notes list could surface the engine's own issue trail alongside the
hand-written notes. Design question first: whether machine entries live in the
same list or a separate "what the engine saw" section.

### JPEG Holy Grail locks white balance, and writes no EXIF

**Detail:** [jpeg-holygrail-wb-brief.md](jpeg-holygrail-wb-brief.md) ·
**Raised:** 2026-08-23 · **Implemented 2026-08-23 — device verification pending**

*Jobs A (slew-limited WB tracking for JPEG runs; DNG untouched via an explicit
`rawPipeline` flag) and B (EXIF authored on blended JPEGs) are implemented on
`ios-app`. Still owed before this leaves the list: a dawn/dusk JPEG arm on
device (WB tracks, EXIF present, flicker gate passes) and a DNG arm diffed
unchanged against a pre-change run. Job C (scene-referred meter) remains
record-only.*

`applyHolyGrailExposure()` sets `whiteBalanceMode = .locked` on every ramp write
and nothing restores AWB until the run ends, so the 2026-08-23 `jpeg sunrise`
shoot rendered two hours of sunrise through sodium-vapour gains: red ends at
**14 of 255 code values** — quantised away, unrecoverable in 8-bit. Acceptable
for DNG (grading latitude, and the stability is wanted); a show-stopper for
JPEG. Separately, the JPEG blend output is written with a GPS dictionary and
nothing else, so it carries no `DateTimeOriginal`, `ExposureTime`, `ISO` or
`FNumber` — the DNG author writes a real EXIF IFD, JPEG never has.

**The trap:** `applyHolyGrailExposure()` is shared by both pipelines, so a naive
edit changes DNG too — the fix has to be conditioned on the active pipeline.
The brief also records what is *not* wrong: the ramp did not run away (it held
to 0.12 stops over two hours), and the darkness is the seed anchor working as
designed.

### Capture Flat is dead on the blended JPEG path, and unlogged

**Detail:** [capture-flat-jpeg-brief.md](capture-flat-jpeg-brief.md) ·
**Raised:** 2026-08-23 · **Implemented 2026-08-23 — device verification pending**

*Jobs A (log truth: `captureFlat`, honest `captureMode: dynamic`) and B (flat
graded on the window's half-float mean, one 8-bit quantise, same curve as the
photo path) are implemented on `ios-app`; Kit tests cover the float finalize.
Still owed: re-run the §1 A/B on device — expect saturation ≈×0.80, contrast
≈×0.90, `captureFlat` in both logs — plus the shadow-push latitude check. Job
C (sensor-side probe) is open, and one product gap surfaced: the blend-strategy
picker only reaches the DNG pipeline; JPEG Auto always runs Zone.*

A measured A/B (projects `JPEG flat` / `JPEG non flat`, 2026-08-23, iPhone 16
Pro, Interval · JPEG · Psycho · Dynamic) came out pixel-identical: the blended
JPEG writer never reads the Capture Flat flag — the toggle only works for
photo-output stills and video. Where it does run it is a save-time re-grade of
the finished 8-bit JPEG (decode → grade → second lossy encode), which is the
post filter the setting exists to avoid. And no still shoot records the setting:
`capture_log.json` has no `captureFlat`, its `captureMode` is hardcoded
`"interval"` (Dynamic runs are indistinguishable), and `algorithm` says `zone`
for every Auto run. The fix that matters: apply the flat curve to the blend's
existing **float32 mean** at finalize — one quantisation, in flat space
(`finalizeMean` → `encodeGamma` already owns this) — which is metering-neutral,
unlike any tap-encoding change. Related, and downstream in value of, the WB
brief above.

### Storage accounting, and the Settings storage card

**Detail:** [storage-accounting-job.md](storage-accounting-job.md) ·
**Raised:** 2026-08-21 · **Not started**

Deleting every project on the bench iPhone freed 0.08 GB of a claimed 26.29 GB.
Capture staging is cloned into the project on adoption and never released, share
archives are never deleted, and the tmp filter matches neither — so the device is
sitting on **44.6 GB the app reports as `Cache Zero KB`**. Four defects, plus a
redesign of the storage card around reclaimable bytes rather than allocated ones.
Includes a one-time reclaim for installs already carrying orphans, and a
design-sync pass on the Settings SVGs.

### `swift test` fails on a dead scratch path

**Raised:** 2026-08-22 · **Not started** · small

`LinearDNGTests.testBlendsRealUntouchedSequence` writes its output to a
hard-coded absolute path from a long-finished Claude Code session
(`Kit/Tests/LetsLapseKitTests/LinearDNGTests.swift:156`), so `swift test` ends
`243 tests, 1 failure` with `writeFailed("The folder "untouched-blend-3.dng"
doesn't exist.")`. It only bites where there is real capture data — without an
untouched-DNG project in `~/Library/Application Support/LetsLapse/Projects` the
test `XCTSkip`s — which means it fails on the dev machine and passes anywhere
else. Point it at `FileManager.default.temporaryDirectory` (or a
`URL.temporaryDirectory` subfolder created by the test). Until it is fixed,
`.claude/skills/run-letslapse/SKILL.md` documents the failure as expected.

### A scheduled stop is logged as `endReason: user`

**Raised:** 2026-08-22 · **Not started** · small

The fleet smoke's three arms were stopped by `scheduleStop`, and all three
logs record `endReason: user` (they ran 9.99, 9.99 and 10.18 minutes against a
10-minute deadline, so the mechanism itself worked). `performScheduledStop()`
passes `source: .scheduled`, so the mapping to the log's `endReason` is
losing it. It matters because gate criterion V4 ("ran to plan") cannot
distinguish a planned end from someone tapping stop.

### `remote_probe` digest() shows almost nothing for a video run

**Raised:** 2026-08-22 · **Not started** · small

Add the video keys (`baseFPS`, `rampFPS`, `sequenceMode`, `segmentCount`,
`markerCount`) to `digest()` in `tools/remote_probe.swift` — a video run's
one-line digest currently shows almost nothing, because the digest was written
around the interval keys.

*(The other half of this entry is done: the script grammar now parses
`cmd:extra#value`, so `scheduleStop:minutes#60` is sendable and a shoot can own
its own deadline instead of being timed from the Mac. The header comment's
Shared-source list was corrected to three at the same time.)*

---

## Where the rest of the open work is recorded

Not everything known-broken has been turned into a job yet. Until it is, these
are the standing lists:

- **[letslapse-app-overview.md](letslapse-app-overview.md) §10 — "Current limits
  and sharp edges."** The honest known-issues list for the whole app: the ramp
  voiding the warp timeline, the reframe canvas framing an approximate frame,
  `ReframeTrack.clamp` never being called, the responsive-capture wedge, the
  test gaps. Several of these are jobs waiting to be written up.
- **[overview-audit-2026-08-10.md](overview-audit-2026-08-10.md) Part C.** The
  reframe UX triage table — problems, severity, and the use cases the feature
  should serve.
- **[design/](design/) — each platform folder's `INDEX.md`.** Per-screen mirror
  status; anything marked stale is outstanding UI work by definition.
- **Holy Grail Field Program** (artifact). The blend-strategy field programme:
  what has been run, what passed, what the next bench is for.

## Fine rotation (Edit screen · Rotation section) — follow-ups

Shipped 2026-09-02: a ±10° straighten slider on the Edit screen for stills
and video projects (`RotationSlider`, `FrameRotation` in the Kit), levelled
into every preview and baked into blended, guided and standalone-grade
outputs; keyframeable like every other control (rotation lives in
`PhotoAdjustments`, eased per frame by every bake); text layers ride the
levelled frame (existing layers turn with the picture, new ones start level,
and a travelling level carries them per moment). Owed:

- ~~**Project cards and thumbnails are not levelled.**~~ — done 2026-09-19
  with auto apply (`docs/presets-auto-apply.md`): the Projects card passes
  the project's grade to `ProjectThumbnailView` exactly as the Gallery tile
  does (a memory-only 480 px graded render per visible card), so a levelled
  or auto-graded project's card shows the look.
- ~~**iOS viewer SVGs** (`project-photo.viewer.*`) are marked ⚠️ Stale~~ —
  redrawn 2026-09-13 with the editor redesign, where the ±10° control is the
  **Angle** slider inside the Crop group (`iOS/project-photo.viewer.crop
  .portrait.svg`, `iPadOS/…crop.landscape.svg`, `macOS/photo-viewer.crop
  .svg`; `LL_SECTIONS=crop`, the old `rotation` still answers).
- **Ken Burns collection export / time slicing** consume finished blend
  clips, so they inherit the level for free — but a collection built from
  a clip rendered BEFORE the project was levelled keeps the old geometry.
  Same rule as the grade; worth a line in the collection UI one day.
- **Keyframed rotation in mixed-resolution ramp shoots** (segment
  normalisation) levels every segment at the OPENING angle — the per-segment
  croppers have no whole-clip frame map to ease against — and the standalone
  pass then bakes colour only. Every other path eases per frame.
- **Adjust/Guided source-frame previews** level at the opening angle
  (`AdjustPreviewLevel`), not the moment's: the loaders know a clip time but
  not a source position. The bake is right; the preview is approximate under
  a travelling level.
- **Text-layer Angle shares the ±10° range** with the project control on
  purpose (one instrument). If a wider range is wanted for type, widen it
  on the overlay's slider only (`RotationSlider.range`).
- **Loupe / 1:1 patch under a level** is levelled by turning a larger
  source patch about the window centre (`PhotoGrader.renderDetail`);
  verified on Mac only at fit scale — pixel-peep a levelled DNG on device.
