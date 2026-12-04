import Foundation
import Accelerate
import CoreGraphics
import ImageIO
#if canImport(CoreImage)
import CoreImage
#endif

/// What a stack made from rendered (not raw) frames is written as.
public enum StackPictureFormat: String, Codable, Sendable {
    /// 16 bits, lossless — the command line's, for measuring.
    case png16
    /// 10 bits, HEIC — the app's: a twelfth of the size, room to grade.
    case heic10
}

/// Writing a stack's linear float picture out — as a gradeable file for the
/// project, or as a fixed rendering for looking at.
public enum StackOutput {

    /// Headroom kept above the reference's white, as the live blend keeps it
    /// (`BaselineExposure` declares it back).
    public static let headroomStops = 2

    // MARK: - DNG (raw sources)

    /// Writes a stack made from raw frames as a camera-native Bayer DNG —
    /// the live blend's format (`LiveBlendRawController.processWindow`):
    /// the reference frame's own colour matrices and as-shot neutral, the
    /// samples taken back to camera space, re-mosaiced RGGB and losslessly
    /// compressed, two stops of headroom, the reference's exposure and GPS.
    /// White balance stays a post decision.
    public static func writeDNG(_ result: StackResult, reference: URL, to url: URL) throws {
        precondition(result.colorSpace == .linearSRGB, "camera-native DNG wants linear sRGB samples")
        let width = result.width & ~1, height = result.height & ~1
        let data = try Data(contentsOf: reference)
        let model = try CameraColorTransform.model(from: DNGDocument.parseReference(data))
        let rows = model.transformRows.map { $0.map(Float.init) }
        let headroom = 1 / Float(1 << headroomStops)
        // Straight to the mosaic: one sample a site, so no whole-frame RGBA
        // stage (390 MB at 48 MP) to pick them out of.
        let pattern = [0, 1, 1, 2]
        var mosaic = [UInt16](repeating: 0, count: width * height)
        result.rgb.withUnsafeBufferPointer { src in
            mosaic.withUnsafeMutableBufferPointer { dst in
                let target = dst.baseAddress!
                DispatchQueue.concurrentPerform(iterations: height) { y in
                    let patternRow = (y & 1) << 1
                    for x in 0..<width {
                        let s = (y * result.width + x) * 3
                        let row = rows[pattern[patternRow + (x & 1)]]
                        let v = row[0] * (src[s] * headroom) + row[1] * (src[s + 1] * headroom) + row[2] * (src[s + 2] * headroom)
                        target[y * width + x] = UInt16(min(max(v, 0), 1) * 65535 + 0.5)
                    }
                }
            }
        }
        let properties = sourceProperties(reference)
        let exposure = properties.flatMap { DNGAuthor.DNGExposure(photoMetadata: $0 as [String: Any]) }
        let exif = exposure.flatMap { $0.isEmpty ? nil : DNGAuthor.exifTags($0) }
        try DNGAuthor.writeCompressedBayerDNG(
            mosaic: mosaic, width: width, height: height, cfaPattern: [0, 1, 1, 2],
            cameraColor: model.tags, headroomStops: headroomStops,
            gps: gpsTags(from: properties), exif: exif,
            preview: dngPreview(result), to: url)
    }

    static func sourceProperties(_ url: URL) -> [String: Any]? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else { return nil }
        return properties
    }

    static func gpsTags(from properties: [String: Any]?) -> [DNGTagValue]? {
        guard let gps = properties?[kCGImagePropertyGPSDictionary as String] as? [String: Any],
              var latitude = gps[kCGImagePropertyGPSLatitude as String] as? Double,
              var longitude = gps[kCGImagePropertyGPSLongitude as String] as? Double else { return nil }
        if (gps[kCGImagePropertyGPSLatitudeRef as String] as? String) == "S" { latitude = -latitude }
        if (gps[kCGImagePropertyGPSLongitudeRef as String] as? String) == "W" { longitude = -longitude }
        let altitude = gps[kCGImagePropertyGPSAltitude as String] as? Double ?? 0
        return DNGAuthor.gpsTags(latitude: latitude, longitude: longitude, altitude: altitude, timestamp: Date())
    }

    static func dngPreview(_ result: StackResult) -> DNGAuthor.Preview? {
        guard let image = preview(result, maxSide: 1024) else { return nil }
        let width = image.width, height = image.height
        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &rgba, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        var rgb = Data(count: width * height * 3)
        rgb.withUnsafeMutableBytes { out in
            let o = out.bindMemory(to: UInt8.self)
            for i in 0..<(width * height) {
                o[i * 3] = rgba[i * 4]; o[i * 3 + 1] = rgba[i * 4 + 1]; o[i * 3 + 2] = rgba[i * 4 + 2]
            }
        }
        return DNGAuthor.Preview(width: width, height: height, rgb: rgb)
    }

    // MARK: - One door for a stack's file

    /// Writes `result` beside `output` (no extension): a camera-native DNG
    /// from raw frames, else `format` — and returns the file and the size
    /// written. `frameSize` scales a rendered picture back up to the frames'
    /// own size (`writeHEIC10`); a DNG keeps the overlap's size.
    public static func write(
        _ result: StackResult, reference: URL, isRaw: Bool, to output: URL,
        format: StackPictureFormat, frameSize: (width: Int, height: Int)? = nil
    ) throws -> (url: URL, width: Int, height: Int) {
        if isRaw {
            let url = output.appendingPathExtension("dng")
            try writeDNG(result, reference: reference, to: url)
            return (url, result.width, result.height)
        }
        switch format {
        case .png16:
            let url = output.appendingPathExtension("png")
            try writePNG16(result, to: url, metadataFrom: reference)
            return (url, result.width, result.height)
        case .heic10:
            let url = output.appendingPathExtension("heic")
            let size = try writeHEIC10(result, to: url, frameSize: frameSize, metadataFrom: reference)
            return (url, size.width, size.height)
        }
    }

    // MARK: - 10-bit HEIC (rendered sources, in the app)

    /// Display-encoded like `writePNG16`, at 10 bits: a twelfth of the PNG's
    /// size (4 MB against 55 MB for a 12 MP stack, 2026-12-04) with room to
    /// grade. With `frameSize`, the lined-up overlap is scaled back up to the
    /// frames' own size — uniformly, trimmed evenly on the axis that
    /// overshoots — the interval rule, so a crop, mask or text placed on the
    /// photo keeps its place. Returns the size written.
    @discardableResult
    public static func writeHEIC10(
        _ result: StackResult, to url: URL, frameSize: (width: Int, height: Int)? = nil,
        quality: Double = 0.9, metadataFrom source: URL? = nil
    ) throws -> (width: Int, height: Int) {
        guard let cg = cgImage16(result) else {
            throw LapseError.imageEncodeFailed("could not build the 16-bit stack image")
        }
        var image = CIImage(cgImage: cg)
        var size = (width: result.width, height: result.height)
        if let target = frameSize, target.width > 0, target.height > 0,
           target.width != result.width || target.height != result.height {
            let scale = max(Double(target.width) / Double(result.width), Double(target.height) / Double(result.height))
            let scaled = image.clampedToExtent()
                .applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: scale, kCIInputAspectRatioKey: 1.0])
            let x = ((Double(result.width) * scale - Double(target.width)) / 2).rounded(.down)
            let y = ((Double(result.height) * scale - Double(target.height)) / 2).rounded(.down)
            image = scaled
                .cropped(to: CGRect(x: x, y: y, width: Double(target.width), height: Double(target.height)))
                .transformed(by: CGAffineTransform(translationX: -x, y: -y))
            size = target
        }
        if let metadata = source.flatMap(ImageExporter.carryoverMetadata(from:)) {
            image = image.settingProperties(Dictionary(uniqueKeysWithValues: metadata.map { ($0.key as String, $0.value) }))
        }
        let space = cg.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CIContext(options: [.workingFormat: CIFormat.RGBAh, .cacheIntermediates: false])
        let data = try context.heif10Representation(
            of: image, colorSpace: space,
            options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): quality])
        try data.write(to: url, options: .atomic)
        return size
    }

    // MARK: - 16-bit PNG (rendered sources)

    /// Writes the stack display-encoded (the sRGB transfer curve, which
    /// Display P3 shares) at 16 bits — eight would quantise away the noise
    /// the stack removed. Carries the reference's EXIF/GPS.
    public static func writePNG16(_ result: StackResult, to url: URL, metadataFrom source: URL? = nil) throws {
        guard let image = cgImage16(result) else {
            throw LapseError.imageEncodeFailed("could not build the 16-bit stack image")
        }
        try ImageExporter.write(
            image, to: url, format: .png,
            metadata: source.flatMap { ImageExporter.carryoverMetadata(from: $0) })
    }

    static func cgImage16(_ result: StackResult) -> CGImage? {
        // Encoded in the buffer the image is made from — no second copy.
        var encoded = Data(count: result.width * result.height * 3 * 2)
        result.rgb.withUnsafeBufferPointer { src in
            encoded.withUnsafeMutableBytes { raw in
                let dst = raw.bindMemory(to: UInt16.self).baseAddress!
                DispatchQueue.concurrentPerform(iterations: result.height) { y in
                    let base = y * result.width * 3
                    for i in base..<(base + result.width * 3) {
                        dst[i] = UInt16(srgbEncode(src[i]) * 65535 + 0.5)
                    }
                }
            }
        }
        let space = result.colorSpace == .linearDisplayP3
            ? CGColorSpace(name: CGColorSpace.displayP3)! : CGColorSpace(name: CGColorSpace.sRGB)!
        guard let provider = CGDataProvider(data: encoded as CFData) else { return nil }
        return CGImage(
            width: result.width, height: result.height, bitsPerComponent: 16, bitsPerPixel: 48,
            bytesPerRow: result.width * 6, space: space,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue | CGBitmapInfo.byteOrder16Little.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    // MARK: - Fixed rendering

    /// The sRGB transfer curve, clipped to 0…1.
    @inline(__always)
    public static func srgbEncode(_ linear: Float) -> Float {
        let v = min(max(linear, 0), 1)
        return v <= 0.0031308 ? 12.92 * v : 1.055 * powf(v, 1 / 2.4) - 0.055
    }

    /// One fixed rendering — linear × `exposure`, the sRGB curve, clipped —
    /// at most `maxSide` on the long edge (box-downsampled). The same call
    /// renders every count of the brightening experiment, so differences
    /// between them are the frames', not the rendering's.
    public static func preview(_ result: StackResult, exposure: Float = 1, maxSide: Int? = nil) -> CGImage? {
        preview(rgb: result.rgb, width: result.width, height: result.height, colorSpace: result.colorSpace, exposure: exposure, maxSide: maxSide)
    }

    public static func preview(
        rgb: [Float], width: Int, height: Int, colorSpace: StackColorSpace,
        exposure: Float = 1, maxSide: Int? = nil, region: CGRect? = nil
    ) -> CGImage? {
        let area = region.map { $0.integral.intersection(CGRect(x: 0, y: 0, width: width, height: height)) }
            ?? CGRect(x: 0, y: 0, width: width, height: height)
        let ax = Int(area.minX), ay = Int(area.minY), aw = Int(area.width), ah = Int(area.height)
        guard aw > 0, ah > 0 else { return nil }
        let factor = maxSide.map { max(1, Int(ceil(Double(max(aw, ah)) / Double($0)))) } ?? 1
        let ow = aw / factor, oh = ah / factor
        guard ow > 0, oh > 0 else { return nil }
        var bytes = [UInt8](repeating: 255, count: ow * oh * 4)
        rgb.withUnsafeBufferPointer { src in
            bytes.withUnsafeMutableBufferPointer { dst in
                DispatchQueue.concurrentPerform(iterations: oh) { y in
                    for x in 0..<ow {
                        var sum = SIMD3<Float>(0, 0, 0)
                        for dy in 0..<factor {
                            let row = (ay + y * factor + dy) * width
                            for dx in 0..<factor {
                                let s = (row + ax + x * factor + dx) * 3
                                sum += SIMD3(src[s], src[s + 1], src[s + 2])
                            }
                        }
                        let mean = sum / Float(factor * factor) * exposure
                        let d = (y * ow + x) * 4
                        dst[d] = UInt8(srgbEncode(mean[0]) * 255 + 0.5)
                        dst[d + 1] = UInt8(srgbEncode(mean[1]) * 255 + 0.5)
                        dst[d + 2] = UInt8(srgbEncode(mean[2]) * 255 + 0.5)
                    }
                }
            }
        }
        let space = colorSpace == .linearDisplayP3
            ? CGColorSpace(name: CGColorSpace.displayP3)! : CGColorSpace(name: CGColorSpace.sRGB)!
        let data = bytes.withUnsafeBytes { Data($0) } as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(
            width: ow, height: oh, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: ow * 4,
            space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    /// Two renderings side by side with a 4 px gutter — reference frame vs
    /// stack at 100 % on the same region, for judging noise and ghosts.
    public static func sideBySide(_ left: CGImage, _ right: CGImage) -> CGImage? {
        let gutter = 4
        let width = left.width + gutter + right.width
        let height = max(left.height, right.height)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: left.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(left, in: CGRect(x: 0, y: height - left.height, width: left.width, height: left.height))
        context.draw(right, in: CGRect(x: left.width + gutter, y: height - right.height, width: right.width, height: right.height))
        return context.makeImage()
    }

    /// The agreement map as a picture: the stack's preview, greyed, with
    /// contested pixels (fewer frames agreeing than `contested`) in red —
    /// where a lingering subject or moving light may remain.
    public static func agreementOverlay(_ result: StackResult, contested: Double, maxSide: Int = 1600) -> CGImage? {
        guard let agreement = result.agreement else { return nil }
        let factor = max(1, Int(ceil(Double(max(result.width, result.height)) / Double(maxSide))))
        let ow = result.width / factor, oh = result.height / factor
        let threshold = UInt8(min(255, contested * 255))
        let (wr, wg, wb) = result.colorSpace.lumaWeights
        var bytes = [UInt8](repeating: 255, count: ow * oh * 4)
        for y in 0..<oh {
            for x in 0..<ow {
                let sx = x * factor, sy = y * factor
                let s = (sy * result.width + sx) * 3
                let luma = wr * result.rgb[s] + wg * result.rgb[s + 1] + wb * result.rgb[s + 2]
                let grey = UInt8(srgbEncode(luma) * 200 + 0.5)
                var worst: UInt8 = 255
                for dy in 0..<factor {
                    for dx in 0..<factor {
                        worst = min(worst, agreement[(sy + dy) * result.width + sx + dx])
                    }
                }
                let d = (y * ow + x) * 4
                if worst < threshold {
                    bytes[d] = 255; bytes[d + 1] = UInt8(grey / 3); bytes[d + 2] = UInt8(grey / 3)
                } else {
                    bytes[d] = grey; bytes[d + 1] = grey; bytes[d + 2] = grey
                }
            }
        }
        let data = bytes.withUnsafeBytes { Data($0) } as CFData
        guard let provider = CGDataProvider(data: data) else { return nil }
        return CGImage(
            width: ow, height: oh, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: ow * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    public static func writeJPEG(_ image: CGImage, to url: URL, quality: Double = 0.92) throws {
        try ImageExporter.write(image, to: url, format: .jpeg, quality: quality)
    }

    public static func writePNG(_ image: CGImage, to url: URL) throws {
        try ImageExporter.write(image, to: url, format: .png)
    }
}
