# Shape guide — the capture half of Shape-mation

**Readia backlog #131** · raised 2026-12-22 (Steven) · built 2026-12-22, code
first by Steven's call · **not yet run on a phone**. What is owed is at the
end.

Interval gains a fifth MODE, **Shape** ("Shape-mation · a guide holds your
subject" in the menu — the app's one name for both halves of the feature; the
brief's "Shapenation" is the same word). It helps someone shooting handheld
keep a subject in a consistent, or deliberately changing, position and size
from frame to frame. The fault it exists to stop is framing drift that goes
unnoticed: in the one measured case (twelve unguided frames, La Puntilla,
2026-12-22) the subject wandered between 29 % and 51 % across the frame.

Two uses:

1. **Hyperlapse** — walk towards or around a landmark, a frame a step.
2. **Consistent shapes** — shoot rectangles, circles and so on that match in
   position and size across a set.

Processing pictures already taken stays with Shape-mation's builder; this is
capture only.

## What the audit found (the brief's step 1)

| Question | Answer |
|---|---|
| Does LetsLapse record GPS? | Yes. Latitude, longitude, altitude and UTC time go into every still's EXIF and into each movie while Settings ▸ geotag is on (`LocationService`, `CLLocation+EXIF`, `MovieLocation`); video also writes a GPX sidecar. |
| Compass heading? | **No, nowhere** — new in this job. |
| Accuracy values? | **No** — `GPSHPositioningError` was read on import and never written. New in this job, on Shape frames only. |
| What of Scanner can be reused? | Its still path in `CameraController` (full-sensor stills, RAW or processed, the pose bookkeeping, `frames.timestamps`, delete-last, teardown), `SteadinessMonitor`, `LevelSensor`. |
| What of Scanner cannot? | Its engine (the scene going still decides) and its exposure, white balance and focus lock — a walk towards a subject changes all three — and its lamp. |
| Subject lifting or object tracking in the app already? | Neither. The Photo viewfinder's live shape pass finds ellipses and quads (`LiveShapeFinder`), which is a different question. |
| Zoom during a run? | The screen already refused it while any run was up, but the camera did not for a Scanner-path run. Shape locks it at the camera. |
| "Even out time at export"? | Already how every stills shoot with `frames.timestamps` is assembled (`FrameTimeMapping.presentationSeconds`: a frame that took twice as long to arrive holds twice as long). Shape writes that sidecar, so it inherits it. Only paused time was missing. |

## How it is built

```
ShapeGuideTracker (tap queue)          ShapeGuideSession (main actor, @Observable)
  pick  — SubjectLift (Vision)   ──▶     guide / plan → target for the next frame
  track — VNTrackObjectRequest           alignment, nudge, flags
  refresh — re-lift, same subject only   ShapeGuideCadence (the countdown)
                                             │ fire, on the beat
                                             ▼
                                       CameraController.fireGuideFrame
                                         (the Scanner's still path)
                                             │
                                  frames + frames.timestamps + frames.guide (+ guide-plan.json)
```

### Kit — `Kit/Sources/LetsLapseKit/ShapeGuide/` (pure, 28 tests in `ShapeGuideTests`)

- **`ShapeGuide`** — a shape type (subject / rectangle / ellipse), centre and
  size, as fractions of the **upright** frame with a top-left origin. Never
  screen points. `ShapeGuideAlignment` compares a measured subject with a
  target (offset, size ratio, nudges: *Aim right*, *Step closer*…).
  `ShapeGuideFlags` are the reasons a frame is flagged: position, size,
  steadiness, level, tracking lost — stored as words.
- **`ShapeGuideTolerance`** — position 3.5 % of the frame, size ±10 %, level
  2°. **Starting values.**
- **`ShapeGuideCadence`** — the countdown (below).
- **`ShapeGuidePlan`** — waypoints, each with a guide, a small JPEG of the
  view, a `GeoFix` and a `HeadingFix` (both with their accuracy), and the
  frames to the next one. `target(atFrame:)` eases between two waypoints'
  guides: **ease-in-out** on the frame fraction (smoothstep), centre in a
  straight line, **size as a ratio** (an approach multiplies the subject, so
  equal shares of the ratio are equal-looking steps). `spreadFrames(total:)`
  shares a frame budget between legs by how much the subject changes on each;
  `legNotes()` flags a leg whose subject changes more than 12 % a frame or
  whose two waypoints face more than 75° apart; `routeProgress(for:)` places a
  GPS fix on the route and **declines** when the fix is looser than a third of
  the leg.
- **`ShapeGuideLog`** — `frames.guide`, one JSON line per frame: target,
  measured, confidence, flags, offsets, size ratio, motion, level, the
  countdown's length and the pace it was easing toward, the real gap, any
  pause, the plan leg, the fix and the heading. `summary` is the line a field
  test quotes.
- **`SubjectLift`** — Vision's foreground-instance mask as subjects with
  bounds and a *coverage* figure (how much of its bounds a subject fills — a
  lattice scores low). `subject(at:)` for a tap, `subject(matching:)` for
  tightening a tracked box onto the same subject and no other.
- **`FrameTimestamps.Entry.pausedBefore`** — the time axis leaves a pause out.

### App — `App/ShapeGuide/`

- **`ShapeGuideTracker`** — the preview tap. Pick on demand; track every
  sampled frame (15 Hz ceiling, with the shape pass's duty-cycle governor);
  every 2 s re-lift a picked subject and tighten the tracker onto it **only
  if the lift finds the same thing in the same place** (overlap ≥ 0.45). A
  subject below confidence 0.3 for 0.8 s, or whose box has left the frame, is
  **lost** and stays lost until picked again. It never moves to another
  object.
- **`ShapeGuideSession`** — the guide, the plan, the readings, the countdown
  and the decision to fire. Main actor, `@Observable`.
- **`ShapeGuideViews`** — the overlay (dashed target, corner brackets on the
  subject, a line between them when they differ, the nudge, the ghost of the
  last frame, the guide state's gestures and bar), the armed row under the
  dials, and the running HUD.
- **`ShapeGuidePlanSheet` / `ShapeGuidePlanStore`** — the plans a library
  holds (`<library>/ShapeGuidePlans/<id>.json`), choosing one, and setting how
  many frames each leg gets.
- **`CameraController`** — `startGuideRun` / `fireGuideFrame` / `stopGuideRun`
  and the tracker's tap. A guided run *is* a Scanner-path run with another
  engine's shutter (`scannerActive` is true for the whole of it), so the stop
  button, the Watch's stop and the screen teardown all reach it through the
  doors they already use.
- **`LocationService`** — the compass (`latestHeading`), and `latestFix`.

## The countdown

Steven, 2026-12-22: the user sets the pace; the countdown follows the user;
changing pace is fine, changing it quickly is not; self-correct, don't reject.

1. **The first four shots set the pace.** Each is taken when the person has
   moved, come back onto the guide and held there for a second (`readyHold`).
   The opening frame goes as soon as they hold ready. A frame goes anyway
   after 10 s without one (4 s for the opening frame), flagged.
2. **Then the countdown runs.** A frame is taken when it reaches zero, ready
   or not — **shoot and flag**; the pause button is how the rhythm is stopped.
3. **It follows.** Every cycle measures how long the person really needed:
   the moment they came ready, plus the hold. The countdown eases toward the
   **median of the last three** measurements, by **at most 10 % a shot**. One
   slow step moves it not at all; a sustained change moves it gradually, in
   either direction. Someone standing still produces no measurement.
4. **Pauses are left out** of the pace, and a whole countdown lies ahead of
   the first frame after Resume. The pause rides `frames.timestamps` so the
   clip does not hold still for it.

The frame is a real still capture, so **the system shutter sounds on every
frame** — on purpose here, as in Scanner: the click (and a haptic) is what
says "step".

## Decisions taken while building (flag any that are wrong)

These were open in the brief, or marked *(proposed)*. Each is one constant or
one switch.

| Decision | Chosen | Why |
|---|---|---|
| EVERY and BLEND under Shape | Neither is drawn. | The spacing is the person's pace; a stack shot from a hand between two steps would average a walk. |
| Exposure, white balance, focus | Left as the person has them — not locked. | A walk towards a landmark changes all three. An exposure lock set by hand still holds. |
| Lens | The combined camera's lens switching is locked for the run, and `selectStop` refuses. | *(proposed)* — a lens hand-over reframes the shot. |
| Frame size | The lens's 12 MP size (the largest at or under 13 MP), at balanced processing — not the format sheet's choice, and not Scanner's whole-sensor size. | A 48 MP still takes a second or more to land, and the shutter has to keep a countdown hundreds of times over. **The format sheet's size is not honoured yet**, as it is not for Scanner. RAW or processed does follow the format dial. |
| Drawn shapes | Follow what is inside them by default; a chip makes one **Outline only**. | Outline only is the "matching shapes across a set" use: each new subject is framed into the shape by eye, nothing is tracked, nothing about framing is flagged. |
| Size, with no plan | **Size held** by default; a chip in the guide state makes it **Size free**. | Held is an orbit, or matching shapes. Free is an approach without a plan: the subject is meant to grow, so only its place is compared and flagged, and the target is drawn at the subject's own size. A plan always holds size — its growing target is what paces the approach. |
| Ghost of the last frame | On by default, a chip turns it off. | *(proposed)* |
| Current against target, green when aligned | Built. | *(proposed)* |
| Level | Flags a frame beyond 2°; never holds one back. | "Pacing and horizon level are guides, not mandates." |
| Location denied or geotag off | The mode works, **plans included**, without positions; only the distance to the next waypoint is missing. | *(proposed)* asked for the no-plan case at least. A plan is placed by frames, not by GPS. |
| Plan's default length | 12 frames a leg, then shared by size change; the sheet has the total and a stepper per leg. | *(proposed)* even growth per frame. |
| GPS during the shoot | "≈ 40 m" to the next waypoint, and "ahead of / behind the plan" when the ground covered and the frames taken disagree by more than a quarter of the leg — only when the fix is good enough to place. Nothing is placed by it. | The brief: rough route guidance and expected scale; GPS error can exceed a step. |
| Remote | The Watch and the Mac remote do not offer Shape. | Its guide is set by touching the subject on the phone. |
| macOS | Not offered. | No tracker tap, no compass, and the shoot is a walk. |

## Trying it

- `lapse guide <image>… [--at x,y] [--overlay <dir>]` — what "tap the subject"
  would pick in a photo: the same lift the viewfinder runs. **Run it on
  IMG_0226–0237** before the first walk; the brief expects the sculpture's
  open frames to lift patchily (`fills N % of its bounds`, "(patchy)" under
  35 %), in which case the guide wants a drawn shape.
- `lapse guide --log <project>` — a shoot's record: frames, flags by reason,
  the subject's spread across the frame, the countdown's range. Greppable
  `GUIDE LOG:` line.
- `LL_SHAPEGUIDE=armed|aligned|setting|drawing|planning|pace|running|plan|paused|lost|sheet`
  with `LL_CAPTURE=1` — stages each screen in the Simulator, which has no
  camera to track a subject in.
- DEBUG launch arguments, for a field test: `-shapeguide.positionTolerance
  0.05 -shapeguide.sizeTolerance 0.15 -shapeguide.levelTolerance 3
  -shapeguide.readyHold 0.6 -shapeguide.maxChange 0.15 -shapeguide.paceShots 3
  -shapeguide.refresh 0` (the last switches the periodic re-lift off).
- Console: `guide:` lines — the pick, tracking every 5 s, every flagged frame,
  a lost subject and why, a missed beat.

## Owed

1. **A phone.** Nothing here has seen a camera. First: does the lift pick the
   La Puntilla sculpture; does the tracker hold it through an approach from
   12 % to 67 % of the frame; how often is it lost behind the lamp post.
2. **The field test** — the brief's ~45-frame handheld approach, guided
   against unguided on the same route. Compare `lapse guide --log`'s "subject
   across the frame" with the unguided 29–51 %.
3. **Tolerances and the cadence's numbers** — all starting values.
4. **Heat and the iPhone 12** — a 10-minute shoot with the tracker and a lift
   every 2 s. Release build only; watch for `camera pressure`.
5. **Heading with the phone in landscape** — the compass is read in portrait
   terms; check what it reports on its side.
6. **Design mirrors** — owed after sign-off of the running app: the armed
   row, the guide state (three tools), planning, the running HUD (pace,
   countdown, paused, lost), the plan sheet and editor. `iOS/INDEX.md` carries
   the rows as planned.
7. **Reviewing flagged frames in the app.** The frames and their reasons are
   kept; today the reasons are read with `lapse guide --log`. A review that
   drops flagged frames before the blend belongs with the processing half.
8. **Consistent shapes, measured.** Outline only compares nothing. The Photo
   viewfinder's live shape pass could supply the "current" marker for a drawn
   rectangle or circle — the shape nearest the guide in each frame — so those
   shoots get alignment and flags too.
9. **Recorded shapes into the register.** Each frame's measured subject is in
   `frames.guide`; writing it into `shapes.json` would let Shape-mation's
   builder align a guided shoot without finding the shapes again.
10. **Time correction, looked at.** The acceptance check is a judgement of a
    clip ("clouds look steadier with it than without"); the mapping is the
    existing one and nothing new was measured.
