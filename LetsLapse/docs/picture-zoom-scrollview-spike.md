# #46 — the editor picture's zoom on UIScrollView (spike, 2026-12-11)

Readia backlog #46 · branch `spike/46-uiscrollview-zoom` (uncommitted) ·
owner: `App/PictureZoomScroller.swift`, `App/PhotoViewerView.swift`,
`App/PhotoDetailZoom.swift`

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

## If it is adopted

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
- `LL_ZOOM_ENGINE=legacy` gives the hand-built engine back on iOS, for an A/B.
