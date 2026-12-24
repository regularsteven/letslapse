#if os(iOS)
import SwiftUI
import LetsLapseKit

// Shape guide (#131) — what the capture screen draws for the mode.
//
// Three pieces, each reading the `@Observable` session directly so that the
// tracker's fifteen readings a second and the countdown's ten ticks re-render
// these views and nothing else on the capture screen:
//
// - `ShapeGuideOverlay` — over the picture: the target, where the subject
//   really is, the difference between them, the ghost of the last frame, and
//   the guide-setting state's own gestures and bar.
// - `ShapeGuideArmedRow` — under the dials while armed: Set guide, Plan.
// - `ShapeGuideReadout` — the running HUD: count, countdown, pause.

private extension Color {
    /// Aligned, steady, good — the same green the level and the Scanner use.
    static let guideGood = LL.levelGood
    static let guideChrome = Color(red: 0.17, green: 0.17, blue: 0.18).opacity(0.9)
}

// MARK: - The overlay

struct ShapeGuideOverlay: View {
    let session: ShapeGuideSession
    /// An upright picture point (top-left origin, 0…1) in this view's space.
    let place: (CGPoint) -> CGPoint
    /// A point in this view's space as an upright picture point.
    let locate: (CGPoint) -> CGPoint
    let onFinishPlan: () -> Void

    @State private var dragStart: CGPoint?
    @State private var dragMovesGuide = false
    @State private var lastDrag: CGPoint?
    @State private var lastMagnification: CGFloat = 1
    @State private var isPinching = false

    var body: some View {
        ZStack {
            if session.isSettingGuide {
                // The guide state owns every touch on the picture: nothing
                // reaches the lens pinch, the mode swipe or tap-to-focus.
                Color.black.opacity(0.001)
                    .contentShape(Rectangle())
                    .gesture(settingGestures)
            }
            ghost
            markers
            VStack(spacing: 8) {
                topLine
                Spacer(minLength: 0)
                if session.isSettingGuide { settingBar }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 10)
        }
        .animation(.easeOut(duration: 0.12), value: session.tracked)
        .animation(.easeOut(duration: 0.18), value: session.isAligned)
    }

    // MARK: Geometry

    private func rect(_ upright: CGRect) -> CGRect {
        let a = place(CGPoint(x: upright.minX, y: upright.minY))
        let b = place(CGPoint(x: upright.maxX, y: upright.maxY))
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    private var pictureRect: CGRect { rect(CGRect(x: 0, y: 0, width: 1, height: 1)) }

    // MARK: Ghost

    /// The frame just taken, faint over the live view: line the scene up with
    /// itself and the subject follows.
    @ViewBuilder
    private var ghost: some View {
        if session.showsGhost, session.phase != .idle, let image = session.ghost {
            let frame = pictureRect
            Image(decorative: image, scale: 1)
                .resizable()
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
                .opacity(0.28)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    // MARK: Markers

    @ViewBuilder
    private var markers: some View {
        let aligned = session.isAligned
        if let target = session.drawnTarget {
            let frame = rect(target.rect)
            // The target: a dashed outline in the guide's own shape.
            GuideOutline(kind: target.kind)
                .stroke(
                    aligned ? Color.guideGood : Color.white.opacity(0.9),
                    style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
                .frame(width: frame.width, height: frame.height)
                .position(x: frame.midX, y: frame.midY)
                .allowsHitTesting(false)
            // The countdown rides the target itself, so eyes stay on the
            // subject: the outline fills as the beat comes.
            if let fill = countdownFill {
                GuideOutline(kind: target.kind)
                    .trim(from: 0, to: fill)
                    .stroke(aligned ? Color.guideGood : LL.amber,
                            style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .frame(width: frame.width, height: frame.height)
                    .position(x: frame.midX, y: frame.midY)
                    .allowsHitTesting(false)
            }
            if let tracked = session.tracked, session.follows {
                let current = rect(tracked)
                // Where the subject actually is: corner brackets, amber until
                // it sits on the target, then green.
                CornerBrackets()
                    .stroke(aligned ? Color.guideGood : LL.amber,
                            style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                    .frame(width: current.width, height: current.height)
                    .position(x: current.midX, y: current.midY)
                    .allowsHitTesting(false)
                if !aligned {
                    // The drift itself, drawn: from where it is to where it
                    // should be.
                    Path { path in
                        path.move(to: CGPoint(x: current.midX, y: current.midY))
                        path.addLine(to: CGPoint(x: frame.midX, y: frame.midY))
                    }
                    .stroke(LL.amber.opacity(0.85), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .allowsHitTesting(false)
                    Circle()
                        .fill(LL.amber)
                        .frame(width: 6, height: 6)
                        .position(x: current.midX, y: current.midY)
                        .allowsHitTesting(false)
                }
            }
            if let nudge = session.nudge, !session.isSettingGuide {
                Text(nudge.label)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(LL.amber, in: Capsule())
                    .position(x: frame.midX, y: min(frame.maxY + 22, pictureRect.maxY - 16))
                    .allowsHitTesting(false)
            }
        }
    }

    /// How much of the target's outline is filled: the countdown's progress,
    /// or the ready hold while the pace is being set.
    private var countdownFill: CGFloat? {
        switch session.countdown {
        case .beat(let remaining, let interval)?:
            guard interval > 0 else { return nil }
            return CGFloat(min(max(1 - remaining / interval, 0), 1))
        case .settingPace(_, _, let hold)?:
            return hold > 0 ? CGFloat(hold) : nil
        case .paused?, nil:
            return nil
        }
    }

    // MARK: Words

    @ViewBuilder
    private var topLine: some View {
        if let line = statusLine {
            Text(line.text)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(line.tint == .white ? Color.white : Color.black)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    line.tint == .white ? AnyShapeStyle(Color.black.opacity(0.55)) : AnyShapeStyle(line.tint),
                    in: Capsule())
                .allowsHitTesting(false)
                .accessibilityAddTraits(.updatesFrequently)
        }
    }

    private var statusLine: (text: String, tint: Color)? {
        if !session.trackerAttached { return ("Tracking isn't available right now", LL.levelOff) }
        // While a shape is being drawn or moved, the next drag re-follows by
        // itself; the tool's own instruction is the useful line.
        let redrawing = session.isSettingGuide && session.followsDrawnOutline
        if session.trackingLost, !redrawing {
            return (session.followsDrawnOutline
                        ? "Lost it — frame it in the shape, then tap"
                        : "Lost the subject — tap it again",
                    LL.levelFar)
        }
        if let notice = session.notice { return (notice, .white) }
        if session.isSettingGuide {
            if session.activePlan != nil { return ("Tap your subject", .white) }
            switch session.tool {
            case .subject:
                return (session.guide == nil ? "Tap your subject" : "Drag to move · pinch to size", .white)
            case .rectangle:
                return (session.guide == nil ? "Drag to draw a rectangle" : "Drag to move · pinch to size", .white)
            case .ellipse:
                return (session.guide == nil ? "Drag to draw a circle" : "Drag to move · pinch to size", .white)
            }
        }
        if session.phase != .idle, session.needsSubject {
            return (session.followsDrawnOutline ? "Frame it in the shape, then tap" : "Tap your subject", LL.amber)
        }
        return nil
    }

    // MARK: Setting the guide

    private var settingGestures: some Gesture {
        SpatialTapGesture()
            .onEnded { value in _ = session.handleTap(at: locate(value.location)) }
            .simultaneously(with: dragGesture)
            .simultaneously(with: magnifyGesture)
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                // Two fingers are a pinch: the first finger's travel before
                // the second lands must not draw or drag anything.
                guard !isPinching else { return }
                let start = locate(value.startLocation)
                let now = locate(value.location)
                if dragStart == nil {
                    dragStart = start
                    lastDrag = start
                    // A drag that begins on the guide moves it. Anywhere else,
                    // a drawing tool draws a new shape; the subject tool has
                    // nothing to draw, so the drag still moves the guide.
                    let onGuide = session.guide.map { $0.rect.insetBy(dx: -0.03, dy: -0.03).contains(start) } ?? false
                    dragMovesGuide = onGuide || session.tool == .subject || session.activePlan != nil
                }
                if dragMovesGuide {
                    let previous = lastDrag ?? start
                    session.moveGuide(byX: Double(now.x - previous.x), y: Double(now.y - previous.y), finished: false)
                } else if Self.isDrawable(from: start, to: now) {
                    session.draw(CGRect(x: start.x, y: start.y, width: now.x - start.x, height: now.y - start.y),
                                 finished: false)
                }
                lastDrag = now
            }
            .onEnded { value in
                defer {
                    dragStart = nil
                    lastDrag = nil
                    dragMovesGuide = false
                }
                guard !isPinching, dragStart != nil else { return }
                let start = locate(value.startLocation)
                let end = locate(value.location)
                if dragMovesGuide {
                    session.moveGuide(byX: 0, y: 0, finished: true)
                } else if Self.isDrawable(from: start, to: end) {
                    session.draw(CGRect(x: start.x, y: start.y, width: end.x - start.x, height: end.y - start.y),
                                 finished: true)
                }
            }
    }

    /// A drag has to cover some ground before it is a shape: a twitch of the
    /// finger must not replace a guide with a speck.
    private static func isDrawable(from start: CGPoint, to end: CGPoint) -> Bool {
        max(abs(end.x - start.x), abs(end.y - start.y)) >= 0.04
    }

    /// The pinch resizes the guide. The lens is not asked.
    private var magnifyGesture: some Gesture {
        MagnificationGesture()
            .onChanged { value in
                isPinching = true
                guard lastMagnification > 0 else { return }
                session.scaleGuide(by: Double(value / lastMagnification), finished: false)
                lastMagnification = value
            }
            .onEnded { _ in
                session.scaleGuide(by: 1, finished: true)
                lastMagnification = 1
                isPinching = false
            }
    }

    @ViewBuilder
    private var settingBar: some View {
        VStack(spacing: 8) {
            if session.isPlanning {
                planningBar
            } else if session.activePlan == nil {
                HStack(spacing: 6) {
                    toolChip(.subject, "Subject", "person.and.background.dotted")
                    toolChip(.rectangle, "Rectangle", "rectangle")
                    toolChip(.ellipse, "Circle", "circle")
                }
            }
            // The walk has its own rows (`planningBar`); this one is the
            // guide's options and the way out of the guide state.
            if !session.isPlanning {
                HStack(spacing: 8) {
                    if session.activePlan == nil, session.tool != .subject {
                        chip(session.followsDrawnShape ? "Follows it" : "Outline only",
                             symbol: session.followsDrawnShape ? "scope" : "square.dashed",
                             isOn: session.followsDrawnShape) {
                            session.followsDrawnShape.toggle()
                            session.followDrawnShape()
                        }
                        .accessibilityHint("Whether the shape follows what is inside it")
                    }
                    if session.activePlan == nil, session.follows {
                        chip(session.holdsSize ? "Size held" : "Size free",
                             symbol: session.holdsSize ? "lock" : "arrow.up.left.and.arrow.down.right",
                             isOn: session.holdsSize) {
                            session.holdsSize.toggle()
                        }
                        .accessibilityHint("Free lets the subject grow as you approach; only its place is held")
                    }
                    if session.guide != nil, session.activePlan == nil {
                        iconChip("xmark", label: "Clear the guide") { session.clearGuide() }
                    }
                    Spacer(minLength: 0)
                    Button {
                        session.finishSettingGuide()
                    } label: {
                        Text("Done")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 7)
                            .background(LL.amber, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Done setting the guide")
                }
            }
        }
        .padding(10)
        .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    /// The walk's own bar. Three short rows rather than one long one: it
    /// shares a phone's width with the picture, and "Add waypoint" has to be
    /// the easiest thing on it to hit while standing on a promenade.
    private var planningBar: some View {
        let count = session.draft?.waypoints.count ?? 0
        return VStack(spacing: 8) {
            HStack(spacing: 6) {
                toolChip(.subject, "Subject", "person.and.background.dotted")
                toolChip(.rectangle, "Rectangle", "rectangle")
                toolChip(.ellipse, "Circle", "circle")
            }
            HStack(spacing: 8) {
                Text(count == 1 ? "1 waypoint" : "\(count) waypoints")
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.7))
                Spacer(minLength: 0)
                if session.tracked != nil, session.guide != nil {
                    chip("Match subject", symbol: "scope", isOn: false) { session.matchSubject() }
                        .accessibilityHint("Puts the guide where the subject is now")
                }
                if session.guide != nil {
                    iconChip("xmark", label: "Clear the guide") { session.clearGuide() }
                }
                if count > 0 {
                    iconChip("arrow.uturn.backward", label: "Remove the last waypoint") {
                        session.removeLastWaypoint()
                    }
                }
            }
            HStack(spacing: 8) {
                Button {
                    onFinishPlan()
                } label: {
                    Text(count >= 2 ? "Finish" : "Cancel")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(Color.guideChrome, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(count >= 2 ? "Finish the plan" : "Cancel the plan")
                Spacer(minLength: 0)
                Button {
                    session.addWaypoint()
                } label: {
                    Label("Add waypoint", systemImage: "mappin.and.ellipse")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(LL.amber, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func toolChip(_ kind: ShapeGuide.Kind, _ label: String, _ symbol: String) -> some View {
        chip(label, symbol: symbol, isOn: session.tool == kind) {
            guard session.tool != kind else { return }
            session.tool = kind
            // A different tool is a different guide: the old one would be
            // drawn in the new tool's shape.
            session.clearGuide()
        }
    }

    /// A chip that is only its glyph, for the actions a word would not fit.
    private func iconChip(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: 30, height: 28)
                .background(Capsule().fill(Color.guideChrome))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func chip(_ label: String, symbol: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(label, systemImage: symbol)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(isOn ? LL.amber : .white.opacity(0.75))
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Capsule().fill(isOn ? LL.amber.opacity(0.18) : Color.guideChrome))
                .overlay(Capsule().stroke(isOn ? LL.amber.opacity(0.8) : .clear, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

/// The guide's own outline: a rectangle, or an ellipse.
private struct GuideOutline: Shape {
    let kind: ShapeGuide.Kind

    func path(in rect: CGRect) -> Path {
        switch kind {
        case .ellipse:
            return Path(ellipseIn: rect)
        case .rectangle, .subject:
            return Path(roundedRect: rect, cornerRadius: min(6, min(rect.width, rect.height) / 4))
        }
    }
}

/// Four corner marks round a box — where the subject actually is.
private struct CornerBrackets: Shape {
    func path(in rect: CGRect) -> Path {
        let arm = max(6, min(rect.width, rect.height) * 0.22)
        var path = Path()
        for (corner, dx, dy) in [
            (CGPoint(x: rect.minX, y: rect.minY), 1.0, 1.0),
            (CGPoint(x: rect.maxX, y: rect.minY), -1.0, 1.0),
            (CGPoint(x: rect.maxX, y: rect.maxY), -1.0, -1.0),
            (CGPoint(x: rect.minX, y: rect.maxY), 1.0, -1.0),
        ] {
            path.move(to: CGPoint(x: corner.x + CGFloat(dx) * arm, y: corner.y))
            path.addLine(to: corner)
            path.addLine(to: CGPoint(x: corner.x, y: corner.y + CGFloat(dy) * arm))
        }
        return path
    }
}

// MARK: - Armed: under the dials

/// What Shape adds under the EVERY/MODE/BLEND row while it is armed and
/// nothing is running: the two ways in — set a guide and shoot, or plan a
/// shoot first.
struct ShapeGuideArmedRow: View {
    let session: ShapeGuideSession
    let onPlan: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            DialCaption(text: "GUIDE")
            // Words, not glyphs, like PAPER's chips: the row shares a 393 pt
            // line with its caption, and three labelled glyphs do not fit it.
            HStack(spacing: 6) {
                if let plan = session.activePlan {
                    chip("\(plan.name) · \(plan.totalFrames)", isOn: true, action: onPlan)
                        .frame(maxWidth: 150)
                        .accessibilityLabel("Plan: \(plan.name), \(plan.totalFrames) frames")
                    chip(session.needsSubject ? "Tap subject" : "Subject set", isOn: !session.needsSubject) {
                        session.beginSettingGuide()
                    }
                } else {
                    chip(session.guide == nil ? "Set guide" : "Guide set", isOn: session.guide != nil) {
                        session.beginSettingGuide()
                    }
                    .accessibilityHint("Pick your subject or draw a shape")
                    chip("Plan a shoot", isOn: false, action: onPlan)
                }
                chip("Ghost", isOn: session.showsGhost) {
                    session.showsGhost.toggle()
                }
                .accessibilityLabel("Ghost the last frame")
                .accessibilityValue(session.showsGhost ? "On" : "Off")
            }
        }
    }

    private func chip(_ label: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(isOn ? LL.amber : .white.opacity(0.6))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Capsule().fill(isOn ? LL.amber.opacity(0.18) : Color.guideChrome))
                .overlay(Capsule().stroke(isOn ? LL.amber.opacity(0.8) : .clear, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Running: the HUD

/// What a running Shape shoot shows. The same order of importance as the
/// Scanner's HUD and for the same reason — the eyes are on the subject, so
/// the count is the one large thing and the state line is an instruction.
struct ShapeGuideReadout: View {
    let session: ShapeGuideSession

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(session.frames)")
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .contentTransition(.numericText())
                    if let plan = session.activePlan {
                        Text("/ \(plan.totalFrames)")
                            .font(.system(size: 17, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white.opacity(0.45))
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(stateText)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(stateTint)
                    Text(detailText)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.6))
                }
                Spacer(minLength: 4)
                pauseButton
            }
            if let line = planLine {
                Label(line, systemImage: "mappin.and.ellipse")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var stateText: String {
        if session.phase == .paused { return "Paused" }
        if session.trackingLost || session.needsSubject {
            return session.followsDrawnOutline ? "Frame it, then tap" : "Tap your subject"
        }
        switch session.countdown {
        case .settingPace(let shot, let total, let hold)?:
            return hold > 0 ? "Hold… \(shot) of \(total)" : "Setting your pace · \(shot) of \(total)"
        case .beat(let remaining, _)?:
            return String(format: "Next in %.1f s", remaining)
        case .paused?:
            return "Paused"
        case nil:
            return "Starting…"
        }
    }

    private var stateTint: Color {
        if session.phase == .paused { return LL.amber }
        if session.trackingLost || session.needsSubject { return LL.levelFar }
        if session.follows { return session.isAligned ? .guideGood : LL.amber }
        return session.isSteady ? .guideGood : LL.amber
    }

    /// The countdown's length, and how the shoot is going: "every 5.4 s · 2
    /// flagged · last: position".
    private var detailText: String {
        var parts: [String] = []
        if let interval = session.interval { parts.append(String(format: "every %.1f s", interval)) }
        parts.append(session.flagged == 1 ? "1 flagged" : "\(session.flagged) flagged")
        if !session.lastFlags.isEmpty {
            parts.append("last: " + session.lastFlags.reasons.map(Self.word).joined(separator: ", "))
        }
        return parts.joined(separator: " · ")
    }

    private static func word(_ reason: String) -> String {
        switch reason {
        case "steadiness": return "moving"
        case "trackingLost": return "subject lost"
        default: return reason
        }
    }

    /// Where the plan is heading: "Waypoint 3 in 6 frames · ≈ 40 m".
    private var planLine: String? {
        guard let position = session.planPosition else { return nil }
        guard let next = position.nextWaypoint else {
            return position.isComplete ? "Past the last waypoint — holding its guide" : "At the last waypoint"
        }
        var line = "Waypoint \(next + 1) in \(position.framesToNext) frame\(position.framesToNext == 1 ? "" : "s")"
        if let route = session.route, route.leg == position.leg {
            line += String(format: " · ≈ %.0f m", route.distanceToNext)
            // Rough, and said only when it is clear: the ground covered
            // against the frames taken. Ahead means the steps are too long
            // for the frames this leg was given. A fix too loose to place is
            // never reported at all (`routeProgress` declines it).
            let legFrames = Double(position.framesToNext) / max(1 - position.fraction, 0.05)
            let ahead = route.expectedFrame - Double(session.frames)
            if abs(ahead) > max(3, legFrames * 0.25) {
                line += ahead > 0 ? " · ahead of the plan" : " · behind the plan"
            }
        }
        return line
    }

    private var pauseButton: some View {
        Button {
            session.togglePause()
        } label: {
            Label(session.phase == .paused ? "Resume" : "Pause",
                  systemImage: session.phase == .paused ? "play.fill" : "pause.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(session.phase == .paused ? Color.black : Color.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(session.phase == .paused ? AnyShapeStyle(LL.amber) : AnyShapeStyle(Color.guideChrome),
                            in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityHint(session.phase == .paused ? "Picks the countdown back up" : "Stops the countdown without ending the shoot")
    }
}
#endif
