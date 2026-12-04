import Foundation
import CoreGraphics
import LetsLapseKit

// lapse align / denoise / crowd / brighten — the burst-stacking outputs,
// headless (docs/burst-stacking.md). Each takes a project folder (its
// `source/` is used), a folder of stills, or a list of stills.

/// Stills from a project, a folder, or explicit files; optionally a 0-based
/// inclusive range of them.
func stackingInputs(_ paths: [String], range: ClosedRange<Int>?) -> [URL] {
    var urls: [URL] = []
    for path in paths {
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
            urls += projectStills(path) ?? discoverStills(in: sourceFolder(for: path))
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        } else {
            urls.append(URL(fileURLWithPath: path))
        }
    }
    if let range {
        let upper = min(range.upperBound, urls.count - 1)
        guard range.lowerBound <= upper else { return [] }
        urls = Array(urls[range.lowerBound...upper])
    }
    return urls
}

/// A project folder's stills in the project's own order
/// (`project.json` › `capture.sourceFileNames`), nil when it isn't one.
func projectStills(_ path: String) -> [URL]? {
    let folder = URL(fileURLWithPath: path)
    guard let data = try? Data(contentsOf: folder.appendingPathComponent("project.json")),
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let capture = json["capture"] as? [String: Any],
          let names = capture["sourceFileNames"] as? [String] else { return nil }
    let urls = names
        .filter { stillExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
        .map { folder.appendingPathComponent($0) }
        .filter { FileManager.default.fileExists(atPath: $0.path) }
    return urls.isEmpty ? nil : urls
}

func parseRange(_ text: String?) -> ClosedRange<Int>? {
    guard let text else { return nil }
    let parts = text.split(separator: "-").compactMap { Int($0) }
    guard parts.count == 2, parts[0] <= parts[1] else { fail("--range needs A-B (0-based, inclusive)") }
    return parts[0]...parts[1]
}

func printAlignment(_ result: BurstAlignment.Result) {
    print("alignment · \(result.frames.count) frames · \(result.width)×\(result.height) · reference \(result.referenceName) · \(String(format: "%.1f", result.measureSeconds)) s")
    for frame in result.frames {
        let t = frame.transform
        let line = String(format: "  %@ %-22@ dx %7.2f dy %7.2f rot %6.3f° scale %.4f · sharp %.2f · tiles %d/%d · resp %.2f · resid %.2f px · %@",
                          frame.kept ? "✓" : "✗", frame.name as NSString, t.dx, t.dy, t.degrees, t.scale,
                          frame.relativeSharpness, frame.inliers, frame.tiles, frame.response, frame.residual,
                          (frame.dropReason ?? frame.model) as NSString)
        print(line + (frame.projectiveResidual.map { String(format: " · proj %.2f px", $0) } ?? ""))
    }
    print(String(format: "  crop %d,%d %d×%d (%.1f%% of the frame)", result.crop.x, result.crop.y, result.crop.width, result.crop.height, result.cropFraction * 100))
    print("ALIGN: \(result.summary)")
}

func runAlign(paths: [String], range: ClosedRange<Int>?, jsonPath: String?, rigid: Bool, framesOut: String?, cropCentre: CGPoint?) throws {
    let urls = stackingInputs(paths, range: range)
    guard urls.count >= 2 else { fail("align needs at least two stills") }
    var configuration = BurstAlignment.Configuration()
    configuration.allowScale = !rigid
    let result = try BurstAlignment.align(urls: urls, configuration: configuration)
    printAlignment(result)
    if let framesOut {
        // Every kept frame aligned and cropped, a 100 % crop of each — for
        // flicking through to judge registration and per-frame blur.
        let directory = URL(fileURLWithPath: framesOut)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = try AlignedFrameStore.build(urls: urls, alignment: result)
        let side = min(600, store.width / 2, store.height / 2)
        let centre = cropCentre.map { CGPoint(x: $0.x * CGFloat(store.width), y: $0.y * CGFloat(store.height)) }
            ?? CGPoint(x: store.width / 2, y: store.height / 2)
        let region = CGRect(x: centre.x - CGFloat(side) / 2, y: centre.y - CGFloat(side) / 2, width: CGFloat(side), height: CGFloat(side))
        for slot in 0..<store.count {
            let entry = store.entries[slot]
            if let image = StackOutput.preview(rgb: store.frame(slot), width: store.width, height: store.height, colorSpace: store.colorSpace, region: region) {
                let name = (slot == store.referenceSlot ? "ref-" : "") + (entry.name as NSString).deletingPathExtension + ".png"
                try StackOutput.writePNG(image, to: directory.appendingPathComponent(name))
            }
        }
        print("aligned crops → \(framesOut)")
    }
    if let jsonPath {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(result).write(to: URL(fileURLWithPath: jsonPath))
    }
}

/// Writes the A/B pictures next to an output: the whole stack, and the
/// reference frame vs the stack at 100 % on a centred crop.
func writeComparison(_ output: BurstStacking.Output, directory: URL, stem: String, exposure: Float, cropCentre: CGPoint?) throws {
    let result = output.result
    if let full = StackOutput.preview(result, exposure: exposure, maxSide: 2048) {
        try StackOutput.writeJPEG(full, to: directory.appendingPathComponent("\(stem)-preview.jpg"))
    }
    let side = min(800, result.width / 2, result.height / 2)
    let centre = cropCentre.map { CGPoint(x: $0.x * CGFloat(result.width), y: $0.y * CGFloat(result.height)) }
        ?? CGPoint(x: result.width / 2, y: result.height / 2)
    let region = CGRect(x: centre.x - CGFloat(side) / 2, y: centre.y - CGFloat(side) / 2, width: CGFloat(side), height: CGFloat(side))
    guard let reference = output.reference else { return }
    if let left = StackOutput.preview(rgb: reference, width: result.width, height: result.height, colorSpace: result.colorSpace, exposure: exposure, region: region),
       let right = StackOutput.preview(result, exposure: exposure, maxSide: nil).flatMap({ _ in
           StackOutput.preview(rgb: result.rgb, width: result.width, height: result.height, colorSpace: result.colorSpace, exposure: exposure, region: region)
       }),
       let pair = StackOutput.sideBySide(left, right) {
        try StackOutput.writePNG(pair, to: directory.appendingPathComponent("\(stem)-compare-100.png"))
    }
    if let whole = StackOutput.preview(rgb: reference, width: result.width, height: result.height, colorSpace: result.colorSpace, exposure: exposure, maxSide: 2048) {
        try StackOutput.writeJPEG(whole, to: directory.appendingPathComponent("\(stem)-reference.jpg"))
    }
}

func parseCentre(_ text: String?) -> CGPoint? {
    guard let text else { return nil }
    let parts = text.split(separator: ",").compactMap { Double($0) }
    guard parts.count == 2 else { fail("--at needs X,Y as fractions of the frame") }
    return CGPoint(x: parts[0], y: parts[1])
}

func runDenoise(paths: [String], range: ClosedRange<Int>?, out: String, scale: Double, exposure: Float, cropCentre: CGPoint?, method: String?, strength: Double?, phone: Bool) throws {
    let urls = stackingInputs(paths, range: range)
    guard urls.count >= 2 else { fail("denoise needs at least two stills") }
    var configuration = BurstStacking.DenoiseConfiguration()
    configuration.scale = scale
    if phone { configuration.alignment.workers = 2 }
    if let method {
        guard let parsed = StackMethod(rawValue: method) else {
            fail("--method is one of \(StackMethod.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        configuration.combine = StackCombineConfiguration(method: parsed)
    }
    if let strength { configuration.combine.frequency.strength = strength }
    let outURL = URL(fileURLWithPath: out)
    let directory = outURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let stem = outURL.deletingPathExtension().lastPathComponent
    let output = try BurstStacking.denoise(
        urls: urls, output: outURL.deletingPathExtension(), configuration: configuration, keepReference: !phone, log: { print($0) })
    printAlignment(output.report.alignment)
    try output.report.write(to: directory.appendingPathComponent("\(stem).json"))
    if !phone { try writeComparison(output, directory: directory, stem: stem, exposure: exposure, cropCentre: cropCentre) }
    print(String(format: "DENOISE: %@ → %@ · %d×%d · %.1f s (decode %.1f s, combine %.1f s)",
                 output.report.summary, output.url.lastPathComponent, output.report.outputWidth, output.report.outputHeight,
                 output.report.totalSeconds, output.report.decodeSeconds, output.report.diagnostics.combineSeconds))
}

func runCrowd(paths: [String], range: ClosedRange<Int>?, out: String, frames: Int, anchor: Double, accept: Double, exposure: Float, cropCentre: CGPoint?, phone: Bool) throws {
    let urls = stackingInputs(paths, range: range)
    guard urls.count >= 3 else { fail("crowd needs at least three stills") }
    var configuration = CrowdRemoval.Configuration()
    configuration.frameCount = frames
    configuration.anchor = anchor
    configuration.acceptContestedShare = accept
    if phone { configuration.alignment.workers = 2 }
    let outURL = URL(fileURLWithPath: out)
    let directory = outURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let stem = outURL.deletingPathExtension().lastPathComponent
    let output = try CrowdRemoval.run(
        urls: urls, output: outURL.deletingPathExtension(), configuration: configuration, keepReference: !phone, log: { print($0) })
    printAlignment(output.report.alignment)
    try output.report.write(to: directory.appendingPathComponent("\(stem).json"))
    if !phone { try writeComparison(output, directory: directory, stem: stem, exposure: exposure, cropCentre: cropCentre) }
    if let overlay = StackOutput.agreementOverlay(output.result, contested: configuration.combine.contestedAgreement) {
        try StackOutput.writePNG(overlay, to: directory.appendingPathComponent("\(stem)-contested.png"))
    }
    print(String(format: "CROWD: %@ → %@ · contested %.2f%% · %.1f s",
                 output.report.summary, output.url.lastPathComponent,
                 output.report.diagnostics.contestedShare * 100, output.report.totalSeconds))
}

func runBrighten(paths: [String], range: ClosedRange<Int>?, out: String, counts: [Int], scale: Double, exposure: Double, phone: Bool) throws {
    let urls = stackingInputs(paths, range: range)
    guard !urls.isEmpty else { fail("brighten needs stills") }
    var configuration = BrighteningStack.Configuration()
    configuration.counts = counts
    configuration.scale = scale
    configuration.exposure = exposure
    if phone { configuration.workers = 2 }
    let report = try BrighteningStack.run(urls: urls, directory: URL(fileURLWithPath: out), configuration: configuration, log: { print($0) })
    print("BRIGHTEN: \(report.metrics.count) counts · \(String(format: "%.1f", report.totalSeconds)) s → \(out)/report.html")
}
