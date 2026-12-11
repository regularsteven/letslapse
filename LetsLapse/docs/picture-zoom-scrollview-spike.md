# #46 — the editor picture's zoom on UIScrollView (spike, 2026-12-11)

Readia backlog #46 · **adopted** — branch `spike/46-uiscrollview-zoom` (spike
`9ec3cb3`, then the device-feedback round below), merged into `ios-app` on
2026-12-11; what is left is in `docs/TODO.md` under "Editor zoom after #46" · owner: `App/PictureZoomScroller.swift`,
`App/PhotoViewerView.swift`, `App/PhotoDetailZoom.swift`, and for the patch
`App/PhotoPreset.swift` (`PhotoGrader.renderDetail`)

## The question

A device recording of the editor's pinch showed the vertical anchor failing in
two phases: (A) while the picture was shorter than the pane, its top edge stayed
pinned and the picture grew downwards away from the fingers; (B) once it
overflowed, its bottom edge stayed pinned instead. The two fix rounds before
this one (#46 centroid formula, top seat, `LL_ZOOMTAP`) adjusted the hand-built
maths: the pinch measured from its own start, and the offset was hard-clamped
on every frame. With the phone's top seat, that clamp is what pinned first one
edge, then the other.

Steven's challenge was to the foundation rather than the formula: pinch-to-zoom
has been a solved iOS pattern for twenty years. The spike asked whether
UIKit's own scroll view could do the zooming and panning while the editor kept
drawing everything it already draws.

**Answer: yes.** Every check below passed on the phone layout, and the Phase
A/B pinning is gone.

## How it works

- `PictureZoomScroller` (iOS only) is a `UIScrollView` that zooms an empty
  stand-in view the size of the fitted picture. Zoom scale 1 is fit. Every
  change it makes is reported to the editor as a `PhotoZoom` scale and pan.
- The editor still draws the picture itself, at its zoomed size, through the
  same `PhotoZoomGeometry`. So masks, text, crop, the detail patch and
  `visibleRegion` are unchanged, the picture stays sharp, and handles keep
  their size.
- The scroll view sits **under** the picture. The picture's pixels let
  touches through (`allowsHitTesting(false)`), so SwiftUI's taps, the pager's
  drag and the mask and text drags still get theirs.
- The scroll view's **pinch is lent to the hosting controller's view**. This
  is UIKit's documented technique for gestures that start outside a scroll
  view (WWDC 2014, *Advanced Scrollviews and Touch Handling Techniques*). It
  means a pinch that starts on a mask body or a text layer still zooms. In the
  first build, before the pinch was lent, such a pinch did nothing. The pinch
  begins only when every finger is inside the pane. It is handed back before
  the scroll view leaves the window.
- Zoom changes made outside a gesture are set on the scroll view without
  animation, and only while the scroll view isn't busy: double tap, the 1:1
  badge, Fit, Crop opening at fit, a new pane size. The editor animates the
  picture.
- Seats: across, the picture is centred by content inset. Down, the `.center`
  seat uses an inset and the `.top` seat (the phone's Editor page) needs none,
  since the top is where a scroll view rests anyway.
- `PhotoViewerView.usesScrollZoom` turns it on for iOS. The hand-built pinch
  (`PicturePinchGesture`) and pan stand down when it is on. The Mac is
  untouched and still uses `MagnifyGesture`.

## Checks (iPhone Duo Simulator, outer display 466×678 pt, Debug)

Each pinch was a two-finger path; `LL_ZOOMLOG=1` logged every step.

| Check | Result |
|---|---|
| Lower-half pinch over a mark at (96, 275) — the recording's case | x held exactly. While the picture was shorter than the pane, y rubber-banded up to ~47 pt; from ~2.9× it was held exactly. Settled with the mark at (93, 274). The editor's reading of the point matched UIKit's within ~1 pt. |
| Corner pinch at (239, 239) | Across: ≤ 2.5 pt. Down: rubber band ≤ 38 pt while short, then held within ~3 pt. Ended with the corner at (238, 239). |
| Pinch in past fit | Settles exactly at fit (pixel-identical). |
| One-finger fling while zoomed | Momentum pan (~480 pt); the picture follows. |
| Fit button, then pinch again | Back on the seat; the next pinch starts clean. |
| Single tap | Clear preview toggles: SwiftUI taps reach through. |
| Pager swipe at fit, both ways | Turns pages. Re-checked after the pinch was lent. |
| Pinch after a page turn | Zooms on the new page; the old page's pinch does not take it. |
| Video page | No zoom, as designed (`VideoEditorView` has none). |
| Regions page (centred seat) | Pinch holds the corner exactly. A Radial drawn from (150, 120) while zoomed lands centred exactly there. |
| Pinch with both fingers inside a selected radial mask | Legacy: zooms. First scroll-view build: nothing. With the pinch lent: zooms, and the mask stays locked to the picture. |
| Pinch over the timeline, outside the pane | Ignored. |
| Crop | Opens at fit from 148%. A pinch resizes the crop frame and the picture stays at fit. Cancel leaves no crop. |
| Text page: pinch on a text layer | Zooms; the text's centre stays under the fingers ((203, 177) → (203, 178)). |
| Text page: drag the text while zoomed | The text moves 60 pt and the picture does not pan. |
| Text page: drag off the text | The picture pans (30 pt for a 40 pt drag; the rest is the pan's start threshold). The text goes with the picture. |
| Double tap (`LL_ZOOMTAP` at pane (96, 215)) | 1:1 (scale 1.396, offset (37.6, 0)). x held exactly. At 1:1 this picture (401 pt tall) is still shorter than the 413 pt pane, so it stays on its top seat. A pan right after it pans: the scroll view took the state. |

The scale badge counts actual pixels, not fit: on this picture 1:1 is 1.396×
fit, so a badge of 148% is 2.07× fit. That was already true and is unchanged.
It is worth knowing before reading any of the numbers above.

## How it behaves differently from the old engine

- **While the picture is shorter than the pane on an axis**, the pinch
  rubber-bands on that axis: the point under the fingers drifts by up to
  ~40 pt. When the fingers lift, the picture settles on its seat. Once the
  picture overflows the pane on that axis, the point under the fingers is held
  exactly. This is how UIScrollView and Photos behave. It replaces the pinned
  edges, and it is what the recording should look like on a device now.
- Momentum after a pan, the bounce at the scale limits and the bounce back
  from past the edges are all UIKit's own now.

## Device feedback, round 1 (2026-12-11): the badge and the grade

Steven on a device: "Significantly better", with two findings. Neither was
caused by the scroll view; both were older bugs that it made easy to reach.

### The badge read 800–2000% with no pixelation

The badge's sum was already right: 100% is one image pixel per screen pixel.
What it measured against was wrong. The editor took the picture's size from
the file's header (`CGImageSourceCopyPropertiesAtIndex`). On iOS, ImageIO
reports a LetsLapse DNG at the size of its embedded preview: 512×384 for an
interval DNG and 1004×752 for a stacked one. The Mac reads both at full size.
The Kit had already measured this for burst alignment on 2026-12-04
(`StackFrameDecoder.pixelSize`). On a 402 pt phone, a 512-px header puts 1:1 at
0.42× fit, so the 8× ceiling read about 1900%.

- **Fix.** One probe, `StillPixelSize.of(_:)` in the Kit. For a raw file it
  uses the converter's output extent; otherwise ImageIO with orientation and
  quarter turns. It is memoised on path, modification date and turns. Four
  callers now use it: `MediaGeometry.stillDisplaySize` (1:1, every patch, the
  preview page), `PhotoGrader.sourcePixelSize`, `PhotoGrader.sourceLongEdge`,
  and the stacker's `pixelSize`.
- **Side effect, a good one.** `sourceLongEdge` sets a preview's decode scale.
  Reading 512 px, it decoded every iOS preview of a LetsLapse DNG at full size:
  editor, hero, grid tile and look-ahead. Those now decode at the size asked
  for, as they already did on the Mac. Patches also exist for DNGs now; before,
  the preview "already held every pixel".
- **Measured** on the iOS Simulator with a 5716×2924 linear DNG that has a
  1004-px preview: `zoom: source hills-stack.dng — measured 5716×2924, header
  says 1004×514`. 1:1 is at 4.99× fit and the ceiling reads 160%. With the old
  probe it would have been 0.88× and 913%. Double tap shows the "1:1" badge.

### Pinching out from a zoom left a flatter rectangle

While zoomed in, the editor draws a detail patch over the 2000-px preview: the
visible region graded at full resolution (`PhotoGrader.renderDetail`). There
were two bugs.

1. **The patch outlived its use.** It was cleared only at fit. After a pinch
   out to where the preview is enough, it stayed, sitting on the old viewport.
   Now it is drawn only while all of these hold: its frame and grade are the
   ones on screen, and the zoom still asks for more pixels than the preview
   has (`shownDetailPatch`). It is dropped as soon as the zoom stops asking
   (`zoom: patch dropped at scale 1.814` in the run below). A slider moved
   while zoomed in hides it at once, rather than leave a rectangle in the old
   grade.
2. **The patch was its own grade, not a window on the picture's.** Compared
   with the preview it:
   - **Vignette:** measured the vignette from the patch's own centre and
     corners.
   - **Local tone:** cut a fixed 24-px margin. The local-tone base behind
     Shadows, Highlights and Clarity reaches 6.25% of the long edge, so the
     patch's edges were starved.
   - **Post passes:** skipped dehaze, HSL and the LUT entirely.
   - **White:** ignored the pinned white.

   Now:
   - `GradeReference.frameRect` tells the engine where a crop sits in the
     picture, and the vignette kernel measures from the picture.
     `GradeEngineTests.testVignetteOfACropIsThePicturesVignette` proves a
     placed crop equals the whole frame's grade there, and that an unplaced
     one doesn't.
   - `PhotoGrader.detailMargin(for:longEdge:)` sizes the margin to the widest
     pass the recipe runs.
   - The post passes run on the patch. Dehaze uses the whole frame's airlight,
     kept by the preview render, and the whole frame's reach
     (`Dehaze.apply(…airlight:longEdge:)`).
   - The editor's frozen white goes in, and is part of the patch's key.

**Measured** with `LL_ZOOMLOG`'s parity line: the patch and the preview under
it, both brought to 48×48. The test grade is vignette 0.6, dehaze 0.5,
contrast, saturation and blacks (`LL_GRADE=<id>:punchy`) on a 5716×2924 JPEG,
at 1:1:

| | Δ per channel | mean abs Δ | contrast vs preview | top rows |
|---|---|---|---|---|
| Before | −8.5 / −9.3 / −9.3 | 11.7 | 94% | −33.2 |
| After | +1.2 / +1.2 / +1.2 | 2.2 | 99% | +0.6 |

The 0–255 scale is used throughout. The before row is Steven's report in
numbers: a flatter, darker patch with a dark band along its top. After the
fix, the only large line left was the bottom rows at +23. The saved pictures
(`Logs/zoom-patch.png` and `zoom-under.png`) show that is the preview, not the
patch. The preview's last row is almost black (2.1 against 102). That is a
one-pixel line along the bottom of the 2000-px preview. It is older than this
work, and it is in `docs/TODO.md`. On the DNG the parity line reads Δ −0.2,
mean abs Δ 0.8, contrast 100%.

### What a patch still does not do

The preview composites masked grades, text layers and the region tint over
the graded picture, in the whole frame's space. A patch is the graded picture
alone, so it would cover those. While any of them is on the picture, the
editor asks for no patch (`previewCompositesOverPicture`): the zoomed view is
the preview, which is right but soft. To composite a patch in the frame's
space, `SceneAwareCompositor` needs the frame's extent separately from the
image's. That work is owed, and it is in `docs/TODO.md`.

## Not tested — owed before this ships

- **A real device, with fingers.** Feel, momentum, and a double tap by finger.
  Only the hook's path was driven, which goes through the same
  `toggleActualPixels`. Release builds turn the engine on, with no hook
  needed.
- **iPad, landscape, and the Duo's inner display.** Only the phone's outer
  display was driven.
- **The Mac.** It is unchanged and still uses the hand-built `MagnifyGesture`.
  The matching native move there is `NSScrollView` magnification
  (`allowsMagnification`, `magnify(toFit:)`), which is a follow-up of its own.

## Adopted — what follows (tracked in `docs/TODO.md`)

- Delete the iOS legacy path: `PicturePinchGesture`, the hand-built pan, the
  `PhotoZoom.pinch`/`panBase`/`panResumes` bookkeeping where only iOS used it,
  and `LL_ZOOM_ENGINE`. If the Mac moves to `NSScrollView` too, `PhotoZoom`
  shrinks to scale + pan.
- Design sync: this is a behaviour-only change, with no layout, copy, colour or
  control change, so no SVG applies.

## Hooks (DEBUG)

- `LL_ZOOMLOG=1` writes one `zoom:` line per pinch step. Each line has the
  fingers' pane point, the picture point under them as UIKit holds it, and the
  same point as the editor reads it from the reported scale and pan. With the
  fingers held over a detail, both readings stay put if the picture follows
  them, and they agree if the mirror is right.
  The same switch also logs:
  - the zoom geometry (source, pane, fit, where 1:1 and the ceiling sit);
  - the source size measured beside the header's;
  - a parity line for every detail patch that lands, with the patch and the
    preview under it saved as `Logs/zoom-patch.png` and `Logs/zoom-under.png`;
  - `zoom: patch dropped` when a zoom out retires one.
- `LL_ZOOM_ENGINE=legacy` gives the hand-built engine back on iOS, for an A/B.
- `LL_GRADE=<id|latest>:punchy` writes the grade the parity bench uses:
  vignette 0.6, dehaze 0.5, contrast +0.25, saturation +0.3, blacks −0.2. Use
  it on throwaway projects only.
