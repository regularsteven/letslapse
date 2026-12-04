import Foundation
import Accelerate
import CoreGraphics
import ImageIO
#if canImport(CoreImage)
import CoreImage
#endif

/// The colour space a stack's numbers live in. Both are linear light with
/// headroom above 1.0 and room below 0 for out-of-gamut colour.
public enum StackColorSpace: String, Codable, Sendable {
    /// Raw sources: the camera-native DNG writer (`CameraColorTransform`)
    /// takes linear sRGB/Rec.709 primaries, as the live blend does.
    case linearSRGB
    /// Rendered sources (JPEG, HEIC): iPhone stills are Display P3, and a
    /// stack in sRGB would clip their gamut.
    case linearDisplayP3

    public var cgColorSpace: CGColorSpace {
        switch self {
        case .linearSRGB: return CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        case .linearDisplayP3: return CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
        }
    }

    /// Relative luminance weights for these primaries.
    public var lumaWeights: (r: Float, g: Float, b: Float) {
        switch self {
        case .linearSRGB: return (0.2126, 0.7152, 0.0722)
        case .linearDisplayP3: return (0.2290, 0.6917, 0.0793)
        }
    }

    /// Raw frames stack in linear sRGB; rendered ones in their own family —
    /// an sRGB JPEG (the flat profile writes sRGB) stays sRGB, anything
    /// wider stacks in P3.
    public static func forSources(_ urls: [URL]) -> StackColorSpace {
        if urls.allSatisfy(ImportedStills.isRaw) { return .linearSRGB }
        guard let first = urls.first,
              let source = CGImageSourceCreateWithURL(first as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let profile = properties[kCGImagePropertyProfileName] as? String else { return .linearDisplayP3 }
        return profile.localizedCaseInsensitiveContains("sRGB") ? .linearSRGB : .linearDisplayP3
    }
}

#if canImport(CoreImage)
/// Decodes a still to linear float with **nothing baked in**: for raw files
/// `CIRAWFilter` with boost, contrast, local tone mapping, sharpening,
/// detail, moiré and noise reduction all at zero, gamut mapping off and the
/// extended range kept (EDR 2, as `LinearFrameDecoder` measured is needed to
/// keep the highlight headroom); for rendered files, ImageIO's pixels
/// linearised by Core Image's colour management. The stack does the
/// denoising; the grade does the look.
public final class StackFrameDecoder {
    public struct Frame {
        public var width: Int
        public var height: Int
        /// Interleaved RGBA, half float, linear, `colorSpace` — the format
        /// the store keeps, so decoding to Float32 first only cost memory
        /// (16 bytes a pixel: 780 MB for one 48 MP frame).
        public var rgba: [UInt16]
        public var isRaw: Bool
    }

    public let colorSpace: StackColorSpace
    private let context: CIContext

    public init(colorSpace: StackColorSpace) {
        self.colorSpace = colorSpace
        context = CIContext(options: [
            .workingColorSpace: colorSpace.cgColorSpace,
            // Full float inside the graph: a half-float working format moved
            // raw highlights by up to 0.05 on an iPhone DNG.
            .workingFormat: CIFormat.RGBAf,
            .cacheIntermediates: false,
        ])
    }

    /// A still's size as this decoder will hand it back, without decoding:
    /// for a raw file the converter's own output extent, never the file's
    /// header. On iOS, ImageIO reports a DNG at its embedded preview's size —
    /// 512×384 for LetsLapse's own interval DNGs, 1004×752 for a stacked one
    /// (the Mac reads both at full size). Alignment sized from the header
    /// measured 33 MP frames at full size on the 18 Pro and peaked at 6.3 GB
    /// (2026-12-04).
    public static func pixelSize(of url: URL) -> (width: Int, height: Int)? {
        if ImportedStills.isRaw(url), let raw = LossyLinearDNG.rawFilter(for: url), let extent = raw.outputImage?.extent,
           extent.width >= 1, extent.height >= 1 {
            return (Int(extent.width.rounded()), Int(extent.height.rounded()))
        }
        return FramingMeasurement.fullSize(of: url).map { ($0.width, $0.height) }
    }

    /// The decoded image as a Core Image graph, origin at zero.
    public func image(_ url: URL, scale: Double = 1) throws -> (image: CIImage, isRaw: Bool) {
        if ImportedStills.isRaw(url), let raw = LossyLinearDNG.rawFilter(for: url) {
            Self.neutralise(raw)
            raw.scaleFactor = Float(scale)
            guard let image = raw.outputImage else { throw LapseError.imageLoadFailed(url) }
            return (image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY)), true)
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw LapseError.imageLoadFailed(url)
        }
        // The whole image, not ImageIO's thumbnail call: a thumbnail of a
        // plain JPEG (every LetsLapse capture; a Camera-app photo is not one)
        // rendered to a bitmap through Core Image keeps its decoded pixels —
        // 8 bytes a pixel, every frame, whatever the caching options or
        // context. Ten 48 MP frames reached 5 GB (2026-11-24). A half-size
        // read subsamples in the JPEG decoder itself.
        var options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        var reduced = 1.0
        if scale <= 0.5 {
            let factor = scale <= 0.125 ? 8 : scale <= 0.25 ? 4 : 2
            options[kCGImageSourceSubsampleFactor] = factor
            reduced = 1 / Double(factor)
        }
        guard let pixels = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary) else {
            throw LapseError.imageLoadFailed(url)
        }
        // A format that ignores the subsample hands back the full size.
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let full = properties[kCGImagePropertyPixelWidth] as? Int, full > 0 {
            reduced = Double(pixels.width) / Double(full)
        }
        var image = CIImage(cgImage: pixels).oriented(OrientedDecode.orientation(of: source, url: url))
        if abs(scale / reduced - 1) > 0.01 {
            let rest = scale / reduced
            image = image.transformed(by: CGAffineTransform(scaleX: rest, y: rest), highQualityDownsample: true)
        }
        return (image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY)), false)
    }

    /// Every look control the converter has, at its "do nothing" setting.
    public static func neutralise(_ raw: CIRAWFilter) {
        raw.boostAmount = 0
        raw.boostShadowAmount = 0
        raw.contrastAmount = 0
        raw.detailAmount = 0
        raw.localToneMapAmount = 0
        raw.luminanceNoiseReductionAmount = 0
        raw.colorNoiseReductionAmount = 0
        raw.sharpnessAmount = 0
        raw.moireReductionAmount = 0
        // An offset subtracted from the shadows: 5 by default on iPhone DNGs,
        // 3 on a Sony's. Left on, 11 % of an iPhone frame decoded to negative
        // light — not linear, and it darkened every stacked DNG's shadows
        // (found 2026-11-24, pinned by `testDecodeIsLinearThroughTheOrigin`).
        raw.shadowBias = 0
        raw.extendedDynamicRangeAmount = 2
        raw.isGamutMappingEnabled = false
    }

    public func decode(_ url: URL, scale: Double = 1) throws -> Frame {
        let (image, isRaw) = try self.image(url, scale: scale)
        let extent = image.extent.integral
        let width = Int(extent.width), height = Int(extent.height)
        guard width >= 4, height >= 4 else { throw LapseError.imageLoadFailed(url) }
        var rgba = [UInt16](repeating: 0, count: width * height * 4)
        rgba.withUnsafeMutableBytes { buffer in
            context.render(
                image, toBitmap: buffer.baseAddress!, rowBytes: width * 8,
                bounds: extent, format: .RGBAh, colorSpace: colorSpace.cgColorSpace)
        }
        // The pixels are out; what Core Image kept to make them goes now, not
        // when the next frame's decode needs the room.
        context.clearCaches()
        return Frame(width: width, height: height, rgba: rgba, isRaw: isRaw)
    }
}
#endif

/// The aligned, cropped frames of one stack, decoded once and kept on disk
/// as half-float RGB — read back in row bands by the combiners, so a burst
/// of 48 MP frames never has to sit in memory together. Every frame is
/// warped into the reference's geometry (bicubic, Catmull–Rom: one resample,
/// none at all for the reference itself) and cut to the alignment's crop,
/// so pixel (x, y) is the same point of the scene in every frame.
public final class AlignedFrameStore {
    public struct Entry: Sendable {
        public var name: String
        public var url: URL
        /// Index into the alignment's frames.
        public var alignmentIndex: Int
        public var transform: StackTransform
        /// The alignment's static regions in this store's pixels (crop and
        /// decode scale applied, clipped). Empty: sample everywhere.
        public var staticRegions: [CGRect] = []
    }

    public let width: Int
    public let height: Int
    public let colorSpace: StackColorSpace
    public let isRaw: Bool
    /// The frames in the order they were given (kept ones only).
    public let entries: [Entry]
    /// Which entry is the reference.
    public let referenceSlot: Int
    /// The scale the frames were decoded at (1 = full size).
    public let scale: Double
    public let decodeSeconds: Double
    private let directory: URL
    private let files: [Data]

    public var count: Int { entries.count }

    private init(
        width: Int, height: Int, colorSpace: StackColorSpace, isRaw: Bool, entries: [Entry],
        referenceSlot: Int, scale: Double, decodeSeconds: Double, directory: URL, files: [Data]
    ) {
        self.width = width
        self.height = height
        self.colorSpace = colorSpace
        self.isRaw = isRaw
        self.entries = entries
        self.referenceSlot = referenceSlot
        self.scale = scale
        self.decodeSeconds = decodeSeconds
        self.directory = directory
        self.files = files
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    #if canImport(CoreImage)
    /// Decodes and warps the kept frames of `alignment` (whose frames are
    /// `urls`, in the same order). `slots`, when given, limits the store to
    /// those alignment indices (the reference is always included).
    public static func build(
        urls: [URL],
        alignment: BurstAlignment.Result,
        scale: Double = 1,
        colorSpace: StackColorSpace? = nil,
        only slots: [Int]? = nil,
        scratch: URL = FileManager.default.temporaryDirectory,
        progress: (@Sendable (Double) -> Void)? = nil,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) throws -> AlignedFrameStore {
        precondition(urls.count == alignment.frames.count, "alignment has \(alignment.frames.count) frames, given \(urls.count)")
        let space = colorSpace ?? .forSources(urls)
        let decoder = StackFrameDecoder(colorSpace: space)
        let wanted = Set(slots ?? Array(alignment.frames.indices)).union([alignment.referenceIndex])
        let chosen = alignment.frames.filter { $0.kept && wanted.contains($0.index) }
        guard !chosen.isEmpty else { throw LapseError.noInputFrames }
        let directory = scratch.appendingPathComponent("LetsLapse-stack-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let start = Date()
        var entries: [Entry] = []
        var files: [Data] = []
        var size: (w: Int, h: Int)?
        var crop = alignment.crop
        var raw = false
        do {
            for (position, frame) in chosen.enumerated() {
                if isCancelled?() == true { throw CancellationError() }
                let url = urls[frame.index]
                let fileURL = directory.appendingPathComponent(String(format: "frame-%03d.f16", position))
                let made: (w: Int, h: Int, raw: Bool)? = try autoreleasepool {
                    let decoded = try decoder.decode(url, scale: scale)
                    let factor = Double(decoded.width) / Double(alignment.width)
                    if size == nil {
                        size = (decoded.width, decoded.height)
                        crop = alignment.crop.scaled(by: factor)
                    }
                    guard decoded.width == size!.w, decoded.height == size!.h else { return nil }
                    try warp(decoded, transform: frame.transform.scaled(by: factor), crop: crop, to: fileURL)
                    return (decoded.width, decoded.height, decoded.isRaw)
                }
                guard let made else { continue }
                raw = made.raw
                files.append(try Data(contentsOf: fileURL, options: .alwaysMapped))
                let factor = Double(made.w) / Double(alignment.width)
                let bounds = CGRect(x: 0, y: 0, width: crop.width, height: crop.height)
                let regions = frame.staticRegions.map { region -> CGRect in
                    CGRect(x: Double(region.x) * factor - Double(crop.x), y: Double(region.y) * factor - Double(crop.y),
                           width: Double(region.width) * factor, height: Double(region.height) * factor)
                        .integral.intersection(bounds)
                }.filter { !$0.isNull && $0.width >= 4 && $0.height >= 4 }
                entries.append(Entry(
                    name: url.lastPathComponent, url: url, alignmentIndex: frame.index,
                    transform: frame.transform, staticRegions: regions))
                progress?(Double(position + 1) / Double(chosen.count))
            }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        guard let referenceSlot = entries.firstIndex(where: { $0.alignmentIndex == alignment.referenceIndex }) else {
            try? FileManager.default.removeItem(at: directory)
            throw LapseError.noInputFrames
        }
        return AlignedFrameStore(
            width: crop.width, height: crop.height, colorSpace: space, isRaw: raw, entries: entries,
            referenceSlot: referenceSlot, scale: scale, decodeSeconds: Date().timeIntervalSince(start),
            directory: directory, files: files)
    }
    #endif

    /// A store over frames already in memory — interleaved RGB Float32,
    /// already aligned and cropped (tests, and callers that synthesise).
    public static func inMemory(
        width: Int, height: Int, frames: [[Float]], referenceSlot: Int = 0,
        colorSpace: StackColorSpace = .linearSRGB, isRaw: Bool = false
    ) throws -> AlignedFrameStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("LetsLapse-stack-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var files: [Data] = []
        var entries: [Entry] = []
        for (index, frame) in frames.enumerated() {
            precondition(frame.count == width * height * 3)
            var half = [UInt16](repeating: 0, count: frame.count)
            floatToHalf(frame, &half)
            let url = directory.appendingPathComponent(String(format: "frame-%03d.f16", index))
            try half.withUnsafeBytes { try Data($0).write(to: url) }
            files.append(try Data(contentsOf: url, options: .alwaysMapped))
            entries.append(Entry(name: "frame-\(index)", url: url, alignmentIndex: index, transform: .identity))
        }
        return AlignedFrameStore(
            width: width, height: height, colorSpace: colorSpace, isRaw: isRaw, entries: entries,
            referenceSlot: referenceSlot, scale: 1, decodeSeconds: 0, directory: directory, files: files)
    }

    /// Rows `[y0, y0 + rows)` of frame `slot` as interleaved RGB Float32.
    /// Thread-safe.
    public func readRows(slot: Int, y0: Int, rows: Int, into destination: UnsafeMutablePointer<Float>) {
        let count = rows * width * 3
        let offset = y0 * width * 3 * 2
        files[slot].withUnsafeBytes { raw in
            var source = vImage_Buffer(
                data: UnsafeMutableRawPointer(mutating: raw.baseAddress! + offset),
                height: 1, width: vImagePixelCount(count), rowBytes: count * 2)
            var target = vImage_Buffer(
                data: destination, height: 1, width: vImagePixelCount(count), rowBytes: count * 4)
            vImageConvert_Planar16FtoPlanarF(&source, &target, vImage_Flags(kvImageNoFlags))
        }
    }

    /// Whether pixel (x, y) of `slot` lies where the alignment saw the static
    /// scene — true everywhere when it recorded nothing.
    public func isStatic(slot: Int, x: Int, y: Int) -> Bool {
        let regions = entries[slot].staticRegions
        guard !regions.isEmpty else { return true }
        let point = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
        return regions.contains { $0.contains(point) }
    }

    /// One whole frame as interleaved RGB Float32.
    public func frame(_ slot: Int) -> [Float] {
        var out = [Float](repeating: 0, count: width * height * 3)
        out.withUnsafeMutableBufferPointer { readRows(slot: slot, y0: 0, rows: height, into: $0.baseAddress!) }
        return out
    }

    static func floatToHalf(_ source: [Float], _ destination: inout [UInt16]) {
        source.withUnsafeBufferPointer { s in
            destination.withUnsafeMutableBufferPointer { d in
                var input = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: s.baseAddress!), height: 1,
                    width: vImagePixelCount(s.count), rowBytes: s.count * 4)
                var output = vImage_Buffer(
                    data: d.baseAddress!, height: 1, width: vImagePixelCount(d.count), rowBytes: d.count * 2)
                vImageConvert_PlanarFtoPlanar16F(&input, &output, vImage_Flags(kvImageNoFlags))
            }
        }
    }

    // MARK: - Warp

    #if canImport(CoreImage)
    /// Resamples `frame` into the reference's geometry, cut to `crop`, as
    /// half-float RGB written straight to `url`. Output pixel centre p
    /// (reference coordinates) reads the frame at `transform.framePoint(p)`,
    /// Catmull–Rom over 4×4.
    static func warp(_ frame: StackFrameDecoder.Frame, transform: StackTransform, crop: BurstAlignment.Crop, to url: URL) throws {
        try frame.rgba.withUnsafeBufferPointer {
            try warp(half: $0.baseAddress!, width: frame.width, height: frame.height, transform: transform, crop: crop, to: url)
        }
    }
    #endif

    /// Rows per band and columns per tile. A tile reads only the source box
    /// it maps to, so a band costs a few MB whatever the frame's size or turn.
    private static let warpBand = 64
    private static let warpTile = 1024

    static func warp(
        half source: UnsafePointer<UInt16>, width: Int, height: Int, transform: StackTransform,
        crop: BurstAlignment.Crop, to url: URL
    ) throws {
        let outWidth = crop.width
        let rowBytes = outWidth * 3 * 2
        let h = transform.matrix(width: Double(width), height: Double(height))
        let identity = transform == .identity
        let file = open(url.path, O_RDWR | O_CREAT | O_TRUNC, 0o600)
        guard file >= 0 else { throw LapseError.writerFailed("couldn't open the stack's scratch file (errno \(errno))") }
        defer { close(file) }
        guard ftruncate(file, off_t(rowBytes * crop.height)) == 0 else {
            throw LapseError.writerFailed("no room for the stack's scratch file (errno \(errno))")
        }
        final class Failure: @unchecked Sendable {
            let lock = NSLock()
            var code: Int32 = 0
        }
        let failure = Failure()
        let bands = (crop.height + warpBand - 1) / warpBand
        DispatchQueue.concurrentPerform(iterations: bands) { band in
            let y0 = band * warpBand
            let y1 = min(crop.height, y0 + warpBand)
            var halfRows = [UInt16](repeating: 0, count: (y1 - y0) * outWidth * 3)
            if identity {
                for y in y0..<y1 {
                    let sourceRow = source + (crop.y + y) * width * 4
                    for x in 0..<outWidth {
                        let d = ((y - y0) * outWidth + x) * 3, q = (crop.x + x) * 4
                        halfRows[d] = sourceRow[q]; halfRows[d + 1] = sourceRow[q + 1]; halfRows[d + 2] = sourceRow[q + 2]
                    }
                }
            } else {
                var rows = [Float](repeating: 0, count: (y1 - y0) * outWidth * 3)
                var box: [Float] = []
                for tileX in stride(from: 0, to: outWidth, by: warpTile) {
                    let tileEnd = min(outWidth, tileX + warpTile)
                    func map(_ x: Int, _ y: Int) -> (x: Double, y: Double) {
                        let px = Double(crop.x + x) + 0.5, py = Double(crop.y + y) + 0.5
                        let w = h[6] * px + h[7] * py + h[8]
                        return ((h[0] * px + h[1] * py + h[2]) / w - 0.5, (h[3] * px + h[4] * py + h[5]) / w - 0.5)
                    }
                    // A projective map takes lines to lines: the tile's
                    // corners bound where it reads.
                    let corners = [map(tileX, y0), map(tileEnd - 1, y0), map(tileX, y1 - 1), map(tileEnd - 1, y1 - 1)]
                    func clampX(_ v: Int) -> Int { min(max(v, 0), width - 1) }
                    func clampY(_ v: Int) -> Int { min(max(v, 0), height - 1) }
                    let bx0 = clampX(Int(corners.map(\.x).min()!.rounded(.down)) - 2)
                    let bx1 = clampX(Int(corners.map(\.x).max()!.rounded(.up)) + 3)
                    let by0 = clampY(Int(corners.map(\.y).min()!.rounded(.down)) - 2)
                    let by1 = clampY(Int(corners.map(\.y).max()!.rounded(.up)) + 3)
                    let boxWidth = bx1 - bx0 + 1, boxHeight = by1 - by0 + 1
                    let boxCount = boxWidth * boxHeight * 4
                    if box.count < boxCount { box = [Float](repeating: 0, count: boxCount) }
                    box.withUnsafeMutableBufferPointer { target in
                        var input = vImage_Buffer(
                            data: UnsafeMutableRawPointer(mutating: source + (by0 * width + bx0) * 4),
                            height: vImagePixelCount(boxHeight), width: vImagePixelCount(boxWidth * 4), rowBytes: width * 8)
                        var output = vImage_Buffer(
                            data: target.baseAddress!, height: vImagePixelCount(boxHeight),
                            width: vImagePixelCount(boxWidth * 4), rowBytes: boxWidth * 16)
                        vImageConvert_Planar16FtoPlanarF(&input, &output, vImage_Flags(kvImageDoNotTile))
                    }
                    box.withUnsafeBufferPointer { src in
                        rows.withUnsafeMutableBufferPointer { dst in
                            for y in y0..<y1 {
                                for x in tileX..<tileEnd {
                                    let (qx, qy) = map(x, y)
                                    let ix = Int(qx.rounded(.down)), iy = Int(qy.rounded(.down))
                                    let wx = catmullRom(Float(qx - Double(ix))), wy = catmullRom(Float(qy - Double(iy)))
                                    var value = SIMD3<Float>(repeating: 0)
                                    for j in 0..<4 {
                                        let sy = min(max(clampY(iy - 1 + j), by0), by1) - by0
                                        var line = SIMD3<Float>(repeating: 0)
                                        for i in 0..<4 {
                                            let sx = min(max(clampX(ix - 1 + i), bx0), bx1) - bx0
                                            let q = (sy * boxWidth + sx) * 4
                                            line += wx[i] * SIMD3(src[q], src[q + 1], src[q + 2])
                                        }
                                        value += wy[j] * line
                                    }
                                    let d = ((y - y0) * outWidth + x) * 3
                                    dst[d] = value[0]; dst[d + 1] = value[1]; dst[d + 2] = value[2]
                                }
                            }
                        }
                    }
                }
                floatToHalf(rows, &halfRows)
            }
            let written = halfRows.withUnsafeBytes { pwrite(file, $0.baseAddress!, $0.count, off_t(y0 * rowBytes)) }
            if written != halfRows.count * 2 {
                failure.lock.lock(); failure.code = errno == 0 ? EIO : errno; failure.lock.unlock()
            }
        }
        if failure.code != 0 {
            throw LapseError.writerFailed("couldn't write the stack's scratch file (errno \(failure.code))")
        }
    }

    @inline(__always)
    static func catmullRom(_ t: Float) -> SIMD4<Float> {
        let t2 = t * t, t3 = t2 * t
        return SIMD4(
            -0.5 * t3 + t2 - 0.5 * t,
            1.5 * t3 - 2.5 * t2 + 1,
            -1.5 * t3 + 2 * t2 + 0.5 * t,
            0.5 * t3 - 0.5 * t2)
    }
}
