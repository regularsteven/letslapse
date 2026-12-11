# Gallery: Save to Photos for a multi-selection

**Raised:** 2026-12-04 (Steven's developer brief, filed here) · **built
2026-12-04, app code first — uncommitted, Simulator-verified, not yet on a
device; design mirrors owed after sign-off** (§0) ·
**Scope:** the Gallery only; Projects is out of scope and is to be retired ·
**Platforms:** iOS and iPadOS first, macOS through the same PhotoKit path ·
**UI work:** the design-sync rule applies; Steven chose *app code first*.

## 0. Built (2026-12-04)

**Files.** `App/PhotosSave.swift` — the engine: `PhotosSaveRun` (owned by
`AppModel.photosSave`, so a run outlives the Gallery view), `PhotosLibrary`
(read/write access, the save, Open Photos, Open Settings), `PhotosAlbum` (the
*LetsLapse* album: its `localIdentifier` in `UserDefaults` under
`letslapse.photos.albumIdentifier`, a title lookup when that is gone, made again
when deleted, made and filled in one `performChanges`), and on `AppModel`
`saveToPhotos(_:)`, `cancelPhotosSave()`, `retryFailedPhotosSaves()` and
`shareReadyFile(for:)`. `App/GalleryPhotosSave.swift` — the views:
`GallerySelectionActions` (the iPhone's bottom bar, the header buttons on iPad
and the Mac), `PhotosSaveBanner`, and `PhotosSaveHost` (the banner, the access
alert, the space question, out of select mode on a clean finish).
`VideoGrader.shareReadyCopy(of:grade:progress:)` — a clip as an MP4.

**What it does.**
- **The bar.** iPhone: a bar above the floating tab bar while selecting —
  *Save to Photos* (primary), *Compress* (Clone and compress), *PicPlace*
  (upload, only when PicPlace can sync). iPad and Mac: the same as header
  buttons beside *N selected*, shrinking to icons when the header is narrow.
  The batch menu gains *Save N to Photos* at its top, the single-tile menu
  *Save to Photos*. Clone and compress's sheet moved from the grid to
  `GalleryView` so the bar and the menu share it.
- **The files.** A photo is its picture as `heroImageURL` gives it (a burst's
  recipe render, a blend, else the source, else the working copy) through
  `gradedExportCopy` → JPEG q0.95; Original with nothing drawn sends a JPEG
  as it is (turn written in) and develops anything else to JPEG. A video is
  its source, an interval shoot its approved clip else its newest blended clip
  (never an edit render), through `shareReadyCopy`: the grade, level and crop
  baked in, HEVC Main 10 first and H.264 High if HEVC will not encode, `.mp4`,
  sound as AAC (an `ALARM` line if a source with sound comes out silent),
  Display P3 tags when the source is P3, else BT.709.
- **Date, place, name.** `creationDate` is `CaptureProject.createdAt` (the
  capture's own date — an import's is its file's); the location is a photo's
  picture's EXIF GPS (else its first frame's), a video's own movie location,
  an interval clip's first frame's; the resource's original file name is the
  project title.
- **Access.** `.readWrite` is asked at the press. Denied or restricted: an
  alert with *Open Settings*. `.limited` goes ahead as full does — whether
  the album can be made and filled under it is untested.
- **The run.** One project at a time; a background task assertion; renders
  wait while iOS has the app in the background and one that failed across a
  trip there is done again in front (twice at most). Banner: *Saving 2 of 5 ·
  "title" · Rendering 40%* with Cancel (*Stopping…* until the item in flight
  winds down); then *N saved to the LetsLapse album · Open Photos* (gone after
  8 s, and the Gallery leaves select mode), or *N saved · N failed · N skipped*
  with each problem project and its reason (three, then *and N more*), *Retry*
  for the failed only, *Open Photos*. A cancelled run says *Stopped — 2 of 5
  saved*. Skips: *No clip yet — make a blended clip first.*, *Its clip is not
  on this device.*, *The clip is not on this device.*, *The photo is not on
  this device.* (projects whose files are on PicPlace).
- **Space.** Before the run: the estimated size (JPEG ≈ 0.5 byte/pixel, a clip
  from the HEVC policy's bit rate × length) plus the largest single item plus
  1 GB against `volumeAvailableCapacityForImportantUsage`; short, it asks
  *Saving these needs about X* — *Save Anyway* / *Cancel*.
- **The Mac.** Same engine; the Hardened Runtime needed
  `com.apple.security.personal-information.photos-library` in
  `App/LetsLapse.entitlements` (added). The permission strings now say what
  the read access is for (RAW originals, the album) and what the add is for.

**Verified (iOS 27 Simulator, the six-project `approved-scratch` library).**
All six saved and read back from Photos in the album with the capture date:
a DNG interval shoot's clip (HEVC Main 10 4032×3024, GPS kept), an edited ARW
(JPEG 4608×3072, P3), an imported JPEG (6893×4595), a log video with sound
(HEVC 3840×2160 + AAC, no `ALARM`), an imported interval's clip (7008×4672) and
a 36 s stock clip (5030×3352). A skip, a staged failure, a cancel mid-clip and
Retry (only the failed one ran, and saved). A trip to the background mid-clip
(the run carried on, both saved). Mac: the header buttons with six selected —
no save run there, the Mac's library syncs to iCloud.

**Not yet verified.** Any device (the GPU/encoder abort in the background is
device-only; the 48 MP memory peak; real encode times); `.limited` and denied;
the P3 branch of the clip copy (every source here was BT.709); iPad layout; a
Mac save (needs a throwaway Photos library); the space question (needs a full
disk). Cancel on the Simulator takes ~30 s on a 5K clip — the software
encoder finishes the frames it holds; expected to be short on hardware.

**Decisions taken (the §4 proposals):** a burst saves its photo; every save is
a new copy; the single-tile door uses the same engine (the project screen's
older Save to Photos button is untouched — move it in a later pass); SDR only;
an interval shoot saves its approved, else newest, clip and is skipped with no
clip; PicPlace-only projects are skipped and counted.

**Hooks.** `LL_SAVE_PHOTOS`, `LL_SAVE_PHOTOS_FAULT`, `LL_SAVE_PHOTOS_ACT` —
CLAUDE.md has the grammar. The iOS 27 Simulator *LetsLapse Save Photos 27*
(`1E193E16-…`, shut down) holds the bench library `save-photos-bench` with
Photos access granted.

## 1. The ask

Select projects in the Gallery and save the finished, edited version of each
into the Photos library, in an album called **LetsLapse**. The files are for
sharing, so they are flattened, high quality and in standard formats. The
originals and the edit records are never touched.

| Project | Leaves as | Notes |
|---|---|---|
| Photo, JPEG source | JPEG | Edits baked in |
| Photo, DNG / raw source | JPEG | Developed, edits baked in |
| Blended photo (computational DNG) | JPEG | The blend with the edits |
| Burst | JPEG | The burst's photo as it stands (§4, Q1) |
| Video (ProRes, MP4, MOV) | MP4, HEVC (H.264 fallback) | Edits baked in, ProRes transcoded, AAC sound kept |
| Interval shoot | MP4 | A clip, edits baked in (§4, Q5) |

Out of scope in this pass: a single blended *still* from an interval shoot.
Interval shoots always leave as MP4.

**Quality.** JPEG at 0.92–0.95, full size, sRGB or Display P3 with its profile,
orientation kept. MP4 at the source's size and frame rate, a high bitrate
(visually lossless for sharing). A codec setting can come later; not in v1.

**Metadata.** The capture date and the GPS fix where there is one. The asset's
`creationDate` in Photos is the capture date, never the export date, so it
sorts with the day it was shot and shows on the map.

**The album.** Made on the first save if missing, then reused. Its
`localIdentifier` is kept; if it is gone, look it up by title; if it was
deleted, make it again. Every saved asset goes into it, so the album holds only
LetsLapse saves. Making and filling an album needs **read/write** access —
add-only cannot.

**Permission.** Asked when Save to Photos is pressed, never at launch.
`.limited` should still save and make the album (check on a device).
`.denied` / `.restricted` show a short line and a button to Settings.

**The flow.** Ask for access → render each project one after another (at most
two at once, for memory on video) → write to a temp file → one
`performChanges` per asset that creates it and adds it to the album → delete
the temp file. *Saving 2 of 5*, with progress inside long video and interval
renders. Cancel keeps what is saved. A short trip to the background must not
kill the run (but see §5, GPU). At the end: *5 saved to LetsLapse album* with
a way to open Photos. A partial failure says how many and why (no space, a
render error) and retries only those. A clean finish leaves select mode.

**Space.** Estimate the batch's output before starting and warn when free
space looks tight — long interval shoots and ProRes sources above all.

**Where it is pressed.** A persistent action bar while select mode has at
least one project selected — a bottom bar on iPhone, the toolbar on iPad and
the Mac — holding **Save to Photos** (new, first), **Clone and compress** and
**Upload to PicPlace**, with the count (*3 selected*). The long-press menu on
a selected tile carries Save to Photos too, so both doors work. Disabled with
nothing selected.

### Acceptance

- [ ] A selection in the Gallery shows an action bar with Save to Photos.
- [ ] Save to Photos is in the multi-selection's long-press menu too.
- [ ] Photos and blends leave as high-quality JPEG with the edits in.
- [ ] Videos and interval shoots leave as MP4 with the edits in.
- [ ] Everything lands in a LetsLapse album, made when missing.
- [ ] Saved assets carry the capture date and GPS (where captured).
- [ ] Originals and edit records are unchanged after a save.
- [ ] Denied access offers the way to Settings.
- [ ] Progress, cancel, done and partial failure all work on a mixed batch
      (3 photos, 1 video, 1 interval shoot).
- [ ] Works on iPhone, iPad and the Mac.

## 2. What the app already has (2026-12-04)

Much of the render path exists — one project at a time, iOS only, with no
album and no date.

- **`AppModel.gradedExportCopy(of:for:progress:)`** (`App/AppModel.swift`,
  ~l.12041) — "this asset as I'm looking at it". A still goes through
  `FinishedPicture` when it has text, shapes or a masked grade, or is a
  working copy, else `PhotoGrader.renderJPEG` (quality 0.95, 4:2:0, tagged
  sRGB for a display-referred source and Display P3 for raw — TODO *Graded
  still export*). A clip goes through `VideoGrader.bakedCopy`, which **keeps
  the source's container**: `.mp4` stays `.mp4`, anything else becomes
  `.mov`. A project in **Original** with no turn, level or crop hands back
  the source bytes untouched — a DNG stays DNG, ProRes stays ProRes. That is
  right for its current callers and wrong for this brief (§3.2).
- **`saveGradedPhoto(for:)`** (~l.12108) picks `heroImageURL(for:)` — the
  burst's recipe render, else the newest image blend that is not a stack
  output, else the source — and falls back to the working copy for a project
  whose originals are on PicPlace. **`saveGradedAsset`** → **`saveSourceClip`**
  asks **add-only** access, stamps the GPS fix read from the source file, and
  hands over a `TurnedMedia` copy carrying a quarter turn. All inside
  `#if os(iOS)` (~l.12091–12318). No album, and no `creationDate` is set
  anywhere — a re-encoded clip lands dated the day it was saved.
- **Existing Save to Photos buttons** (all iOS): the project screen's photo row
  (`ProjectDetailView.photoActions`, ~l.795), the photo browser
  (`CapturePhotoGrid`, ~l.395), a clip encoding (`ProjectDetailView`, ~l.2827),
  the result screen (`saveResultToPhotos`), the collection export. The
  Originals row (`saveOriginalsToPhotos`) hands over the captured files byte
  for byte by design, and is not this feature.
- **Render Edits** (`App/ApprovedAssets.swift`, `renderEdits`) — a video at 1×
  with the edits baked in and its sound kept, with an `ALARM` when a render
  loses its sound. **Clip encodings** turn a ProRes clip into H.264/HEVC.
  **An approved photo** keeps a full-size finished JPEG current
  (`role picture`): reuse it when its token is current instead of rendering
  again.
- **The Gallery's selection** — `App/GallerySelection.swift` (`isSelecting`,
  `isBatch`), `GalleryView.selectionHeader` (Done · *N selected* · Select All ·
  the Edit glyph, which opens the batch sheet `GalleryBatchPanel` on the phone
  and the batch pane at regular width — tags, presets, metadata, Auto rename),
  and `GalleryGridContent.batchContextMenu` (Clone and compress…, Upload to
  PicPlace, Delete N Projects…). So the selection has one place to act today —
  the batch sheet — but it holds metadata, not actions. The Scans screen's
  `exportSelectionBar` (`App/ScanDetailView.swift`, ~l.632) is the app's drawn
  bottom selection bar to start from.
- **Permission strings** are already set (`INFOPLIST_KEY_*` in
  `project.pbxproj`, ~l.428 and ~l.482). The read/write one is worded for
  importing RAWs (`PhotoLibraryOriginals.swift` asks `.readWrite` for that);
  it needs a sentence for the album. The Mac has **no Photos save at all**
  (its tails are save panels), and `App/LetsLapse.entitlements` has no
  `com.apple.security.personal-information.photos-library`.
- **Related open jobs:** *Gallery multi-select menu — Add to Collection and
  Export / Share* (TODO) — this covers its "Export" half for Photos; *Graded
  still export* (4:4:4 or a lossless choice); *Clone and compress* (shares the
  batch menu); *Share extension* (the inbound direction).

## 3. What has to be built

1. **The action bar** (design-sync; §6). Shared by iPhone, iPad and the Mac,
   with Clone and compress and Upload to PicPlace moved into it beside the
   menu entries. Decide where the Edit glyph's batch sheet sits next to it.
2. **A share-ready render rule.** A flag on `gradedExportCopy` (or a sibling)
   that always yields a JPEG for a still and an MP4 for a clip: an untouched
   JPEG source may go as it is; any other still is developed to JPEG; a clip
   goes through `CompositionExporter` with `fileType: .mp4`, HEVC first and
   H.264 where HEVC encode is missing, the sound as AAC. Original no longer
   means "the source bytes" on this path.
3. **The save engine** — a job list on the model, not in a view: per-item
   state (waiting · rendering n% · saving · saved · failed(reason) ·
   skipped(reason)), at most two renders at once, cancel, retry the failed,
   the space estimate, and `save-photos:` log lines. Every existing Save to
   Photos button moves onto it, so they all get the album and the date (Q3).
4. **The album** — read/write access, `PHAssetCollectionChangeRequest`, the
   `localIdentifier` kept per device (`@AppStorage`, not the library — PhotoKit
   ids mean nothing on another device), the title lookup, remade when deleted.
   Creation and the album add in one `performChanges`.
5. **The date** — `creationDate` from the capture: the still's EXIF
   `DateTimeOriginal`, the movie's creation date, else `CaptureProject.createdAt`.
6. **The Mac** — the entitlement, the save path out from under `#if os(iOS)`,
   and its own check that Photos asks and the album appears.
7. **Projects that are not all here** (connected asset states). A photo with
   only a working copy can still save (`saveGradedPhoto` already does). A
   video or interval shoot whose originals or clip are on PicPlace cannot:
   skip it with a reason and count it (*2 not on this device*), or offer the
   download through `FetchPrompt` — decide (Q6).

## 4. Open questions — with what the code already says

1. **Burst: the photo or every frame?** The photo as it stands —
   `heroImageURL` already returns the burst's recipe render (stabilised,
   denoised). *Proposed: the photo only.*
2. **Saved twice?** *Proposed: a new copy every time* (the edits may have
   changed). No record of past saves is kept.
3. **The single-project door?** It exists on iOS already (the project screen,
   the photo browser). *Proposed: the same engine behind it*, so a single
   save also lands in the album with its date; the pager's ⓘ panel could
   carry it too.
4. **HDR?** *Proposed: SDR in v1.* Note the burst's recipe render is a 10-bit
   HEIC and becomes an 8-bit JPEG here; HDR HEIF / HEVC is a later job.
5. **Which clip is an interval shoot's MP4?** Not settled by the brief. An
   interval shoot's source is frames, and its clips are blends (the Approved
   model says the same: a shoot is approved through a clip). *Proposed: the
   approved clip if there is one, else the newest blended clip — the one the
   tile plays — transcoded to MP4. A shoot with no clip yet is skipped with
   "no clip yet".* The alternative — render a plain timelapse at depth 1 as
   part of the save — is a blend job (minutes, resumable, `App/BlendJobs.swift`)
   and does not belong inside a batch save.
6. **A project whose files are on PicPlace?** *Proposed: skip and count in v1;*
   a download from the save sheet later.
7. **Out-of-scope note to confirm:** "blends created inside an interval shoot"
   reads as a single blended *still* from a shoot. Q5's proposal saves its
   blended *clip*, which matches "interval shoots always export as MP4".

## 5. Traps to design around

- **iOS aborts GPU work in the background** (2026-10-16, the PicPlace render
  gate). A background task assertion keeps the process alive but a Core Image
  or Metal render started in the background fails. The blend jobs pause on
  background and resume in front; the save engine must do the same for
  renders, while a PhotoKit write of an already-rendered file can finish. If
  `BGContinuedProcessingTask` is used for the long run, every request
  registers its own identifier's handler first — a request without one
  **aborts the app** (crash-looped the iPad on 2026-09-25,
  `PicPlaceContinuedTransfer`). Whether a continued task may ask for the GPU
  on these devices is to be checked, not assumed.
- **Memory.** A 48 MP raw renders one frame at a time on a phone (Clone and
  compress's measurement); the 2026-09-28 Review photos jetsam was a missing
  `autoreleasepool` per frame. Two renders at once only if both are not raw
  48 MP stills, or measure first.
- **Sound.** A clip transcode must keep the audio; reuse the Render Edits
  alarm line.
- **Turned projects.** The turn travels in the file (`TurnedMedia`); the
  rendered JPEG/MP4 must carry it exactly once.
- **Simulator photo access** for the bench:
  `xcrun simctl privacy <udid> grant photos com.regularsteven.letslapse`
  (read/write) — and `revoke` to stage the denied state.

## 6. Design mirrors owed (once Steven signs off the code)

Code came first (2026-12-04), so the SVGs are stale until drawn from the
running app. iOS: `gallery.batch.portrait.svg` (the bottom bar: Save to Photos
· Compress · PicPlace), `gallery.menu.batch.portrait.svg` (*Save N to Photos*
at the menu's top), the single-tile menu's *Save to Photos*, and new files for
the banner's states — saving (*Saving 4 of 6 · "title" · Rendering 86%*),
stopping, done (*6 saved to the LetsLapse album · Open Photos*), stopped /
partial failure (each problem project and its reason, Retry, Open Photos), the
access alert and the space question. macOS: `gallery.batch.svg` (the header's
*Save to Photos* and *Clone and compress…* beside *N selected*) and the same
banner states (the iPad takes the Mac files for the header). Track them in
each folder's `INDEX.md`. The bench screenshots come from the hooks in §0.

## 7. Verifying it

A launch hook beside the others, e.g. `LL_SAVE_PHOTOS=<latest|uuid>[,…][@<seconds>]`
(presses Save to Photos on that selection) with `LL_SELECT`, on a scratch
library holding the brief's mixed batch: 3 photos (JPEG, DNG, burst), 1 ProRes
video with sound, 1 interval shoot with a clip and 1 without. Then a PhotoKit
read logged after the run — each new asset's type, size, `creationDate`,
location and album membership — so the check needs no hand on Photos. On the
Mac a scratch root (`-storage.libraryRootPath`) and AX presses only. A phone
run on the 18 Pro for `.limited`, memory and a trip to the background mid-batch.
