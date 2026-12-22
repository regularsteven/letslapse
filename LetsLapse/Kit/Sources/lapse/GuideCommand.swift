import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import LetsLapseKit

// lapse guide — the Shape guide's two questions, headless (#131,
// docs/shape-guide-capture.md):
//
//   lapse guide <image>… [--at x,y] [--overlay <dir>]
//       What would "tap the subject" pick in this picture? Runs the same
//       subject lift the capture screen runs, on a photo instead of a preview
//       frame — the way to find out whether a subject lifts cleanly before
//       walking a route for it.
//
//   lapse guide --log <project-or-source-dir>
//       What did a shoot's guide record? Frames, flags by reason, how far the
//       subject strayed and what the countdown did — the numbers a field test
//       is judged from.

/// Decodes a picture upright, no wider or taller than `longEdge`.
private func uprightImage(at url: URL, longEdge: Int) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: longEdge,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
}

func runGuidePick(paths: [String], at point: CGPoint?, overlayDirectory: String?) throws {
    guard #available(macOS 14.0, *) else { fail("guide needs macOS 14 or later (subject lifting)") }
    var picked = 0
    for path in paths {
        let url = URL(fileURLWithPath: path)
        guard let image = uprightImage(at: url, longEdge: 1536) else {
            print("\(url.lastPathComponent): could not read")
            continue
        }
        let lift = try SubjectLift(image: image)
        print("\(url.lastPathComponent) · \(image.width)×\(image.height) · \(lift.subjects.count) subject\(lift.subjects.count == 1 ? "" : "s") · \(String(format: "%.0f ms", lift.seconds * 1000))")
        for subject in lift.subjects {
            print(String(
                format: "  #%d  centre %.1f%%, %.1f%%  size %.1f%% × %.1f%%  fills %.0f%% of its bounds%@",
                subject.instance, subject.rect.midX * 100, subject.rect.midY * 100,
                subject.rect.width * 100, subject.rect.height * 100, subject.coverage * 100,
                subject.coverage < 0.35 ? "  (patchy)" : ""))
        }
        var chosen: SubjectLift.Subject?
        if let point {
            chosen = lift.subject(at: point)
            if let chosen {
                picked += 1
                print(String(format: "  tap at %.0f%%, %.0f%% picks #%d", point.x * 100, point.y * 100, chosen.instance))
            } else {
                print(String(format: "  tap at %.0f%%, %.0f%% picks nothing — the app would offer a drawn shape", point.x * 100, point.y * 100))
            }
        }
        if let overlayDirectory {
            let folder = URL(fileURLWithPath: overlayDirectory, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let out = folder.appendingPathComponent(url.deletingPathExtension().lastPathComponent + "-guide.png")
            try writeGuideOverlay(image: image, subjects: lift.subjects, chosen: chosen, point: point, to: out)
            print("  overlay → \(out.path)")
        }
    }
    if point != nil {
        print("GUIDE PICK: \(picked) of \(paths.count) pictures picked a subject")
    }
}

@available(macOS 14.0, *)
private func writeGuideOverlay(
    image: CGImage, subjects: [SubjectLift.Subject], chosen: SubjectLift.Subject?, point: CGPoint?, to url: URL
) throws {
    let width = image.width, height = image.height
    guard let context = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { fail("could not draw the overlay") }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    // Core Graphics draws from the bottom-left; the rects are top-left.
    func flipped(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX * CGFloat(width), y: (1 - rect.maxY) * CGFloat(height),
               width: rect.width * CGFloat(width), height: rect.height * CGFloat(height))
    }
    context.setLineWidth(max(2, CGFloat(width) / 400))
    for subject in subjects {
        let isChosen = subject.instance == chosen?.instance
        context.setStrokeColor(isChosen
            ? CGColor(red: 0.2, green: 0.78, blue: 0.35, alpha: 1)
            : CGColor(red: 1, green: 0.7, blue: 0.25, alpha: 1))
        context.stroke(flipped(subject.rect))
    }
    if let point {
        let radius = CGFloat(width) / 120
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fillEllipse(in: CGRect(
            x: point.x * CGFloat(width) - radius, y: (1 - point.y) * CGFloat(height) - radius,
            width: radius * 2, height: radius * 2))
    }
    guard let rendered = context.makeImage(),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { fail("could not write \(url.path)") }
    CGImageDestinationAddImage(destination, rendered, nil)
    guard CGImageDestinationFinalize(destination) else { fail("could not write \(url.path)") }
}

func runGuideLog(path: String) throws {
    let folder = sourceFolder(for: path)
    let url = folder.appendingPathComponent(ShapeGuideLog.fileName)
    guard FileManager.default.fileExists(atPath: url.path) else {
        fail("no \(ShapeGuideLog.fileName) in \(folder.path) — not a Shape guide shoot")
    }
    let log = try ShapeGuideLog.load(from: url)
    let summary = log.summary
    print("guide log · \(summary.frames) frames · \(summary.flagged) flagged")
    for (reason, count) in summary.byReason.sorted(by: { $0.key < $1.key }) {
        print("  \(reason): \(count)")
    }
    if !log.flaggedFrames.isEmpty {
        print("  flagged frames: \(log.flaggedFrames.map { String($0 + 1) }.joined(separator: ", "))")
    }
    if let median = summary.medianOffset, let worst = summary.worstOffset {
        print(String(format: "  subject off its target: median %.1f%% of the frame, worst %.1f%%", median * 100, worst * 100))
    }
    var drift = "n/a"
    if let range = summary.horizontalRange {
        drift = String(format: "%.0f%%..%.0f%%", range.lowerBound * 100, range.upperBound * 100)
        print("  subject across the frame: \(drift)")
    }
    var countdown = "n/a"
    if let range = summary.intervalRange {
        countdown = String(format: "%.1f..%.1f s", range.lowerBound, range.upperBound)
        print("  countdown: \(countdown)")
    }
    let paused = log.entries.compactMap(\.pausedBefore).reduce(0, +)
    if paused > 0 { print(String(format: "  paused: %.0f s", paused)) }
    if let plan = try? ShapeGuidePlan.load(from: folder.appendingPathComponent(ShapeGuidePlan.fileName)) {
        print("  plan: \(plan.name) · \(plan.waypoints.count) waypoints · \(plan.totalFrames) frames")
        for note in plan.legNotes() {
            switch note.kind {
            case .largeGrowth:
                print(String(format: "    leg %d: the subject changes size %.0f%% a frame", note.leg + 1, (note.amount - 1) * 100))
            case .largeTurn:
                print(String(format: "    leg %d: the camera turns %.0f° between its waypoints", note.leg + 1, note.amount))
            }
        }
    }
    print("GUIDE LOG: \(summary.frames) frames · \(summary.flagged) flagged · across \(drift) · countdown \(countdown)")
}
