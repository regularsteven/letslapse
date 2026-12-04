import ImageIO
import XCTest
import CoreGraphics
import Accelerate
@testable import LetsLapseKit

/// A textured synthetic scene for the stacking tests: a coarse random grid
/// bilinearly interpolated (smooth, so a fractional resample is exact), plus
/// fine detail from a second, denser grid.
private struct StackScene {
    let coarse: [Double]
    let fine: [Double]
    let columns: Int
    let rows: Int
    let fineColumns: Int
    let fineRows: Int

    init(width: Int, height: Int, seed: UInt64 = 11) {
        var rng = SplitMix64(seed: seed)
        columns = width / 12 + 4; rows = height / 12 + 4
        fineColumns = width / 3 + 4; fineRows = height / 3 + 4
        coarse = (0..<(columns * rows)).map { _ in Double(rng.next() % 1000) / 1000 }
        fine = (0..<(fineColumns * fineRows)).map { _ in Double(rng.next() % 1000) / 1000 }
    }

    private func bilinear(_ grid: [Double], _ cols: Int, _ rws: Int, _ cell: Double, _ x: Double, _ y: Double) -> Double {
        let u = x / cell + 1, v = y / cell + 1
        let i = Int(u.rounded(.down)), j = Int(v.rounded(.down))
        let fu = u - Double(i), fv = v - Double(j)
        func at(_ a: Int, _ b: Int) -> Double { grid[min(max(b, 0), rws - 1) * cols + min(max(a, 0), cols - 1)] }
        return (at(i, j) * (1 - fu) + at(i + 1, j) * fu) * (1 - fv) + (at(i, j + 1) * (1 - fu) + at(i + 1, j + 1) * fu) * fv
    }

    /// Scene value at reference point (x, y), 0.05…0.65.
    func value(_ x: Double, _ y: Double) -> Double {
        0.05 + 0.4 * bilinear(coarse, columns, rows, 12, x, y) + 0.2 * bilinear(fine, fineColumns, fineRows, 3, x, y)
    }

    /// The frame a camera at `transform` sees: pixel q shows reference point
    /// transform⁻¹(q). Log-compressed, like `FramingLumaDecoder`'s planes.
    /// `blur` box-blurs by that radius; `soften` mixes that share of a
    /// radius-1 blur in (a slightly soft frame rather than a smeared one).
    func plane(width: Int, height: Int, transform: StackTransform, blur: Int = 0, soften: Float = 0) -> LumaPlane {
        var pixels = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let p = transform.referencePoint(forFrame: CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5), width: Double(width), height: Double(height))
                pixels[y * width + x] = Float(value(Double(p.x) - 0.5, Double(p.y) - 0.5))
            }
        }
        if blur > 0 { pixels = boxBlur(pixels, width: width, height: height, radius: blur) }
        if soften > 0 {
            let soft = boxBlur(pixels, width: width, height: height, radius: 1)
            pixels = zip(pixels, soft).map { $0 * (1 - soften) + $1 * soften }
        }
        var plane = LumaPlane(width: width, height: height, pixels: pixels)
        FramingMeasurement.logCompress(&plane)
        return plane
    }
}

private func boxBlur(_ pixels: [Float], width: Int, height: Int, radius: Int) -> [Float] {
    var out = pixels
    for y in 0..<height {
        for x in 0..<width {
            var sum: Float = 0, count: Float = 0
            for dy in -radius...radius {
                for dx in -radius...radius {
                    let sx = min(max(x + dx, 0), width - 1), sy = min(max(y + dy, 0), height - 1)
                    sum += pixels[sy * width + sx]; count += 1
                }
            }
            out[y * width + x] = sum / count
        }
    }
    return out
}

/// Gaussian noise from SplitMix64 (Box–Muller).
private struct Noise {
    var rng: SplitMix64
    init(seed: UInt64) { rng = SplitMix64(seed: seed) }
    mutating func next() -> Float {
        let u1 = max(Double(rng.next() % 1_000_000) / 1_000_000, 1e-9)
        let u2 = Double(rng.next() % 1_000_000) / 1_000_000
        return Float(sqrt(-2 * log(u1)) * cos(2 * .pi * u2))
    }
}

final class BurstStackingTests: XCTestCase {

    // MARK: - Transforms

    func testTransformRoundTripsAndComposes() {
        let w = 4032.0, h = 3024.0
        let a = StackTransform(dx: 12.5, dy: -7.25, degrees: 0.4, scale: 1.002)
        let p = CGPoint(x: 1000, y: 2500)
        let q = a.framePoint(forReference: p, width: w, height: h)
        let back = a.referencePoint(forFrame: q, width: w, height: h)
        XCTAssertEqual(Double(back.x), 1000, accuracy: 1e-6)
        XCTAssertEqual(Double(back.y), 2500, accuracy: 1e-6)

        // relative(to:) re-expresses f against n: n's view of a point maps
        // to f's view of the same point.
        let n = StackTransform(dx: -3, dy: 4, degrees: -0.2, scale: 0.999)
        let fRelN = a.relative(to: n, width: w, height: h)
        let inN = n.framePoint(forReference: p, width: w, height: h)
        let viaRelative = fRelN.framePoint(forReference: inN, width: w, height: h)
        XCTAssertEqual(Double(viaRelative.x), Double(q.x), accuracy: 1e-6)
        XCTAssertEqual(Double(viaRelative.y), Double(q.y), accuracy: 1e-6)

        // The same with a projective map in play.
        var projective = a
        projective.homography = [1.001, 0.002, 10, -0.001, 0.999, -5, 2e-7, -1e-7, 1]
        let pq = projective.framePoint(forReference: p, width: w, height: h)
        let pRel = projective.relative(to: n, width: w, height: h)
        let pVia = pRel.framePoint(forReference: inN, width: w, height: h)
        XCTAssertEqual(Double(pVia.x), Double(pq.x), accuracy: 1e-5)
        XCTAssertEqual(Double(pVia.y), Double(pq.y), accuracy: 1e-5)

        // Half-size decode: the point mapping scales with the frame.
        let half = projective.scaled(by: 0.5)
        let hq = half.framePoint(forReference: CGPoint(x: p.x / 2, y: p.y / 2), width: w / 2, height: h / 2)
        XCTAssertEqual(Double(hq.x) * 2, Double(pq.x), accuracy: 1e-5)
        XCTAssertEqual(Double(hq.y) * 2, Double(pq.y), accuracy: 1e-5)
    }

    // MARK: - Alignment

    func testAlignmentRecoversShiftRotationAndScale() {
        let w = 640, h = 480
        let scene = StackScene(width: w, height: h)
        let truths: [StackTransform] = [
            .identity,
            StackTransform(dx: 3.4, dy: -2.1, degrees: 0.25, scale: 1.0),
            StackTransform(dx: -5.7, dy: 4.2, degrees: -0.4, scale: 1.003),
            StackTransform(dx: 1.2, dy: 7.9, degrees: 0.1, scale: 0.998),
        ]
        let planes = truths.map { scene.plane(width: w, height: h, transform: $0) }
        var configuration = BurstAlignment.Configuration()
        configuration.referenceIndex = 0
        let result = BurstAlignment.align(planes: planes, names: ["a", "b", "c", "d"], fullWidth: w, fullHeight: h, configuration: configuration)
        XCTAssertEqual(result.referenceIndex, 0)
        for (frame, truth) in zip(result.frames, truths) {
            XCTAssertTrue(frame.kept, "\(frame.name) dropped: \(frame.dropReason ?? "")")
            // Every corner lands within a quarter pixel of the truth.
            for corner in [CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: w, y: h), CGPoint(x: 0, y: h)] {
                let got = frame.transform.framePoint(forReference: corner, width: Double(w), height: Double(h))
                let want = truth.framePoint(forReference: corner, width: Double(w), height: Double(h))
                XCTAssertLessThan(hypot(Double(got.x - want.x), Double(got.y - want.y)), 0.25, "\(frame.name) at \(corner)")
            }
        }
        // The crop lies inside every kept frame.
        let crop = result.crop.rect
        for frame in result.kept {
            for corner in [CGPoint(x: crop.minX, y: crop.minY), CGPoint(x: crop.maxX, y: crop.minY),
                           CGPoint(x: crop.maxX, y: crop.maxY), CGPoint(x: crop.minX, y: crop.maxY)] {
                let q = frame.transform.framePoint(forReference: corner, width: Double(w), height: Double(h))
                XCTAssertTrue(q.x >= -0.01 && q.y >= -0.01 && q.x <= CGFloat(w) + 0.01 && q.y <= CGFloat(h) + 0.01, "\(frame.name) \(q)")
            }
        }
        XCTAssertEqual(Double(result.crop.width) / Double(result.crop.height), Double(w) / Double(h), accuracy: 0.01)
        XCTAssertGreaterThan(result.cropFraction, 0.9)
    }

    func testSharpestFrameBecomesReferenceAndBlurredFrameIsDropped() {
        let w = 640, h = 480
        let scene = StackScene(width: w, height: h, seed: 3)
        let planes = [
            scene.plane(width: w, height: h, transform: .identity, soften: 0.25),
            scene.plane(width: w, height: h, transform: StackTransform(dx: 2, dy: 1)),  // sharpest
            scene.plane(width: w, height: h, transform: StackTransform(dx: -1, dy: 2), soften: 0.25),
            scene.plane(width: w, height: h, transform: StackTransform(dx: 1, dy: -2), blur: 4),  // smeared
        ]
        let result = BurstAlignment.align(planes: planes, names: ["a", "b", "c", "d"], fullWidth: w, fullHeight: h)
        XCTAssertEqual(result.referenceIndex, 1)
        XCTAssertFalse(result.frames[3].kept)
        XCTAssertEqual(result.frames[3].dropReason, "motion blur")
        XCTAssertTrue(result.frames[0].kept, "\(result.frames[0].dropReason ?? "") \(result.frames[0].relativeSharpness)")
        XCTAssertTrue(result.frames[2].kept, "\(result.frames[2].dropReason ?? "") \(result.frames[2].relativeSharpness)")
    }

    func testOverlapCropShrinksWithTheFrames() {
        func frame(_ t: StackTransform) -> BurstAlignment.Frame {
            BurstAlignment.Frame(index: 0, name: "", transform: t, sharpness: 1, relativeSharpness: 1, tiles: 0,
                                 inliers: 0, response: 1, residual: 0, kept: true, dropReason: nil, model: "similarity")
        }
        let none = BurstAlignment.overlapCrop(frames: [frame(.identity)], width: 1200, height: 900)
        XCTAssertEqual(none.width, 1200)
        XCTAssertEqual(none.height, 900)
        let shifted = BurstAlignment.overlapCrop(frames: [frame(.identity), frame(StackTransform(dx: 30, dy: 0))], width: 1200, height: 900)
        XCTAssertLessThanOrEqual(shifted.width, 1170)
        XCTAssertEqual(Double(shifted.width) / Double(shifted.height), 1200.0 / 900, accuracy: 0.01)
        let turned = BurstAlignment.overlapCrop(frames: [frame(.identity), frame(StackTransform(dx: 0, dy: 0, degrees: 1))], width: 1200, height: 900)
        XCTAssertLessThan(turned.width, 1200)
        XCTAssertGreaterThan(turned.width, 1100)
    }

    // MARK: - Combining

    /// N noisy frames of one flat-and-edged scene, RGB interleaved.
    private func frames(width: Int, height: Int, count: Int, sigma: Float, seed: UInt64,
                        edit: (Int, Int, Int, inout SIMD3<Float>) -> Void = { _, _, _, _ in }) -> [[Float]] {
        var noise = Noise(seed: seed)
        return (0..<count).map { f in
            var out = [Float](repeating: 0, count: width * height * 3)
            for y in 0..<height {
                for x in 0..<width {
                    var v = SIMD3<Float>(repeating: x < width / 2 ? 0.2 : 0.4) * SIMD3(1, 0.9, 0.8)
                    edit(f, x, y, &v)
                    let i = (y * width + x) * 3
                    out[i] = v[0] + sigma * noise.next()
                    out[i + 1] = v[1] + sigma * noise.next()
                    out[i + 2] = v[2] + sigma * noise.next()
                }
            }
            return out
        }
    }

    private func std(_ rgb: [Float], width: Int, x0: Int, x1: Int, y0: Int, y1: Int) -> Float {
        var values: [Float] = []
        for y in y0..<y1 { for x in x0..<x1 { values.append(rgb[(y * width + x) * 3 + 1]) } }
        let mean = values.reduce(0, +) / Float(values.count)
        return sqrt(values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Float(values.count))
    }

    func testRobustMeanCutsNoiseAndKeepsTheReferenceMoment() throws {
        let w = 192, h = 128, n = 8, sigma: Float = 0.01
        // A bright square crosses the scene in frames 1…7 at different places;
        // in the reference (frame 0) it isn't there.
        let input = frames(width: w, height: h, count: n, sigma: sigma, seed: 5) { f, x, y, v in
            guard f > 0 else { return }
            let left = 20 + f * 18
            if x >= left && x < left + 16 && y >= 40 && y < 56 { v = SIMD3(repeating: 0.9) }
        }
        let store = try AlignedFrameStore.inMemory(width: w, height: h, frames: input, referenceSlot: 0)
        let result = StackCombiner.combine(store, configuration: StackCombineConfiguration(method: .robustMean))
        // Static area: noise down by at least 2× (√8 = 2.8 ideal).
        let before = std(input[0], width: w, x0: 8, x1: 88, y0: 70, y1: 120)
        let after = std(result.rgb, width: w, x0: 8, x1: 88, y0: 70, y1: 120)
        XCTAssertLessThan(after, before / 2, "noise \(before) → \(after)")
        // Where the square passed, the output is the reference's background.
        var worst: Float = 0
        for y in 40..<56 { for x in 30..<170 {
            worst = max(worst, abs(result.rgb[(y * w + x) * 3 + 1] - (x < w / 2 ? 0.18 : 0.36)))
        } }
        XCTAssertLessThan(worst, 6 * sigma, "ghost of the moving square")
        XCTAssertGreaterThan(result.diagnostics.medianFramesUsed, 4)
    }

    func testRobustMeanKeepsTheReferencesEdgeWhenOtherFramesAreSofter() throws {
        let w = 128, h = 64, n = 6
        // Reference: a hard edge at x = 64. Others: the same edge smeared.
        var input = frames(width: w, height: h, count: n, sigma: 0.003, seed: 9)
        for f in 1..<n {
            for y in 0..<h {
                for x in 60..<68 {
                    let t = Float(x - 60) / 8
                    for c in 0..<3 {
                        let base: Float = c == 0 ? 1 : c == 1 ? 0.9 : 0.8
                        input[f][(y * w + x) * 3 + c] = (0.2 + 0.2 * t) * base
                    }
                }
            }
        }
        let store = try AlignedFrameStore.inMemory(width: w, height: h, frames: input, referenceSlot: 0)
        let merged = StackCombiner.combine(store, configuration: StackCombineConfiguration(method: .robustMean))
        let clipped = StackCombiner.combine(store, configuration: StackCombineConfiguration(method: .sigmaClippedMean))
        func step(_ rgb: [Float]) -> Float {
            var sum: Float = 0
            for y in 8..<(h - 8) { sum += rgb[(y * w + 64) * 3 + 1] - rgb[(y * w + 63) * 3 + 1] }
            return sum / Float(h - 16)
        }
        let reference = step(input[0])
        XCTAssertGreaterThan(step(merged.rgb), 0.9 * reference, "frequency merge kept \(step(merged.rgb) / reference)")
        XCTAssertGreaterThan(step(merged.rgb), step(clipped.rgb), "frequency merge should beat the per-pixel clip on edges")
    }

    func testMedianClippedMeanRemovesPassersByAndFlagsALingerer() throws {
        let w = 96, h = 64, n = 10, sigma: Float = 0.005
        let input = frames(width: w, height: h, count: n, sigma: sigma, seed: 21) { f, x, y, v in
            // Passers-by: a different square in each of frames 0, 3, 6.
            if [0, 3, 6].contains(f), x >= 10 + f * 6 && x < 22 + f * 6 && y >= 10 && y < 22 { v = SIMD3(repeating: 0.85) }
            // A lingerer: present in 7 of 10 frames at the same place.
            if f < 7, x >= 70 && x < 82 && y >= 40 && y < 52 { v = SIMD3(0.7, 0.1, 0.1) }
        }
        let store = try AlignedFrameStore.inMemory(width: w, height: h, frames: input, referenceSlot: 0)
        let result = StackCombiner.combine(store, configuration: StackCombineConfiguration(method: .medianClippedMean))
        // Passers-by gone.
        for x in 12..<60 {
            let g = result.rgb[(15 * w + x) * 3 + 1]
            XCTAssertEqual(g, x < w / 2 ? 0.18 : 0.36, accuracy: 5 * sigma, "passer-by left at x=\(x)")
        }
        // The lingerer stays (it is the majority), and the map says so.
        XCTAssertEqual(result.rgb[(45 * w + 75) * 3], 0.7, accuracy: 0.02)
        let agreement = try XCTUnwrap(result.agreement)
        XCTAssertLessThan(agreement[45 * w + 75], UInt8(0.75 * 255))
        XCTAssertGreaterThan(result.diagnostics.contestedShare, 0)
        XCTAssertLessThan(result.diagnostics.contestedShare, 0.1)
    }

    func testSumIsLinearAndUnnormalised() throws {
        let w = 32, h = 16
        let input = (0..<5).map { _ in [Float](repeating: 0.01, count: w * h * 3) }
        let store = try AlignedFrameStore.inMemory(width: w, height: h, frames: input)
        let result = StackCombiner.combine(store, configuration: StackCombineConfiguration(method: .sum))
        for value in result.rgb { XCTAssertEqual(value, 0.05, accuracy: 0.0002) }
        XCTAssertEqual(result.gains, [1, 1, 1, 1, 1])
    }

    /// The app's photo renders: 10-bit HEIC, the lined-up overlap scaled
    /// back to the frames' own size so crops, masks and text keep their place.
    func testHEIC10ScalesTheOverlapBackToTheFrameSize() throws {
        let w = 96, h = 70
        var rgb = [Float](repeating: 0, count: w * h * 3)
        for y in 0..<h { for x in 0..<w {
            let i = (y * w + x) * 3
            rgb[i] = Float(x) / Float(w) * 0.5; rgb[i + 1] = 0.18; rgb[i + 2] = Float(y) / Float(h) * 0.5
        } }
        let store = try AlignedFrameStore.inMemory(width: w, height: h, frames: [rgb, rgb])
        let result = StackCombiner.combine(store, configuration: StackCombineConfiguration(method: .mean))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("heic10-\(UUID().uuidString).heic")
        defer { try? FileManager.default.removeItem(at: url) }
        let size = try StackOutput.writeHEIC10(result, to: url, frameSize: (100, 75))
        XCTAssertEqual(size.width, 100)
        XCTAssertEqual(size.height, 75)
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(properties[kCGImagePropertyPixelWidth] as? Int, 100)
        XCTAssertEqual(properties[kCGImagePropertyPixelHeight] as? Int, 75)
        XCTAssertGreaterThan(properties[kCGImagePropertyDepth] as? Int ?? 8, 8)
        // No frame size: the overlap's own.
        let plain = try StackOutput.writeHEIC10(result, to: url)
        XCTAssertEqual(plain.width, w)
        XCTAssertEqual(plain.height, h)
    }

    func testExposureMatchFindsPerChannelGains() throws {
        let w = 160, h = 120
        let base = frames(width: w, height: h, count: 1, sigma: 0.002, seed: 4)[0]
        let darker = base.enumerated().map { i, v -> Float in v * [0.5, 0.6, 0.8][i % 3] }
        let store = try AlignedFrameStore.inMemory(width: w, height: h, frames: [base, darker])
        let matches = StackCombiner.exposureMatches(store)
        XCTAssertTrue(matches[0].isIdentity)
        XCTAssertEqual(matches[1].red, 2.0, accuracy: 0.03)
        XCTAssertEqual(matches[1].green, 1 / 0.6, accuracy: 0.03)
        XCTAssertEqual(matches[1].blue, 1.25, accuracy: 0.03)
    }

    func testNoiseModelHasAQuantisationFloor() {
        let model = StackNoiseModel(
            sigma: [[Float]](repeating: [Float](repeating: 1e-6, count: StackNoiseModel.binCount), count: 3),
            encodedStep: 1 / 255)
        // At linear 0.01 one 8-bit code is worth ~0.0006.
        XCTAssertGreaterThan(model.sigma(channel: 1, value: 0.01), 0.0004)
        let raw = StackNoiseModel(sigma: model.sigma, encodedStep: 0)
        XCTAssertLessThan(raw.sigma(channel: 1, value: 0.01), 1e-5)
    }

    // MARK: - The decode

    /// The brief's critical rule for the brightening sum: the raw decode is
    /// linear, through the origin, with nothing baked in. A DNG of known
    /// linear patches comes back proportional to them, and never negative.
    func testDecodeIsLinearThroughTheOrigin() throws {
        let w = 1536, h = 1024
        // Eight grey steps, darkest 1/512 of the brightest, in wide columns.
        let levels: [Double] = [0.0009765625, 0.001953125, 0.0078125, 0.03125, 0.0625, 0.125, 0.25, 0.5]
        var rgb = Data(count: w * h * 6)
        rgb.withUnsafeMutableBytes { raw in
            let out = raw.bindMemory(to: UInt16.self)
            for y in 0..<h {
                for x in 0..<w {
                    let value = UInt16((levels[x * levels.count / w] * 65535).rounded())
                    let i = (y * w + x) * 3
                    out[i] = value; out[i + 1] = value; out[i + 2] = value
                }
            }
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("linear-\(UUID().uuidString).dng")
        defer { try? FileManager.default.removeItem(at: url) }
        try DNGAuthor.writeLinearDNG(rgb16: rgb, width: w, height: h, headroomStops: 0, cameraColor: nil, gps: nil, exif: nil, preview: nil, to: url)
        let frame = try StackFrameDecoder(colorSpace: .linearSRGB).decode(url)
        XCTAssertTrue(frame.isRaw)
        var floats = [Float](repeating: 0, count: frame.rgba.count)
        frame.rgba.withUnsafeBufferPointer { source in
            floats.withUnsafeMutableBufferPointer { target in
                var a = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: source.baseAddress!), height: 1, width: vImagePixelCount(source.count), rowBytes: source.count * 2)
                var b = vImage_Buffer(data: target.baseAddress!, height: 1, width: vImagePixelCount(target.count), rowBytes: target.count * 4)
                vImageConvert_Planar16FtoPlanarF(&a, &b, vImage_Flags(kvImageNoFlags))
            }
        }
        func patch(_ index: Int) -> Double {
            let centre = (2 * index + 1) * frame.width / (2 * levels.count)
            var sum = 0.0, n = 0.0
            for y in (frame.height / 2 - 40)..<(frame.height / 2 + 40) {
                for x in (centre - 40)..<(centre + 40) {
                    let v = Double(floats[(y * frame.width + x) * 4 + 1])
                    XCTAssertGreaterThanOrEqual(v, 0, "negative light in the decode")
                    sum += v; n += 1
                }
            }
            return sum / n
        }
        // One gain for every step: value ÷ level is the same from the
        // brightest patch to one nine stops darker.
        let gain = patch(levels.count - 1) / levels[levels.count - 1]
        for (index, level) in levels.enumerated() {
            XCTAssertEqual(patch(index) / level / gain, 1, accuracy: 0.03, "level \(level)")
        }
    }

    /// A raw file's size comes from the converter, never from a header that
    /// may describe its embedded preview (iOS reads LetsLapse's own DNGs at
    /// their preview's size): what `pixelSize` says is what `decode` gives.
    func testRawSizeIsTheDecodesNotThePreviews() throws {
        let w = 1536, h = 1024
        let rgb = Data(repeating: 0x40, count: w * h * 6)
        let preview = DNGAuthor.Preview(width: 64, height: 48, rgb: Data(repeating: 128, count: 64 * 48 * 3))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("size-\(UUID().uuidString).dng")
        defer { try? FileManager.default.removeItem(at: url) }
        try DNGAuthor.writeLinearDNG(rgb16: rgb, width: w, height: h, headroomStops: 0, cameraColor: nil, gps: nil, exif: nil, preview: preview, to: url)
        let size = try XCTUnwrap(StackFrameDecoder.pixelSize(of: url))
        let frame = try StackFrameDecoder(colorSpace: .linearSRGB).decode(url)
        XCTAssertEqual(size.width, frame.width)
        XCTAssertEqual(size.height, frame.height)
        XCTAssertEqual(size.width, w)
    }

    /// Decoding many JPEGs keeps nothing: the footprint after the last is
    /// where it was after the first few.
    func testJPEGDecodeDoesNotRetainFrames() throws {
        let w = 2048, h = 1536
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("jpegs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var rgb = [Float](repeating: 0, count: w * h * 3)
        var rng = SplitMix64(seed: 2)
        for i in rgb.indices { rgb[i] = Float(rng.next() % 1000) / 1400 }
        let url = directory.appendingPathComponent("a.jpg")
        let image = try XCTUnwrap(StackOutput.preview(rgb: rgb, width: w, height: h, colorSpace: .linearSRGB))
        try StackOutput.writeJPEG(image, to: url)
        let decoder = StackFrameDecoder(colorSpace: .linearSRGB)
        var footprints: [Double] = []
        for _ in 0..<12 {
            try autoreleasepool { _ = try decoder.decode(url) }
            footprints.append(Double(StackMemoryMeter.footprint()) / 1e6)
        }
        // One frame's decoded pixels are 25 MB here; nine more frames that
        // each kept theirs would add 226 MB.
        XCTAssertLessThan(footprints[11] - footprints[2], 60, "footprints \(footprints.map { Int($0) })")
    }

    // MARK: - The burst's analysis in framing.json

    func testBurstReviewRoundTripsThroughFramingJSON() throws {
        let w = 640, h = 480
        let scene = StackScene(width: w, height: h, seed: 8)
        let truths: [StackTransform] = [
            .identity, StackTransform(dx: 3.1, dy: -2.2, degrees: 0.3), StackTransform(dx: -1.7, dy: 4.0, degrees: -0.2, scale: 1.002),
        ]
        let planes = truths.map { scene.plane(width: w, height: h, transform: $0) }
        var configuration = BurstAlignment.Configuration()
        configuration.referenceIndex = 0
        let names = ["frame-00001.jpg", "frame-00002.jpg", "frame-00003.jpg"]
        let result = BurstAlignment.align(planes: planes, names: names, fullWidth: w, fullHeight: h, configuration: configuration)
        // framing.json keeps dates to the second, as interval reviews always have.
        let review = FramingReview.make(burst: result, reviewedAt: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(review.version, 2)
        XCTAssertEqual(review.verdict, .recommended)
        let decoded = try FramingReview.decode(review.data())
        XCTAssertEqual(decoded, review)
        // Committing and withdrawing are the interval shoot's own.
        let committed = decoded.applyingPlan()
        XCTAssertTrue(committed.isStabilisationCurrent)
        // Back to an alignment, frame for frame, in the order asked for.
        let back = try XCTUnwrap(committed.burstAlignment(forNames: names))
        XCTAssertEqual(back.referenceName, result.referenceName)
        XCTAssertEqual(back.crop, result.crop)
        for (a, b) in zip(back.frames, result.frames) {
            XCTAssertEqual(a.transform, b.transform)
            XCTAssertEqual(a.kept, b.kept)
        }
        // A name the review never saw: no alignment, measure afresh.
        XCTAssertNil(committed.burstAlignment(forNames: names + ["frame-00099.jpg"]))
    }

    func testIntervalReviewWrittenBeforeBurstsStillReads() throws {
        // A version 1 review, as Review photos has always written it.
        let review = FramingReview.make(
            width: 4032, height: 3024, measurementScale: 0.5,
            offsets: (0..<5).map { FramingReview.Offset(name: "frame-\($0).dng", dx: Double($0), dy: 0, confidence: 0.9) })
        var json = try JSONSerialization.jsonObject(with: review.data()) as! [String: Any]
        json.removeValue(forKey: "burst")
        let decoded = try FramingReview.decode(JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(decoded.burst)
        XCTAssertNil(decoded.frames[0].transform)
        XCTAssertNil(decoded.burstAlignment(forNames: decoded.frames.map(\.name)))
    }

    // MARK: - Crowd removal windows

    func testCrowdWindowsStartTightAndWiden() {
        XCTAssertEqual(CrowdRemoval.window(total: 100, count: 10, span: 10, anchor: 0.5), Array(45...54))
        let wide = CrowdRemoval.window(total: 100, count: 10, span: 40, anchor: 0.5)
        XCTAssertEqual(wide.count, 10)
        XCTAssertEqual(wide.last! - wide.first!, 39)
        XCTAssertEqual(CrowdRemoval.window(total: 100, count: 10, span: 10, anchor: 0), Array(0...9))
        XCTAssertEqual(CrowdRemoval.window(total: 100, count: 10, span: 10, anchor: 1), Array(90...99))
        XCTAssertEqual(CrowdRemoval.window(total: 6, count: 10, span: 10, anchor: 0.5), Array(0...5))
    }
}
