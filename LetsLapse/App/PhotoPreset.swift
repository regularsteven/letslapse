import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import LetsLapseKit
import Metal
import UniformTypeIdentifiers

/// Non-destructive colour grades for any capture — Photo, Interval or Video.
/// Each preset is a short chain of Core Image parametric filters — no LUT/.cube
/// files — so a grade is just math applied to the decoded pixels. The original
/// file on disk is never rewritten; the grade is re-derived on demand and baked
/// in only where a new file is written: a rendered version, or an export.
enum PhotoPreset: String, CaseIterable, Identifiable, Codable {
    /// On by default: a gentle balance — pulled highlights, lifted shadows, a
    /// touch more colour, and a warm auto white balance.
    case natural = "Natural"
    /// Filmic: deep shadow lift, tamed highlights, desaturated and cooler.
    case cinema = "Cinema"
    /// Faded matte: lifted blacks, crushed whites, low contrast.
    case matte = "Matte"
    /// Punchy: strong saturation and contrast with highlights held back.
    case vivid = "Vivid"
    /// Pass-through — the file exactly as captured.
    case original = "Original"

    var id: String { rawValue }
    var displayName: String { rawValue }

    /// The grade applied to a photo capture until the user picks otherwise.
    /// Original since the engine rebuild: a new capture shows honest pixels,
    /// and an untouched project exports its original bytes. Projects that
    /// existed before the change were stamped with an explicit "Natural" so
    /// their look didn't shift (see `AppModel.stampLegacyDefaultPresets`).
    static let `default`: PhotoPreset = .original

    /// The order the chips appear in the strip.
    static let strip: [PhotoPreset] = [.natural, .cinema, .matte, .vivid, .original]

    /// Resolve a stored raw name to a preset, falling back to the default so a
    /// missing or unknown value still renders something sensible.
    static func resolve(_ name: String?) -> PhotoPreset {
        guard let name, let preset = PhotoPreset(rawValue: name) else { return .default }
        return preset
    }

    /// The engine-side base recipe each chip stands for — the old Core Image
    /// chains re-expressed as tone-engine parameters against the same
    /// calibration frame. The manual sliders layer on top of these.
    var recipe: GradeRecipe {
        var recipe = GradeRecipe()
        switch self {
        case .original:
            break
        case .natural:
            recipe.highlights = -0.25
            recipe.shadows = 0.18
            recipe.vibrance = 0.10
            recipe.temperatureMired = 8
        case .cinema:
            recipe.highlights = -0.45
            recipe.shadows = 0.35
            recipe.contrast = -0.05
            recipe.saturation = -0.15
            recipe.temperatureMired = -15
        case .matte:
            recipe.blacks = 0.35
            recipe.whites = -0.10
            recipe.contrast = -0.15
            recipe.saturation = -0.08
        case .vivid:
            recipe.highlights = -0.15
            recipe.contrast = 0.12
            recipe.vibrance = 0.30
            recipe.saturation = 0.12
        }
        return recipe
    }

    /// Applies this preset's filter chain to a working image. `Original` passes
    /// the image straight through.
    func apply(to image: CIImage) -> CIImage {
        switch self {
        case .original:
            return image

        case .natural:
            // Reduce highlights (~-0.15), lift shadows (~+0.15), a slight
            // saturation boost, and a warm auto white balance.
            var out = Self.highlightShadow(image, highlight: 0.85, shadow: 0.15)
            out = Self.temperature(out, targetKelvin: 6100) // < 6500 ⇒ warmer
            out = Self.colorControls(out, saturation: 1.10, contrast: 1.0)
            return out

        case .cinema:
            // Strong shadow lift (+0.25), reduced highlights (-0.25),
            // desaturated (~-0.15), cooler tint.
            var out = Self.highlightShadow(image, highlight: 0.75, shadow: 0.25)
            out = Self.temperature(out, targetKelvin: 7200) // > 6500 ⇒ cooler
            out = Self.colorControls(out, saturation: 0.85, contrast: 0.97)
            return out

        case .matte:
            // Lifted blacks (+0.2), crushed whites (-0.1), low contrast, faded.
            var out = Self.highlightShadow(image, highlight: 0.90, shadow: 0.20)
            out = Self.colorControls(out, saturation: 0.92, contrast: 0.88)
            out = Self.liftBlacks(out, lift: 0.055, crushWhites: 0.04)
            return out

        case .vivid:
            // Boosted saturation (+0.3), contrast up, highlights slightly pulled.
            var out = Self.highlightShadow(image, highlight: 0.90, shadow: 0.05)
            out = Self.vibrance(out, amount: 0.3)
            out = Self.colorControls(out, saturation: 1.12, contrast: 1.08)
            return out
        }
    }

    // MARK: - Filter helpers

    /// `CIHighlightShadowAdjust`: `highlight` in 0…1 (lower darkens highlights),
    /// `shadow` in -1…1 (positive lifts shadows).
    static func highlightShadow(_ image: CIImage, highlight: Float, shadow: Float) -> CIImage {
        guard let filter = CIFilter(name: "CIHighlightShadowAdjust") else { return image }
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(highlight, forKey: "inputHighlightAmount")
        filter.setValue(shadow, forKey: "inputShadowAmount")
        return filter.outputImage ?? image
    }

    /// `CIColorControls`: saturation and contrast (1.0 = unchanged).
    static func colorControls(_ image: CIImage, saturation: Float, contrast: Float) -> CIImage {
        guard let filter = CIFilter(name: "CIColorControls") else { return image }
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(saturation, forKey: kCIInputSaturationKey)
        filter.setValue(contrast, forKey: kCIInputContrastKey)
        return filter.outputImage ?? image
    }

    /// `CIVibrance`: raises muted colours more than already-saturated ones.
    static func vibrance(_ image: CIImage, amount: Float) -> CIImage {
        guard let filter = CIFilter(name: "CIVibrance") else { return image }
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(amount, forKey: "inputAmount")
        return filter.outputImage ?? image
    }

    /// `CITemperatureAndTint` as a white-balance nudge. Treats the source as a
    /// 6500K neutral and remaps it: a lower target Kelvin warms the image, a
    /// higher one cools it.
    private static func temperature(_ image: CIImage, targetKelvin: CGFloat) -> CIImage {
        guard let filter = CIFilter(name: "CITemperatureAndTint") else { return image }
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(CIVector(x: 6500, y: 0), forKey: "inputNeutral")
        filter.setValue(CIVector(x: targetKelvin, y: 0), forKey: "inputTargetNeutral")
        return filter.outputImage ?? image
    }

    /// Fades the tonal range via `CIColorMatrix`: `lift` raises the black point
    /// (a positive bias on every channel), `crushWhites` pulls the ceiling down
    /// (a sub-1 gain), giving the matte's washed look.
    private static func liftBlacks(_ image: CIImage, lift: CGFloat, crushWhites: CGFloat) -> CIImage {
        guard let filter = CIFilter(name: "CIColorMatrix") else { return image }
        let gain = 1 - crushWhites
        filter.setValue(image, forKey: kCIInputImageKey)
        filter.setValue(CIVector(x: gain, y: 0, z: 0, w: 0), forKey: "inputRVector")
        filter.setValue(CIVector(x: 0, y: gain, z: 0, w: 0), forKey: "inputGVector")
        filter.setValue(CIVector(x: 0, y: 0, z: gain, w: 0), forKey: "inputBVector")
        filter.setValue(CIVector(x: lift, y: lift, z: lift, w: 0), forKey: "inputBiasVector")
        return filter.outputImage ?? image
    }
}

/// Renders graded stills off a shared Core Image context and memoises the
/// result per (file, modification time, preset, size) so flicking between chips
/// is instant after the first render of each.
enum PhotoGrader {
    /// GPU-backed and thread-safe; reused for every render.
    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    /// The white point to grade against when a file declares none: D65, which is
    /// what sRGB JPEGs and every video frame are written to. Only the
    /// white-balance control cares, and only relative to this anchor.
    static let neutralKelvin: CGFloat = DisplayGrade.neutralKelvin

    /// The whole grade as one function of an image, for callers that hold pixels
    /// rather than a file: the video composition that bakes a grade into every
    /// frame of a movie, and the still paths below.
    ///
    /// Both arguments are optional because that is how a project stores them —
    /// nil means "never chosen". Nil (or a grade that is `Original` with neutral
    /// sliders) gives the identity closure, so a caller can build the chain
    /// unconditionally and let the no-op case cost nothing.
    static func filterChain(
        preset: PhotoPreset?,
        adjustments: PhotoAdjustments?,
        asShotKelvin: CGFloat = neutralKelvin
    ) -> (CIImage) -> CIImage {
        let preset = preset ?? .original
        let adjustments = adjustments ?? .neutral
        // Colour only: the rotation inside `adjustments` is every caller's
        // own business, applied before the crop it carries.
        guard preset != .original || !adjustments.isColorNeutral else { return { $0 } }
        return { image in
            let out = preset.apply(to: image)
            guard !adjustments.isColorNeutral else { return out }
            return adjust(out, adjustments, asShotKelvin: asShotKelvin)
        }
    }

    /// `filterChain` for a project's stored grade.
    static func filterChain(_ grade: PhotoGrade, asShotKelvin: CGFloat = neutralKelvin) -> (CIImage) -> CIImage {
        filterChain(preset: grade.preset, adjustments: grade.adjustments, asShotKelvin: asShotKelvin)
    }

    /// CGImage isn't an `AnyObject`, so box it to live in `NSCache`.
    private final class Box { let image: CGImage; init(_ image: CGImage) { self.image = image } }
    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 24
        // Previews are ~8 MB each; keep the whole cache well under what
        // would pressure a phone that is also running a capture session.
        cache.totalCostLimit = 192 * 1024 * 1024
        return cache
    }()

    // The engine stack: one decoder and one engine per process, shared by
    // every surface. Both are cheap to hold and thread-safe to share; the
    // per-recipe renderers are made per call.
    private static let linearDecoder = try? LinearFrameDecoder()
    private static let gradeEngine: GradeEngine? = {
        guard let decoder = linearDecoder else { return nil }
        // A grade may carry a LUT before the Presets sheet has ever been
        // opened; the registry's lookup has to be there before the first
        // render, not after the first visit to the store.
        LUTStore.installResolver()
        return try? GradeEngine(device: decoder.device)
    }()

    /// Decoded linear frames, keyed `path|mtime|scale`. A slider tick re-runs
    /// only the kernel graph on the cached texture, never the decoder.
    private final class FrameBox {
        let frame: LinearFrameDecoder.Frame
        init(_ frame: LinearFrameDecoder.Frame) { self.frame = frame }
    }
    private static let decodedCache: NSCache<NSString, FrameBox> = {
        let cache = NSCache<NSString, FrameBox>()
        cache.countLimit = 3
        // Three 2000 px half-float previews ≈ 150 MB; full-resolution decodes
        // are deliberately never cached (they're one-shot exports).
        cache.totalCostLimit = 220 * 1024 * 1024
        return cache
    }()

    /// Renders `url` through `preset`, then through the manual `adjustments`
    /// on top — the tone engine end to end: linear RAW decode (headroom
    /// intact), the grade kernel, Display P3 out. `maxDimension`, when set,
    /// decodes at reduced scale — cheap, low-memory previews; export passes
    /// `nil` for full resolution. Preview and export share one decoder and one
    /// engine, so what the sliders show is what the export bakes.
    static func render(
        url: URL,
        preset: PhotoPreset,
        adjustments: PhotoAdjustments = .neutral,
        /// The project's fine rotation, applied after the grade — with the
        /// crop-in that keeps the frame full — so every still surface that
        /// renders through here (editor, hero, grid, fullscreen, JPEG export)
        /// shows the levelled picture. The blend path does NOT come through
        /// here with a rotation: it levels once per output frame instead.
        /// Defaults to the rotation inside `adjustments`; pass a value to
        /// override it (the blend loader passes 0 — it levels per output frame).
        rotationDegrees: Double? = nil,
        /// The white this frame is declared at, when the shoot has pinned one.
        /// Nil — the default — anchors on the file's own as-shot reading, which
        /// is every single-still surface's behaviour and every project's until
        /// somebody pins a white.
        whiteBalance: WhiteBalanceTrack = .asShot,
        maxDimension: CGFloat? = nil,
        /// Whether the crop inside `adjustments` is cut on the way out. True —
        /// the default — for every surface that shows the finished picture:
        /// exports, the hero, the grid, the project card. The EDITOR passes
        /// false: it draws the crop as a scrim over the full levelled picture
        /// so zoom, 1:1, text layers and masks keep their coordinate space,
        /// and so must be handed the whole frame. A false with no crop is a
        /// no-op, so callers can pass it unconditionally.
        cropped: Bool = true
    ) -> CGImage? {
        var adjustments = adjustments
        if let rotationDegrees { adjustments.rotationDegrees = Float(rotationDegrees) }
        // Resolve the declared white for THIS file before anything else. Every
        // single-still surface — grid tile, hero, fullscreen page, project card
        // — renders one named frame with no idea where it sits in the shoot, so
        // resolving by name here is what keeps them all showing the same white
        // the editor shows for the same frame. A fixed or as-shot track answers
        // the same whatever the file, and this is a no-op for both.
        let resolved = whiteBalance.pinned(forFile: url.lastPathComponent)
        let key = cacheKey(
            url: url, preset: preset, adjustments: adjustments,
            whiteBalance: resolved, maxDimension: maxDimension, cropped: cropped)
        if let cached = cache.object(forKey: key) { return cached.image }
        do {
            let grade = PhotoGrade(
                preset: preset, adjustments: adjustments, whiteBalance: resolved)
            let cgImage = try engineRender(
                url: url, grade: grade, maxDimension: maxDimension, cropped: cropped)
            if maxDimension != nil {
                cache.setObject(Box(cgImage), forKey: key, cost: cgImage.bytesPerRow * cgImage.height)
            }
            return cgImage
        } catch {
            MediaWorkQueue.note(
                "grade render failed for \(url.lastPathComponent): \(error.localizedDescription)",
                isError: true)
            return nil
        }
    }

    /// The engine path shared by previews, exports and the blend loader. The
    /// grade's geometry is applied to the graded result in the order the
    /// photographer made it — levelled first, then the crop, which was drawn
    /// over the LEVELLED picture — and only when asked (`cropped`; see
    /// `render`). Callers on the blend path hand in `grade.withoutGeometry`
    /// and get neither.
    ///
    /// Known limitation: the colour engine — the vignette included — runs on
    /// the WHOLE frame and the crop is cut afterwards, so a vignette is
    /// centred on the full picture rather than on the crop (Lightroom's
    /// post-crop vignette centres on the crop). The order stays: the engine
    /// keys its footprints to the whole picture's edge, and grading a crop
    /// with the crop's own edge is the trap `GradeEngine` warns about. Listed
    /// in docs/TODO.md ("post-crop vignette centring"); the video path
    /// (`VideoGrader.composition`) crops before it grades and has no such
    /// limitation.
    static func engineRender(
        url: URL, grade: PhotoGrade, maxDimension: CGFloat?, cropped: Bool = true
    ) throws -> CGImage {
        let graded = try engineRenderFlat(url: url, grade: grade, maxDimension: maxDimension)
        var image = rotated(graded, degrees: grade.rotationDegrees)
        if cropped, let crop = grade.adjustments.crop, !crop.isFull {
            image = FrameCrop.apply(crop, to: image)
        }
        return image
    }

    /// `engineRender` before any geometry: the colour engine alone.
    private static func engineRenderFlat(url: URL, grade: PhotoGrade, maxDimension: CGFloat?) throws -> CGImage {
        guard let decoder = linearDecoder, let engine = gradeEngine else {
            throw GradeError.renderFailed
        }
        var scale: Float = 1
        if let maxDimension {
            let longEdge = sourceLongEdge(url: url)
            if longEdge > 0 { scale = min(1, Float(maxDimension) / Float(longEdge)) }
        }
        let frame = try decodedFrame(
            url: url, scale: scale, decoder: decoder, recipe: grade.recipe)
        noteBalanceFallback(decoder, url: url)
        // Every consumer of this path quantises to 8 bits (preview CGImages,
        // JPEG export), so the engine adds its TPDF dither here; the blend
        // path dithers in its own encode kernel instead.
        guard maxDimension != nil else {
            // Full resolution is a one-shot export: a fresh renderer, whose
            // scratch would only evict a preview-sized one from the pool.
            let renderer = engine.makeRenderer(grade.recipe, reference: frame.reference())
            let output = try renderer.apply(to: frame.texture, ditherFor8Bit: true)
            // A graded copy of an sRGB JPEG leaves as sRGB — the space it
            // arrived in, and the one a colour-unmanaged sequence reader
            // (Resolve, a browser) assumes. Raw keeps Display P3's gamut.
            return try cgImage(
                from: output, recipe: grade.recipe, decoder: decoder,
                colorSpace: frame.displayReferred ? CGColorSpace.sRGB : CGColorSpace.displayP3)
        }
        return try withReusedRenderer(
            width: frame.texture.width, height: frame.texture.height,
            recipe: grade.recipe, reference: frame.reference()
        ) { renderer in
            let output = try renderer.apply(to: frame.texture, ditherFor8Bit: true)
            // Readback inside the lock: `apply` hands back renderer-owned
            // scratch, valid only until the renderer's next encode. A dehaze
            // keeps the airlight it measured, for the detail patch of this
            // frame in this grade to dehaze against (`wholeFrameAirlight`).
            return try cgImage(
                from: output, recipe: grade.recipe, decoder: decoder,
                keepingAirlightAs: airlightKey(url: url, grade: grade))
        }
    }

    /// The engine's output as a CGImage, with the recipe's post-engine
    /// controls (dehaze) run over it first when it has any. The plain
    /// texture readback otherwise — nothing changes for a recipe without them.
    ///
    /// A piece of a frame (the detail patch) passes the whole frame's
    /// `dehazeAirlight` and long edge — see `Dehaze.apply`; a whole frame
    /// rendered for the editor passes `keepingAirlightAs`, so the piece has
    /// one to pass.
    private static func cgImage(
        from output: MTLTexture, recipe: GradeRecipe, decoder: LinearFrameDecoder,
        colorSpace name: CFString = CGColorSpace.displayP3,
        dehazeAirlight: Double? = nil, dehazeLongEdge: Double? = nil,
        keepingAirlightAs key: String? = nil
    ) throws -> CGImage {
        guard EnginePostPasses.isNeeded(recipe) else {
            return try decoder.cgImage(from: output, colorSpace: name)
        }
        let input = try decoder.image(from: output)
        var airlight = dehazeAirlight
        if airlight == nil, let key, abs(recipe.dehaze) > 1e-6,
           let measured = Dehaze.airlight(of: input, context: decoder.ciContext) {
            airlight = measured
            keepAirlight(measured, as: key)
        }
        let image = EnginePostPasses.apply(
            input, recipe: recipe, context: decoder.ciContext,
            dehazeAirlight: airlight, dehazeLongEdge: dehazeLongEdge)
        guard let space = CGColorSpace(name: name),
              let rendered = decoder.ciContext.createCGImage(
                image, from: image.extent, format: .RGBA8, colorSpace: space)
        else { throw GradeError.renderFailed }
        return rendered
    }

    /// `image` levelled by `degrees` — `FrameRotation`'s one transform, run
    /// through this grader's context so a rotated preview costs one Core
    /// Image pass on top of the cached grade. The input comes back untouched
    /// at zero, and on a failed render rather than a blank.
    static func rotated(_ image: CGImage, degrees: Double) -> CGImage {
        guard FrameRotation.isActive(degrees) else { return image }
        let levelled = FrameRotation.rotated(CIImage(cgImage: image), degrees: degrees)
        return context.createCGImage(
            levelled, from: levelled.extent, format: .RGBA8,
            colorSpace: image.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3)!)
            ?? image
    }

    // MARK: - Renderer reuse

    /// Preview renderers keyed by texture size, guarded by one lock that also
    /// serializes their use — `GradeRenderer` is single-driver by contract,
    /// and remaking one per render reallocated ~60 MB of Metal scratch per
    /// slider tick (editor-performance-plan.md, finding 3). The pool stays
    /// small: fit preview, scrub preview, the detail hero's 1400 px, a loupe
    /// patch. `body` runs under the lock and must finish reading the output
    /// texture before it returns.
    private static let rendererLock = NSLock()
    private static var pooledRenderers: [String: (age: Int, renderer: GradeRenderer)] = [:]
    private static var rendererAge = 0

    private static func withReusedRenderer<T>(
        width: Int, height: Int,
        recipe: GradeRecipe, reference: GradeReference,
        _ body: (GradeRenderer) throws -> T
    ) throws -> T {
        guard let engine = gradeEngine else { throw GradeError.renderFailed }
        rendererLock.lock()
        defer { rendererLock.unlock() }
        rendererAge += 1
        let key = "\(width)x\(height)"
        let renderer: GradeRenderer
        if let held = pooledRenderers[key] {
            renderer = held.renderer
            renderer.restage(recipe, reference: reference)
        } else {
            if pooledRenderers.count >= 4,
               let oldest = pooledRenderers.min(by: { $0.value.age < $1.value.age }) {
                pooledRenderers.removeValue(forKey: oldest.key)
            }
            renderer = engine.makeRenderer(recipe, reference: reference)
        }
        pooledRenderers[key] = (rendererAge, renderer)
        return try body(renderer)
    }

    // MARK: - Pixel peeping
    //
    // Every render above decodes at preview scale — 2000 px on the long edge —
    // which is the right trade for a picture drawn to fit a screen and the
    // wrong one for the two controls that work on single pixels. At fit scale
    // noise reduction and sharpening are invisible whatever they are set to, so
    // the editor zooms, and what it zooms into has to be the real thing rather
    // than an upscale of the preview. That is what this path is: the full
    // frame decoded once, and only the part you are looking at graded.

    /// A graded piece of a source at its own resolution.
    struct DetailPatch {
        let image: CGImage
        /// Which part of the source it covers, normalised 0…1 with a top-left
        /// origin — how the caller registers it over the fitted preview.
        let region: CGRect
    }

    /// The full-resolution frame the patches are cut from. One at a time: a
    /// 12 MP half-float frame is ~100 MB, which is worth holding while somebody
    /// drags a noise slider and nothing like worth holding afterwards — so the
    /// editor calls `releaseDetailFrame()` on its way out of pixel-peep mode.
    private static let detailLock = NSLock()
    private static var heldDetailFrame: (key: String, frame: LinearFrameDecoder.Frame)?

    /// Grades one region of `url` at the source's own resolution.
    ///
    /// `center` is normalised (0…1, top-left origin) and `pixelSize` is asked
    /// for in source pixels; both are clamped to the frame. The patch is cut
    /// with a margin and trimmed back afterwards, so the spatial passes have
    /// neighbours to work with and the returned pixels carry no edge of their
    /// own — and it is graded against the whole frame's long edge, so the
    /// noise reduction and sharpening in it are the ones the export will bake.
    static func renderDetail(
        url: URL, preset: PhotoPreset, adjustments: PhotoAdjustments,
        /// The white the preview under the patch was rendered at — the
        /// editor's frozen track for this moment.
        whiteBalance: WhiteBalanceTrack = .asShot,
        center: CGPoint, pixelSize: CGSize
    ) -> DetailPatch? {
        // The rotation inside `adjustments` (the moment's): `center` and the
        // returned `region` are then in the LEVELLED frame's space — what the
        // preview shows — and the patch is levelled to match: the source patch
        // under it is fetched larger, turned about the same point, and
        // trimmed, which is the whole-frame transform restricted to this
        // window.
        let rotationDegrees = Double(adjustments.rotationDegrees)
        guard let decoder = linearDecoder else { return nil }
        guard FrameRotation.isActive(rotationDegrees) else {
            return renderDetailFlat(
                url: url, preset: preset, adjustments: adjustments, whiteBalance: whiteBalance,
                center: center, pixelSize: pixelSize)
        }
        // The window in the levelled frame, snapped to whole output pixels
        // the way the flat path snaps its own — the region must describe
        // exactly the pixels handed back.
        guard let probe = sourcePixelSize(url: url), probe.width > 0, probe.height > 0 else {
            return nil
        }
        let width = min(max(pixelSize.width.rounded(), 16), probe.width)
        let height = min(max(pixelSize.height.rounded(), 16), probe.height)
        let originX = min(max((center.x * probe.width - width / 2).rounded(), 0), probe.width - width)
        let originY = min(max((center.y * probe.height - height / 2).rounded(), 0), probe.height - height)
        let window = CGRect(x: originX, y: originY, width: width, height: height)
        let windowCentre = CGPoint(
            x: window.midX / probe.width, y: window.midY / probe.height)
        // Where that window's centre sits in the source, and how big a source
        // patch covers the window once turned: the window shrunk by the
        // crop-in scale, then its rotated bounding box, plus the resample's
        // reach.
        let sourceCentre = FrameRotation.outputToSource(
            windowCentre, width: probe.width, height: probe.height, degrees: rotationDegrees)
        let scale = FrameRotation.inscribedScale(
            width: probe.width, height: probe.height, degrees: rotationDegrees)
        let theta = abs(rotationDegrees) * .pi / 180
        let boundW = (width * scale * cos(theta) + height * scale * sin(theta)) + 8
        let boundH = (width * scale * sin(theta) + height * scale * cos(theta)) + 8
        guard let flat = renderDetailFlat(
            url: url, preset: preset, adjustments: adjustments, whiteBalance: whiteBalance,
            center: sourceCentre, pixelSize: CGSize(width: boundW, height: boundH))
        else { return nil }
        // The flat patch's region says where it actually landed (the frame
        // edge can have shoved it); turn about the window centre's true
        // source position, expressed in the patch's own pixels.
        let patch = CIImage(cgImage: flat.image)
        let patchSize = patch.extent.size
        let pivot = CGPoint(
            x: (sourceCentre.x - flat.region.minX) / flat.region.width * patchSize.width,
            // Core Image is y-up; the region is top-left.
            y: patchSize.height - (sourceCentre.y - flat.region.minY) / flat.region.height * patchSize.height)
        let spin = CGAffineTransform(translationX: pivot.x, y: pivot.y)
            .rotated(by: CGFloat(-rotationDegrees * .pi / 180))
            .translatedBy(x: -pivot.x, y: -pivot.y)
        let upscale = 1 / scale
        let turned = patch.clampedToExtent().transformed(by: spin)
            .transformed(by: CGAffineTransform(scaleX: upscale, y: upscale))
        // The window, centred on the (now scaled) pivot.
        let out = CGRect(
            x: (pivot.x * upscale - width / 2).rounded(),
            y: (pivot.y * upscale - height / 2).rounded(),
            width: width, height: height)
        let levelled = turned.cropped(to: out)
            .transformed(by: CGAffineTransform(translationX: -out.minX, y: -out.minY))
        guard let image = context.createCGImage(
            levelled, from: CGRect(origin: .zero, size: out.size), format: .RGBA8,
            colorSpace: flat.image.colorSpace ?? CGColorSpace(name: CGColorSpace.displayP3)!)
        else { return nil }
        return DetailPatch(
            image: image,
            region: CGRect(x: window.minX / probe.width, y: window.minY / probe.height,
                           width: width / probe.width, height: height / probe.height))
    }

    /// The source's pixel size without a decode — what the levelled detail
    /// path measures its window against (`StillPixelSize`: never a DNG's
    /// header, which on iOS describes its preview).
    private static func sourcePixelSize(url: URL) -> CGSize? {
        StillPixelSize.of(url)
    }

    /// A patch is the whole frame's grade restricted to a window, never a
    /// grade of its own (#46 — one came out 9 levels darker than the preview
    /// under it, with a dark band along its top). Four things make it so:
    /// the white the preview was rendered at; a margin as wide as the widest
    /// pass the recipe runs (`detailMargin`); the frame's rect handed to the
    /// engine, so the vignette is measured from the picture's centre and
    /// corners; and the post passes — HSL, the LUT, and dehaze against the
    /// whole frame's airlight and reach. What the preview composites on top
    /// (masked grades, text, the debug tint) a patch does not draw: the
    /// editor asks for none while there is any.
    private static func renderDetailFlat(
        url: URL, preset: PhotoPreset, adjustments: PhotoAdjustments,
        whiteBalance: WhiteBalanceTrack, center: CGPoint, pixelSize: CGSize
    ) -> DetailPatch? {
        guard let decoder = linearDecoder else { return nil }
        do {
            let grade = PhotoGrade(
                preset: preset, adjustments: adjustments,
                whiteBalance: whiteBalance.pinned(forFile: url.lastPathComponent))
            // Before the frame: a missing airlight is found by rendering the
            // whole frame, which takes the renderer pool's lock.
            let airlight = abs(grade.recipe.dehaze) > 1e-6
                ? wholeFrameAirlight(url: url, grade: grade) : nil
            let frame = try detailFrame(url: url, decoder: decoder, recipe: grade.recipe)
            noteBalanceFallback(decoder, url: url)
            let source = CGSize(width: frame.texture.width, height: frame.texture.height)
            guard source.width > 0, source.height > 0 else { return nil }
            let width = min(max(pixelSize.width.rounded(), 16), source.width)
            let height = min(max(pixelSize.height.rounded(), 16), source.height)
            let originX = min(max((center.x * source.width - width / 2).rounded(), 0),
                              source.width - width)
            let originY = min(max((center.y * source.height - height / 2).rounded(), 0),
                              source.height - height)
            let wanted = CGRect(x: originX, y: originY, width: width, height: height)
            let longEdge = max(source.width, source.height)
            let margin = detailMargin(for: grade.recipe, longEdge: longEdge)
            let padded = wanted.insetBy(dx: -margin, dy: -margin)
                .intersection(CGRect(origin: .zero, size: source))

            let cropped = try decoder.crop(frame.texture, to: padded)
            // Graded against the WHOLE frame's long edge, not the patch's, so
            // the noise reduction and sharpening in it are the ones the export
            // will bake (see `GradeRenderer.encode`) — and placed in the whole
            // frame, so its vignette is the picture's.
            var reference = frame.reference(longEdge: Double(longEdge))
            reference.frameRect = CGRect(
                x: -padded.minX, y: -padded.minY, width: source.width, height: source.height)
            let rendered = try withReusedRenderer(
                width: cropped.width, height: cropped.height,
                recipe: grade.recipe, reference: reference
            ) { renderer in
                let output = try renderer.apply(to: cropped, ditherFor8Bit: true)
                return try cgImage(
                    from: output, recipe: grade.recipe, decoder: decoder,
                    dehazeAirlight: airlight, dehazeLongEdge: Double(longEdge))
            }
            // Back to the region actually asked for — the margin was only ever
            // there to feed the blurs.
            let trimmed = rendered.cropping(to: CGRect(
                x: wanted.minX - padded.minX, y: wanted.minY - padded.minY,
                width: width, height: height)) ?? rendered
            return DetailPatch(
                image: trimmed,
                region: CGRect(x: originX / source.width, y: originY / source.height,
                               width: width / source.width, height: height / source.height))
        } catch {
            MediaWorkQueue.note(
                "detail render failed for \(url.lastPathComponent): \(error.localizedDescription)",
                isError: true)
            return nil
        }
    }

    /// Neighbours for the spatial passes, in source pixels: as far as the
    /// widest pass this recipe runs reaches past a pixel, so every pixel the
    /// patch keeps sees what it would see in the whole frame.
    ///
    /// The detail passes reach a few pixels (the noise bilateral's radius
    /// clamps at 6, sharpen's at 3), the texture band 2.5 σ at σ = 0.2 % of
    /// the long edge. The local-tone base behind Shadows, Highlights and
    /// Clarity is a guided filter at quarter resolution whose blurs reach
    /// 2.5 σ, σ = 2.5 % of the long edge — 6.25 % of it in full pixels,
    /// capped where the kernel caps its radius (128 quarter pixels). Dehaze's
    /// dark channel is a minimum over 1.5 % of the long edge. The fixed 24
    /// px this used to be starved the base layer at a patch's edge.
    static func detailMargin(for recipe: GradeRecipe, longEdge: CGFloat) -> CGFloat {
        var margin: CGFloat = 24
        if recipe.shadows != 0 || recipe.highlights != 0 || recipe.clarity != 0 {
            margin = max(margin, min(longEdge * 0.0625, 512))
        }
        if abs(recipe.dehaze) > 1e-6 {
            margin = max(margin, longEdge * CGFloat(Dehaze.patchFraction) + 8)
        }
        if recipe.texture != 0 {
            margin = max(margin, longEdge * 0.005 + 4)
        }
        return margin.rounded(.up)
    }

    // MARK: - The whole frame's airlight
    //
    // Dehaze measures the haze's colour over the whole picture. The editor's
    // preview renders the whole picture and keeps what it measured here, per
    // frame and grade; a patch of that frame in that grade dehazes against
    // it rather than against what its own window happens to hold.

    private static let airlightLock = NSLock()
    private static var keptAirlights: [String: Double] = [:]

    /// Geometry left out: the preview is rendered uncropped, a patch is cut
    /// from the unlevelled frame, and neither changes the haze.
    private static func airlightKey(url: URL, grade: PhotoGrade) -> String {
        "\(url.path)|\(grade.proxyToken)"
    }

    private static func keepAirlight(_ airlight: Double, as key: String) {
        airlightLock.lock()
        if keptAirlights.count > 64 { keptAirlights.removeAll(keepingCapacity: true) }
        keptAirlights[key] = airlight
        airlightLock.unlock()
    }

    private static func wholeFrameAirlight(url: URL, grade: PhotoGrade) -> Double? {
        let key = airlightKey(url: url, grade: grade)
        func kept() -> Double? {
            airlightLock.lock()
            defer { airlightLock.unlock() }
            return keptAirlights[key]
        }
        if let airlight = kept() { return airlight }
        // Not rendered whole in this grade since launch (or forgotten): the
        // editor's own preview render, which keeps it.
        _ = try? engineRenderFlat(url: url, grade: grade, maxDimension: AppModel.editorPreviewLongEdge)
        return kept()
    }

    /// Drops the held full-resolution frame. Called when the editor leaves
    /// pixel-peep mode or closes; harmless at any other time.
    static func releaseDetailFrame() {
        detailLock.lock()
        heldDetailFrame = nil
        detailLock.unlock()
    }

    /// Says so, once per distinct reason, when `.cirawFilter` could not
    /// declare its illuminant and the balance fell back to Bradford.
    ///
    /// The path is a comparison feature: a frame that quietly rendered through
    /// a *different* path than the one the picker shows would make every
    /// comparison drawn from it wrong. Once per reason rather than per render,
    /// because a scrub asks sixty times a second.
    private static var notedBalanceFallbacks: Set<String> = []
    private static func noteBalanceFallback(_ decoder: LinearFrameDecoder, url: URL) {
        guard let reason = decoder.lastConverterBalanceFallbackReason else { return }
        guard notedBalanceFallbacks.insert(reason).inserted else { return }
        MediaWorkQueue.note(
            "grade: \(RawDecodePath.cirawFilter.rawValue) fell back to "
            + "\(RawDecodePath.bradfordAdaptation.rawValue) white balance — \(reason)",
            isError: true)
    }

    /// What a decoded frame depends on beyond the file and the scale.
    ///
    /// The decode path is always part of it — switching paths must not hand
    /// back the previous path's pixels. Under `.cirawFilter` the recipe's white
    /// balance is *also* part of it, because that path applies temperature and
    /// tint inside the raw converter rather than as a matrix afterwards. That
    /// is the price of the path: a temperature drag re-decodes instead of
    /// re-running the kernel on a cached texture.
    ///
    /// A recipe that *declares* its anchor pays the same price on every path,
    /// because a declared white is always applied in the converter — see
    /// `LinearFrameDecoder.decode`.
    private static func decodeToken(path: RawDecodePath, recipe: GradeRecipe) -> String {
        guard path == .cirawFilter || recipe.hasDeclaredWhiteBalance else { return path.rawValue }
        return String(format: "%@|%.3f|%.4f%@", path.rawValue,
                      recipe.temperatureMired, recipe.tint, recipe.declaredToken)
    }

    private static func detailFrame(
        url: URL, decoder: LinearFrameDecoder, recipe: GradeRecipe
    ) throws -> LinearFrameDecoder.Frame {
        let path = RenderVariantRegistry.current.axes.decodePath
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate?.timeIntervalSince1970 ?? 0
        let key = "\(url.path)|\(modified)|\(decodeToken(path: path, recipe: recipe))"
            + ProjectOrientation.shared.keySuffix(for: url)
        // The decode happens under the lock, not around it: the loupe and the
        // zoomed picture ask at the same moment, and two full-sensor decodes
        // racing each other is 200 MB of the same pixels.
        detailLock.lock()
        defer { detailLock.unlock() }
        if let held = heldDetailFrame, held.key == key { return held.frame }
        let frame = try decoder.decode(url: url, scale: 1, path: path, recipe: recipe)
        heldDetailFrame = (key, frame)
        return frame
    }

    private static func decodedFrame(
        url: URL, scale: Float, decoder: LinearFrameDecoder, recipe: GradeRecipe
    ) throws -> LinearFrameDecoder.Frame {
        let path = RenderVariantRegistry.current.axes.decodePath
        // Full-resolution decodes are one-shot exports; caching one would
        // evict every preview for no gain.
        guard scale < 1 else {
            return try decoder.decode(url: url, scale: scale, path: path, recipe: recipe)
        }
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate?.timeIntervalSince1970 ?? 0
        let key = "\(url.path)|\(modified)|\(String(format: "%.3f", scale))"
            + "|\(decodeToken(path: path, recipe: recipe))"
            + ProjectOrientation.shared.keySuffix(for: url) as NSString
        if let boxed = decodedCache.object(forKey: key) { return boxed.frame }
        let frame = try decoder.decode(url: url, scale: scale, path: path, recipe: recipe)
        decodedCache.setObject(
            FrameBox(frame), forKey: key,
            cost: frame.texture.width * frame.texture.height * 8)
        return frame
    }

    /// The long edge a reduced decode is scaled against. `StillPixelSize`,
    /// not the file's header: on iOS a LetsLapse DNG's header describes its
    /// 512-px preview, which made every preview of one — editor, hero, grid
    /// tile — decode the raw at full size (#46, 2026-12-11).
    private static func sourceLongEdge(url: URL) -> Int {
        guard let size = StillPixelSize.of(url) else { return 0 }
        return Int(max(size.width, size.height))
    }

    // MARK: - Manual adjustments

    /// Applies the manual grade on top of whatever the preset produced.
    ///
    /// This is the *display-referred Core Image path* — `DisplayGrade` in the
    /// Kit, where the render bench can reach it. Two callers remain: the
    /// video composition (`VideoGrader`), until video moves onto the tone
    /// engine, and the masked grades in `SceneAwareCompositor`, which run
    /// over the finished picture by design. Stills never come through here.
    static func adjust(
        _ image: CIImage,
        _ adjustments: PhotoAdjustments,
        asShotKelvin: CGFloat
    ) -> CIImage {
        DisplayGrade.apply(image, adjustments.displayGrade, asShotKelvin: asShotKelvin)
    }

    // MARK: - As-shot white balance

    /// Derived as-shot readings, keyed by file. Opening a converter costs a
    /// metadata parse, and the viewer re-renders on every slider tick.
    private static let neutralCache = NSCache<NSString, NSArray>()

    /// The white balance the camera shot this file at: colour temperature in
    /// Kelvin, and tint on the converter's ±150 green–magenta axis.
    ///
    /// **Read from the raw converter, which is the only source that answers for
    /// every raw format.** The DNG `AsShotNeutral` solve below it is a
    /// fallback, not the primary: a native Sony ARW (and every other
    /// camera-original raw that is not a DNG) carries no DNG dictionary at all,
    /// so the tag route silently returned D65 for all of them — which made the
    /// editor's Kelvin readout a constant, and made it disagree with the
    /// renderer, which has always read `CIRAWFilter.neutralTemperature`
    /// (`LinearFrameDecoder.decode`). Anchoring both on the converter is what
    /// makes the number on screen the number being used.
    ///
    /// A file the converter cannot open — a JPEG, which has no as-shot reading
    /// of its own — falls back to D65, the sRGB white point those files are
    /// written against.
    static func asShotNeutral(url: URL) -> (kelvin: CGFloat, tint: CGFloat) {
        let key = url.path as NSString
        if let cached = neutralCache.object(forKey: key) as? [NSNumber], cached.count == 2 {
            return (CGFloat(cached[0].doubleValue), CGFloat(cached[1].doubleValue))
        }
        let neutral = readAsShotNeutral(url: url)
        neutralCache.setObject(
            [NSNumber(value: Double(neutral.kelvin)), NSNumber(value: Double(neutral.tint))] as NSArray,
            forKey: key)
        return neutral
    }

    /// The Kelvin half on its own, for the callers that only anchor a readout.
    static func asShotKelvin(url: URL) -> CGFloat { asShotNeutral(url: url).kelvin }

    private static func readAsShotNeutral(url: URL) -> (kelvin: CGFloat, tint: CGFloat) {
        // Through `LossyLinearDNG`, never `CIRAWFilter(imageURL:)` directly —
        // the same rule the decoder follows, for the same reason.
        if ImportedStills.isRaw(url), let raw = LossyLinearDNG.rawFilter(for: url) {
            let kelvin = Double(raw.neutralTemperature)
            let tint = Double(raw.neutralTint)
            if LinearFrameDecoder.isUsableNeutral(temperatureK: kelvin, tint: tint) {
                return (CGFloat(kelvin), CGFloat(tint))
            }
        }
        return (solveAsShotKelvin(url: url) ?? neutralKelvin, 0)
    }

    private static func solveAsShotKelvin(url: URL) -> CGFloat? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let dng = properties[kCGImagePropertyDNGDictionary] as? [CFString: Any],
              let neutral = (dng[kCGImagePropertyDNGAsShotNeutral] as? [NSNumber])?.map({ $0.doubleValue }),
              neutral.count == 3,
              let matrix1 = (dng[kCGImagePropertyDNGColorMatrix1] as? [NSNumber])?.map({ $0.doubleValue }),
              let matrix2 = (dng[kCGImagePropertyDNGColorMatrix2] as? [NSNumber])?.map({ $0.doubleValue }),
              matrix1.count == 9, matrix2.count == 9
        else { return nil }

        // The DNG spec's iteration: guess a temperature, interpolate the colour
        // matrix for it, map the camera-space neutral back to XYZ, read the
        // temperature of the chromaticity that falls out, repeat. It converges
        // in a handful of rounds.
        //
        // The illuminants are the ones Apple tags these files with: Standard
        // Illuminant A (2856 K) and D65 (6504 K).
        let t1 = 2856.0, t2 = 6504.0
        var temperature = 5000.0
        for _ in 0..<12 {
            let weight = min(max((1 / temperature - 1 / t2) / (1 / t1 - 1 / t2), 0), 1)
            let interpolated = (0..<9).map { weight * matrix1[$0] + (1 - weight) * matrix2[$0] }
            guard let inverted = invert3x3(interpolated) else { return nil }
            let xyz = multiply3x3(inverted, neutral)
            let sum = xyz[0] + xyz[1] + xyz[2]
            guard sum > 0 else { return nil }
            let next = correlatedColorTemperature(x: xyz[0] / sum, y: xyz[1] / sum)
            guard next.isFinite else { return nil }
            if abs(next - temperature) < 0.5 {
                temperature = next
                break
            }
            temperature = min(max(next, 1667), 25000)
        }
        return CGFloat(temperature)
    }

    /// McCamy's cubic approximation of correlated colour temperature from a CIE
    /// xy chromaticity — accurate well beyond what a white-balance slider needs.
    private static func correlatedColorTemperature(x: Double, y: Double) -> Double {
        let n = (x - 0.3320) / (0.1858 - y)
        return 449 * n * n * n + 3525 * n * n + 6823.3 * n + 5520.33
    }

    private static func multiply3x3(_ m: [Double], _ v: [Double]) -> [Double] {
        [m[0] * v[0] + m[1] * v[1] + m[2] * v[2],
         m[3] * v[0] + m[4] * v[1] + m[5] * v[2],
         m[6] * v[0] + m[7] * v[1] + m[8] * v[2]]
    }

    private static func invert3x3(_ m: [Double]) -> [Double]? {
        let (a, b, c) = (m[0], m[1], m[2])
        let (d, e, f) = (m[3], m[4], m[5])
        let (g, h, i) = (m[6], m[7], m[8])
        let determinant = a * (e * i - f * h) - b * (d * i - f * g) + c * (d * h - e * g)
        guard abs(determinant) > 1e-12 else { return nil }
        return [(e * i - f * h) / determinant, (c * h - b * i) / determinant, (b * f - c * e) / determinant,
                (f * g - d * i) / determinant, (a * i - c * g) / determinant, (c * d - a * f) / determinant,
                (d * h - e * g) / determinant, (b * g - a * h) / determinant, (a * e - b * d) / determinant]
    }

    /// One frame of a blend, graded — the tone engine at full resolution.
    /// Nothing is cached: a blend reads each frame exactly once, and
    /// full-resolution frames would evict every preview for no gain.
    /// `base` (or the plain still load) with the framing lock applied to
    /// every frame it hands back — the gamma-path twin of `blendSupport`'s
    /// `lock`. Nil in, nil out when there is no lock, so callers keep the
    /// stacker's own default loader.
    static func stabilisedLoader(
        _ lock: FramingLock?, base: ((URL) throws -> CGImage)?
    ) -> ((URL) throws -> CGImage)? {
        guard let lock else { return base }
        return lock.loader(base: base ?? { try ImageStacker.loadImage(at: $0) })
    }

    static func renderForBlend(url: URL, grade: PhotoGrade) throws -> CGImage {
        // Never the geometry here: a blend levels each OUTPUT frame once, in
        // the stacker's frame hook (`OverlayExportBake`), and crops it after
        // levelling — so levelling or cropping every input on the way in as
        // well would turn the picture twice and cut the crop out of an
        // already-cut frame. `withoutGeometry` strips both, and an identity
        // that is left is the plain still.
        let flat = grade.withoutGeometry
        guard !flat.isIdentity else { return try ImageStacker.loadImage(at: url) }
        return try engineRender(url: url, grade: flat, maxDimension: nil, cropped: false)
    }

    /// The pieces the linear blend path needs: a decode closure handing the
    /// stacker linear half-float textures, and a hook that grades each OUTPUT
    /// frame's mean. The hook runs for EVERY grade, identity included. For a
    /// raw shoot the engine's neutral is the hidden base look, not a no-op —
    /// skipping it would render blends scene-linear-flat instead of the way
    /// the app has always rendered them. For a display-referred shoot (JPEG,
    /// HEIF, PNG — imported or captured) the first frame's reference flags
    /// it and the neutral kernel is an identity, so an Original blend is the
    /// plain linear-light mean of its stills. The renderer is anchored to the
    /// first decoded frame's as-shot metadata, which is uniform across a shoot
    /// — and where it is NOT (a camera that moved its own white balance
    /// mid-run), a declared anchor takes the question away from the reference
    /// entirely: the balance happens in the converter, per source frame, and
    /// the matrix this renderer holds is an identity.
    ///
    /// `lock` — the project's committed framing lock, when the blend applies
    /// it — moves each SOURCE frame back onto the reference framing inside
    /// the decode (before the accumulator, where a knock would otherwise
    /// ghost every edge of its window). Rotation is not composed here: a
    /// blend levels each OUTPUT frame once, in the stacker's frame hook.
    static func blendSupport(
        grade: PhotoGrade, lock: FramingLock? = nil,
        /// Where each source frame sits in the shoot, 0…1. A keyframed white
        /// is a function of position, and it is applied at DECODE — per
        /// source frame, inside the converter — so unlike the offsets, which
        /// ride the ladder per output frame, it has to be looked up here by
        /// the one thing the decode closure is handed: the file.
        sourcePositions: [URL: Double] = [:]
    ) throws
        -> (decode: (URL) throws -> MTLTexture,
            hook: (MTLTexture, MTLCommandBuffer, Double) throws -> MTLTexture) {
        guard let decoder = linearDecoder, let engine = gradeEngine else {
            throw GradeError.renderFailed
        }
        final class RendererBox {
            var renderer: GradeRenderer?
            /// The step of the position ladder the renderer is currently
            /// staged on, so a keyframed blend recomputes its tone LUT a few
            /// hundred times across a shoot rather than once per output frame.
            var step = -1
        }
        let box = RendererBox()
        // Read once, not per frame: a shoot must not change decode path halfway
        // through because somebody opened Settings while a blend was running.
        //
        // A keyframed grade is forced back to the default path. `.cirawFilter`
        // bakes white balance at DECODE time, and this path decodes each source
        // frame exactly once while the renderer re-stages across the clip — so
        // a keyframed temperature ramp would be silently flattened to whatever
        // the base recipe said. Losing the ramp is worse than losing the
        // comparison, and the single-frame editor still exercises the path.
        var path = RenderVariantRegistry.current.axes.decodePath
        // A declared anchor is exempt: it is resolved per source frame in the
        // decode below, so it survives this path rather than being flattened by
        // it — the very thing the demotion exists to prevent.
        if path == .cirawFilter, grade.isKeyframed, !grade.hasDeclaredWhiteBalance {
            path = .bradfordAdaptation
            MediaWorkQueue.note(
                "blend: keyframed grade — decoding via \(path.rawValue) "
                + "(\(RawDecodePath.cirawFilter.rawValue) bakes white balance at decode time)")
        }
        let decode: (URL) throws -> MTLTexture = { url in
            // The declared white is per SOURCE frame, not per output frame, and
            // it is applied inside the converter — so unlike the offsets, which
            // ride the ladder in the hook below, it has to be resolved here,
            // for this file. A fixed white answers the same for every frame; a
            // smoothed one walks its corrected curve.
            var recipe = grade.recipe
            let declared = sourcePositions[url].flatMap(grade.declaredWhite(at:))
                ?? grade.whiteBalance.declared(forFile: url.lastPathComponent)
            if let declared {
                recipe.declaredKelvin = declared.kelvin
                recipe.declaredTint = declared.tint
            } else {
                recipe.declaredKelvin = nil
                recipe.declaredTint = nil
            }
            let frame = try decoder.decode(
                url: url, path: path, recipe: recipe,
                transform: lock.map { lock in { lock.levelled($0, name: url.lastPathComponent) } })
            if box.renderer == nil {
                box.renderer = engine.makeRenderer(recipe, reference: frame.reference())
                box.step = 0
            }
            return frame.texture
        }
        let hook: (MTLTexture, MTLCommandBuffer, Double) throws
            -> MTLTexture = { texture, commandBuffer, position in
            guard let renderer = box.renderer else { return texture }
            if grade.isKeyframed {
                let step = Int((min(max(position, 0), 1) * Double(gradeLadderSteps)).rounded())
                if step != box.step {
                    box.step = step
                    renderer.restage(grade.recipe(at: Double(step) / Double(gradeLadderSteps)))
                }
            }
            return try renderer.encode(from: texture, commandBuffer: commandBuffer)
        }
        return (decode, hook)
    }

    /// How finely a keyframed grade is sampled across a clip when it is baked.
    ///
    /// A grade that moves has to be re-staged as the render walks the source,
    /// and every re-stage recomputes a tone LUT. 512 steps is finer than any
    /// ease is visible at — a two-hour shoot changes look every 15 seconds of
    /// capture — and bounds the CPU cost of a bake at 512 LUTs however many
    /// thousand frames the shoot has.
    static let gradeLadderSteps = 512

    /// Renders `url` through `preset` and `adjustments` at full resolution and
    /// writes it to a temporary JPEG, returning that file's URL for a Photos
    /// export. The caller owns the temp file and should delete it when done.
    static func renderJPEG(
        url: URL,
        preset: PhotoPreset,
        adjustments: PhotoAdjustments = .neutral,
        quality: CGFloat = 0.95
    ) throws -> URL {
        guard let cgImage = render(
            url: url, preset: preset, adjustments: adjustments, maxDimension: nil) else {
            throw GradeError.renderFailed
        }
        return try writeJPEG(cgImage, carryingMetadataFrom: url, quality: quality)
    }

    /// Writes a rendered picture to a temporary JPEG for a Photos export,
    /// carrying the source's EXIF, GPS fix and camera identity — the
    /// writing half of `renderJPEG`, for a picture composed elsewhere (the
    /// finished picture with its text and masks, 2026-10-04). The caller
    /// owns the temp file.
    static func writeJPEG(_ cgImage: CGImage, carryingMetadataFrom url: URL, quality: CGFloat = 0.95) throws -> URL {
        let destinationURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("graded-\(UUID().uuidString).jpg")
        guard let destination = CGImageDestinationCreateWithURL(
            destinationURL as CFURL, UTType.jpeg.identifier as CFString, 1, nil
        ) else {
            throw GradeError.renderFailed
        }
        var options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
            // `render` decodes through `ImageStacker.loadImage`, which bakes the
            // source orientation into the pixels; declare "up" so viewers don't
            // rotate again.
            kCGImagePropertyOrientation: 1,
        ]
        // A graded copy is still the same photograph, so it keeps the source's
        // EXIF, GPS fix and camera identity. A CGImageDestination copies nothing
        // from the source on its own: without this the JPEG handed to Photos has
        // no capture time and no location.
        if var metadata = ImageExporter.carryoverMetadata(from: url) {
            if var exif = metadata[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                // The source's recorded dimensions describe it before the
                // orientation bake, which transposes them for a 90° rotation.
                exif.removeValue(forKey: kCGImagePropertyExifPixelXDimension)
                exif.removeValue(forKey: kCGImagePropertyExifPixelYDimension)
                metadata[kCGImagePropertyExifDictionary] = exif
            }
            for (key, value) in metadata { options[key] = value }
        }
        CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw GradeError.renderFailed
        }
        return destinationURL
    }

    enum GradeError: LocalizedError {
        case renderFailed
        var errorDescription: String? { "Couldn't render the colour grade." }
    }

    private static func cacheKey(
        url: URL,
        preset: PhotoPreset,
        adjustments: PhotoAdjustments,
        whiteBalance: WhiteBalanceTrack,
        maxDimension: CGFloat?,
        cropped: Bool
    ) -> NSString {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate?.timeIntervalSince1970 ?? 0
        let size = maxDimension.map { String(Int($0)) } ?? "full"
        // The engine version is in the key so cached renders self-invalidate
        // whenever the engine's math changes — and the decode path is in it for
        // the same reason: flipping the toggle changes the pixels, so a cached
        // render from the previous path must not survive the switch. The crop
        // itself is in `adjustments.cacheToken`; whether it was CUT is not, so
        // the editor's uncropped frame and the hero's cropped one of the same
        // grade are two entries. Marked only when a crop was actually taken
        // off, so every key an uncropped project made before is the key it
        // makes now.
        let cut = cropped && adjustments.hasCrop ? "|cut" : ""
        // The project's quarter turns (2026-09-24): the file is untouched by
        // Rotate 90°, so its path and date can't tell a turned picture apart.
        let turn = ProjectOrientation.shared.keySuffix(for: url)
        return "e\(GradeRecipe.engineVersion)|\(RawDecodePath.current.rawValue)|\(url.path)|\(modified)|\(preset.rawValue)|\(adjustments.cacheToken)\(whiteBalance.cacheToken)|\(size)\(cut)\(turn)" as NSString
    }
}

/// "Capture Flat": a low-contrast, log-ish grade baked into JPEG stills at
/// save time, giving more grading latitude in post. Reuses `PhotoPreset`'s
/// Core Image parametric filters — lifted shadows, pulled highlights, reduced
/// saturation and contrast. (Video captures flatness a different way, via
/// Apple Log at the sensor; this covers the JPEG still path.)
enum FlatCapture {
    /// The original single key: one Capture Flat for the whole app. Retained as
    /// the seed every scope inherits from (so an existing install keeps its
    /// choice) and as the read-time fallback for a scope nobody has written
    /// yet. The capture paths read a *scope*, never this.
    static let storageKey = "capture.captureFlat"

    /// What "Flat" means depends entirely on what is being captured, and the
    /// two answers are independent choices:
    ///
    /// - **Video** switches the sensor into Apple Log (or bakes `VideoFlatten`
    ///   in on hardware without it). That is a different format and a very
    ///   different file — armed by accident it is simply the wrong deliverable.
    /// - **Photo / Interval** get a low-saturation, low-contrast JPEG profile
    ///   applied at save time. Nothing about the capture changes.
    ///
    /// Flat on for stills and off for video is a routine setup, so one global
    /// bool could not express it. Photo and Interval share a scope — same
    /// format, same grade — exactly as `ResolutionPreferences.Domain` does.
    enum Scope: String, CaseIterable {
        case stills
        case video
    }

    static func scope(for mode: CaptureMode) -> Scope {
        mode == .video ? .video : .stills
    }

    static func storageKey(for scope: Scope) -> String {
        "captureSettings.\(scope.rawValue).flatEnabled"
    }

    /// One scope's toggle, falling back to the pre-scope global for a scope
    /// that has never been written. Belt-and-braces alongside
    /// `migrateIfNeeded()`, which seeds the same value eagerly — `@AppStorage`
    /// cannot fall back to another key, so the seed is what the *toggle* needs
    /// and this is what every non-view reader gets for free.
    static func isEnabled(_ scope: Scope, in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: storageKey(for: scope)) as? Bool
            ?? defaults.bool(forKey: storageKey)
    }

    private static let migrationKey = "captureSettings.flatEnabled.migrated"

    /// Seed both scopes from the single global toggle, once. An upgrading user
    /// who shot flat keeps shooting flat on both sides until they say
    /// otherwise; from then on the two move independently. Idempotent, and it
    /// never overwrites a scope that already holds a value.
    static func migrateIfNeeded(_ defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: migrationKey) else { return }
        let legacy = defaults.bool(forKey: storageKey)
        for scope in Scope.allCases where defaults.object(forKey: storageKey(for: scope)) == nil {
            defaults.set(legacy, forKey: storageKey(for: scope))
        }
        defaults.set(true, forKey: migrationKey)
    }

    /// GPU-backed and thread-safe; the capture delegate runs off the main queue.
    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    /// The flat grade: pull highlights (~-0.2), lift shadows (~+0.15), and
    /// desaturate/soften contrast so the file holds more room for a later grade.
    static func apply(to image: CIImage) -> CIImage {
        var out = PhotoPreset.highlightShadow(image, highlight: 0.80, shadow: 0.15)
        out = PhotoPreset.colorControls(out, saturation: 0.80, contrast: 0.90)
        return out
    }

    /// The grade applied to a full-precision image — the live-blend path's
    /// half-float window mean — quantized to 8 bits exactly once, here at the
    /// render. Same filters as `write(jpegData:)`, so the photo-output path
    /// and the blended path deliver one look; the difference is what the
    /// curve gets to work with (the window's real tonal depth versus an
    /// already-encoded 8-bit JPEG). Returns nil on any CoreImage failure so
    /// the caller can fall back to writing the ungraded mean.
    static func flatten(_ image: CGImage) -> CGImage? {
        let output = apply(to: CIImage(cgImage: image))
        guard output.extent.width > 0, output.extent.height > 0 else { return nil }
        return context.createCGImage(output, from: output.extent)
    }

    /// Renders `jpegData` through the flat grade and writes a JPEG to `url`,
    /// baking in the source orientation and carrying an optional GPS dictionary.
    /// Returns false if any step fails so the caller can fall back to writing the
    /// original bytes untouched.
    ///
    /// The camera's own metadata rides along: until 2026-09-11 the re-encode
    /// wrote orientation and GPS and nothing else, so every flat capture lost
    /// its lens, focal length, ISO and shutter — a whole field test's worth of
    /// stills that could not say which lens took them. EXIF, TIFF, ExifAux and
    /// the Apple maker note are copied from the source; only the orientation
    /// (now baked into the pixels) and the EXIF pixel dimensions (which the
    /// bake may have swapped) are restated.
    /// `type` is what to write: the still's own format — JPEG, or HEIC for a
    /// HEIC run or a Scanner sibling (2026-09-27; it was always JPEG).
    static func write(jpegData: Data, to url: URL, gps: Any?, as type: UTType = .jpeg, quality: CGFloat = 0.95) -> Bool {
        guard let image = CIImage(data: jpegData, options: [.applyOrientationProperty: true]) else {
            return false
        }
        let output = apply(to: image)
        guard output.extent.width > 0, output.extent.height > 0,
              let cgImage = context.createCGImage(output, from: output.extent),
              let destination = CGImageDestinationCreateWithURL(
                url as CFURL, type.identifier as CFString, 1, nil) else {
            return false
        }
        var properties: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: quality,
            // Orientation is baked into the pixels; declare "up" so viewers
            // don't rotate again.
            kCGImagePropertyOrientation: 1,
        ]
        if let source = CGImageSourceCreateWithData(jpegData as CFData, nil),
           let sourceProperties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
            if var exif = sourceProperties[kCGImagePropertyExifDictionary] as? [CFString: Any] {
                exif[kCGImagePropertyExifPixelXDimension] = cgImage.width
                exif[kCGImagePropertyExifPixelYDimension] = cgImage.height
                properties[kCGImagePropertyExifDictionary] = exif
            }
            if var tiff = sourceProperties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
                tiff[kCGImagePropertyTIFFOrientation] = 1
                properties[kCGImagePropertyTIFFDictionary] = tiff
            }
            if let aux = sourceProperties[kCGImagePropertyExifAuxDictionary] {
                properties[kCGImagePropertyExifAuxDictionary] = aux
            }
            if let maker = sourceProperties[kCGImagePropertyMakerAppleDictionary] {
                properties[kCGImagePropertyMakerAppleDictionary] = maker
            }
        }
        if let gps { properties[kCGImagePropertyGPSDictionary] = gps }
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }
}

/// "Capture Flat" for video on devices without Apple Log support. Apple Log is a
/// sensor-level colour space available only on iPhone 15 Pro and newer; on every
/// other device we bake the same flat grade as the JPEG still path
/// (`FlatCapture.apply`) into the recorded movie with an `AVVideoComposition`
/// that runs each frame through Core Image at export time. It re-encodes the
/// file (ProRes falls back to H.264/HEVC), which is the accepted trade for
/// giving non-Log hardware the flat profile.
enum VideoFlatten {
    /// GPU-backed and thread-safe; the export runs off the session queue.
    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    /// Re-encodes the movie at `sourceURL` through the flat grade, writing the
    /// result over the original. Blocks the calling queue until the export
    /// finishes. Returns false (leaving the original untouched) if any step
    /// fails, so recording still yields a usable, if ungraded, file.
    static func flattenInPlace(_ sourceURL: URL) -> Bool {
        let asset = AVURLAsset(url: sourceURL)

        let composition = AVMutableVideoComposition(asset: asset) { request in
            let flat = FlatCapture.apply(to: request.sourceImage)
                .cropped(to: request.sourceImage.extent)
            request.finish(with: flat, context: context)
        }

        guard let export = AVAssetExportSession(
            asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            return false
        }

        let tempURL = sourceURL.deletingLastPathComponent()
            .appendingPathComponent("flat-" + sourceURL.lastPathComponent)
        try? FileManager.default.removeItem(at: tempURL)

        export.videoComposition = composition
        export.outputURL = tempURL
        export.outputFileType = .mov
        export.shouldOptimizeForNetworkUse = true

        let semaphore = DispatchSemaphore(value: 0)
        export.exportAsynchronously { semaphore.signal() }
        semaphore.wait()

        guard export.status == .completed else {
            try? FileManager.default.removeItem(at: tempURL)
            return false
        }

        do {
            _ = try FileManager.default.replaceItemAt(sourceURL, withItemAt: tempURL)
            return true
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            return false
        }
    }
}
