import Foundation
import Metal
import simd

/// Compiled pipelines for the tone engine — the grading counterpart of
/// `BlendCore`, built the same way (runtime compile of shipped source).
/// Immutable after init, safe to share.
final class GradeCore: @unchecked Sendable {
    let device: MTLDevice
    let gradeTonePipeline: MTLComputePipelineState
    let basePrepPipeline: MTLComputePipelineState
    let blurHorizontalPipeline: MTLComputePipelineState
    let blurVerticalPipeline: MTLComputePipelineState
    let guidedABPipeline: MTLComputePipelineState
    let guidedResolvePipeline: MTLComputePipelineState
    let detailLumaPipeline: MTLComputePipelineState
    let textureApplyPipeline: MTLComputePipelineState
    let sharpenPipeline: MTLComputePipelineState
    let lumaNoisePipeline: MTLComputePipelineState
    let chromaNoisePipeline: MTLComputePipelineState
    let blurHorizontal4Pipeline: MTLComputePipelineState
    let blurVertical4Pipeline: MTLComputePipelineState
    let vignettePipeline: MTLComputePipelineState
    let ditherPipeline: MTLComputePipelineState

    init(device: MTLDevice? = nil) throws {
        guard let device = device ?? MTLCreateSystemDefaultDevice() else {
            throw LapseError.metalUnavailable
        }
        self.device = device
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: GradeKernelSource.source, options: nil)
        } catch {
            throw LapseError.gpuSetupFailed("grade kernel compilation failed: \(error.localizedDescription)")
        }
        func pipeline(_ name: String) throws -> MTLComputePipelineState {
            guard let function = library.makeFunction(name: name) else {
                throw LapseError.gpuSetupFailed("missing grade kernel \(name)")
            }
            return try device.makeComputePipelineState(function: function)
        }
        self.gradeTonePipeline = try pipeline("gradeTone")
        self.basePrepPipeline = try pipeline("basePrep")
        self.blurHorizontalPipeline = try pipeline("blurHorizontal2")
        self.blurVerticalPipeline = try pipeline("blurVertical2")
        self.guidedABPipeline = try pipeline("guidedAB")
        self.guidedResolvePipeline = try pipeline("guidedResolve")
        self.detailLumaPipeline = try pipeline("detailLuma")
        self.textureApplyPipeline = try pipeline("applyTexture")
        self.sharpenPipeline = try pipeline("applySharpen")
        self.lumaNoisePipeline = try pipeline("applyLumaNoise")
        self.chromaNoisePipeline = try pipeline("applyChromaNR")
        self.blurHorizontal4Pipeline = try pipeline("blurHorizontal4")
        self.blurVertical4Pipeline = try pipeline("blurVertical4")
        self.vignettePipeline = try pipeline("applyVignette")
        self.ditherPipeline = try pipeline("finalizeDither")
    }

    func dispatch(_ pipeline: MTLComputePipelineState, encoder: MTLComputeCommandEncoder, width: Int, height: Int) {
        encoder.setComputePipelineState(pipeline)
        let w = pipeline.threadExecutionWidth
        let h = max(1, pipeline.maxTotalThreadsPerThreadgroup / w)
        let threadsPerGroup = MTLSize(width: w, height: h, depth: 1)
        let groups = MTLSize(width: (width + w - 1) / w, height: (height + h - 1) / h, depth: 1)
        encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: threadsPerGroup)
    }
}

/// The tone engine. Make one per device and reuse it; renderers are cheap
/// (a LUT and a handful of coefficients) and made per recipe.
public final class GradeEngine {
    public let device: MTLDevice
    let core: GradeCore
    let commandQueue: MTLCommandQueue

    public init(device: MTLDevice? = nil) throws {
        let core = try GradeCore(device: device)
        self.core = core
        self.device = core.device
        guard let queue = core.device.makeCommandQueue() else {
            throw LapseError.gpuSetupFailed("could not create a grade command queue")
        }
        self.commandQueue = queue
    }

    public func makeRenderer(_ recipe: GradeRecipe, reference: GradeReference) -> GradeRenderer {
        GradeRenderer(core: core, commandQueue: commandQueue, recipe: recipe, reference: reference)
    }
}

/// One recipe, ready to render. Holds the precomputed LUT/coefficients and a
/// set of reusable scratch textures — reuse one renderer across a whole blend.
/// Not thread-safe; drive it from a single worker.
public final class GradeRenderer {
    /// Mirror of the Metal `GradeParams` struct — layouts must match.
    private struct GPUGradeParams {
        var wb: simd_float3x3
        var wbNeutral: SIMD3<Float>
        var exposureGain: Float
        var kneeK: Float
        var recoveryStrength: Float
        var desatFloor: Float
        var clipDesat: Float
        var saturationGain: Float
        var vibranceCoeff: Float
        var lutEndSlope: Float
        var lutSize: UInt32
        var shadowEV: Float
        var highlightEV: Float
        var clarityGain: Float
        var blacksLift: Float
        var usesBase: UInt32
        var chromaProtect: UInt32
        var colorNoise: Float
    }

    private struct GPUBlurParams {
        var sigma: Float
        var radius: Int32
    }

    private struct GPUGuidedParams {
        var epsilon: Float
    }

    private struct GPUDitherParams {
        var amplitude: Float
        var seed: UInt32
    }

    private struct GPUDetailParams {
        var amount: Float
        var tau: Float
        var sigma: Float
        var mask: Float = 0
        var radius: Int32
    }

    /// Mirror of the Metal `ColorNoiseParams` struct — layouts must match.
    private struct GPUColorNoiseParams {
        var amount: Float
        var radius: Int32
    }

    /// Mirror of the Metal `VignetteParams` struct — layouts must match: two
    /// floats then two float2s, 24 bytes, the float2s 8-aligned on both
    /// sides.
    private struct GPUVignetteParams {
        var strength: Float
        var midpoint: Float
        var frameOrigin: SIMD2<Float>
        var frameSize: SIMD2<Float>
    }

    private let core: GradeCore
    private let commandQueue: MTLCommandQueue
    public private(set) var recipe: GradeRecipe
    public private(set) var reference: GradeReference

    private var params: GPUGradeParams
    private var lut: [Float]

    // Scratch, reused across frames; reallocated when the size changes.
    private var scratchA: MTLTexture?
    private var scratchB: MTLTexture?
    private var quarter: MTLTexture?
    private var quarterBlur: MTLTexture?
    private var momentsA: MTLTexture?
    private var momentsB: MTLTexture?
    private var baseTexture: MTLTexture?
    private var halfLumaA: MTLTexture?
    private var halfLumaB: MTLTexture?
    private var scratchWidth = 0
    private var scratchHeight = 0

    init(core: GradeCore, commandQueue: MTLCommandQueue, recipe: GradeRecipe, reference: GradeReference) {
        self.core = core
        self.commandQueue = commandQueue
        self.recipe = recipe
        self.reference = reference
        (self.lut, self.params) = Self.staged(recipe: recipe, reference: reference)
    }

    /// The recipe-dependent state — the tone LUT and the kernel coefficients
    /// — built in exactly one place, so the reference's `displayReferred`
    /// gate cannot be dropped by one of the three paths that stage a renderer.
    private static func staged(
        recipe: GradeRecipe, reference: GradeReference
    ) -> (lut: [Float], params: GPUGradeParams) {
        let lut = ToneMath.toneLUT(for: recipe, displayReferred: reference.displayReferred)
        return (lut, gpuParams(recipe: recipe, reference: reference, lut: lut))
    }

    /// Points this renderer at a different recipe, keeping its scratch
    /// textures.
    ///
    /// For a grade that changes across a clip: a keyframed blend needs a new
    /// recipe every few output frames, and building a fresh renderer for each
    /// would throw away — and immediately reallocate — every scratch texture
    /// the pass owns. Only the LUT and the coefficients actually depend on the
    /// recipe, and both are cheap CPU work.
    public func restage(_ recipe: GradeRecipe) {
        guard recipe != self.recipe else { return }
        self.recipe = recipe
        (lut, params) = Self.staged(recipe: recipe, reference: reference)
    }

    /// `restage` for a caller that also moves to a different frame: the
    /// preview path re-uses one renderer across frames, and the reference —
    /// as-shot illuminant, long edge, decode path — travels with the frame.
    /// Scratch depends only on texture size, so it survives the swap.
    public func restage(_ recipe: GradeRecipe, reference: GradeReference) {
        guard recipe != self.recipe || reference != self.reference else { return }
        self.recipe = recipe
        self.reference = reference
        (lut, params) = Self.staged(recipe: recipe, reference: reference)
    }

    private static func gpuParams(
        recipe: GradeRecipe, reference: GradeReference, lut: [Float]
    ) -> GPUGradeParams {
        let recovery = max(-recipe.highlights, 0)
        // The neutral roll-off and desaturation floor are the raw base look;
        // a display-referred source gets only what the user asked for.
        let strength = reference.displayReferred ? recovery : max(recovery, ToneMath.recoveryBase)
        let endSlope = (lut[lut.count - 1] - lut[lut.count - 2]) * Float(lut.count - 1)
        let usesBase = recipe.shadows != 0 || recipe.highlights != 0 || recipe.clarity != 0
        let highlightAmp = recipe.highlights >= 0
            ? ToneMath.highlightLiftEV : ToneMath.highlightCutEV
        // Which matrix — and whether there is one at all — is the decode path's
        // decision; `.cirawFilter` already balanced the pixels inside the raw
        // converter and gets identity here.
        let wb = ToneMath.wbMatrix(
            forDNG: reference.sourceURL, recipe: recipe,
            reference: reference, path: reference.decodePath)
        let white = wb * SIMD3<Float>(repeating: 1)
        let wbNeutral = white / max(simd_dot(white, ToneMath.lumaWeights), 1e-6)
        return GPUGradeParams(
            wb: wb,
            wbNeutral: wbNeutral,
            exposureGain: exp2(recipe.exposure),
            kneeK: 0.95 - 0.6 * recovery,
            recoveryStrength: strength,
            desatFloor: reference.displayReferred ? 0 : ToneMath.desatStrength * ToneMath.recoveryBase,
            clipDesat: ToneMath.desatStrength * recovery,
            saturationGain: 1 + ToneMath.saturationStrength * recipe.saturation,
            vibranceCoeff: ToneMath.vibranceStrength * recipe.vibrance,
            lutEndSlope: endSlope,
            lutSize: UInt32(lut.count),
            shadowEV: ToneMath.shadowLocalEV * recipe.shadows,
            highlightEV: highlightAmp * recipe.highlights,
            clarityGain: ToneMath.clarityDetailGain * recipe.clarity,
            blacksLift: max(recipe.blacks, 0),
            usesBase: usesBase ? 1 : 0,
            chromaProtect: (recipe.shadows > 0 || recipe.blacks > 0) ? 1 : 0,
            colorNoise: ToneMath.colorNoiseStrength * recipe.colorNoiseReduction)
    }

    /// Encodes the whole grade into `commandBuffer` and returns the output
    /// texture (renderer-owned scratch, valid until the next `encode` call).
    /// Input: linear Display P3, rgba16Float — scene-linear with headroom for
    /// a raw decode, display-linear [0,1] for a `reference.displayReferred`
    /// frame, which neutral hands back unchanged. Output: display-referred
    /// [0,1] linear, same primaries, rgba16Float.
    ///
    /// `ditherFor8Bit` adds one TPDF pass at a 1/255 amplitude — pass true
    /// when the destination quantises to 8 bits (preview CGImages, JPEG
    /// export). The blend path dithers in its own encode kernel and must
    /// leave this off.
    public func encode(
        from source: MTLTexture, commandBuffer: MTLCommandBuffer, ditherFor8Bit: Bool = false
    ) throws -> MTLTexture {
        try ensureScratch(width: source.width, height: source.height)
        guard let scratchA, let scratchB, let quarter, let momentsA, let momentsB, let baseTexture else {
            throw LapseError.gpuSetupFailed("grade scratch unavailable")
        }

        // How far the spatial passes reach, relative to this texture.
        //
        // Every footprint below is a fraction of the picture's longest edge, so
        // a preview and its export smooth and sharpen the same picture. That
        // works while the texture *is* the picture. It stops working the moment
        // a caller grades a crop of one — the editor's 1:1 view and its detail
        // loupe both do — because a 560 px patch would then get a 560 px
        // picture's footprints and lie about the noise reduction it is there to
        // show. `reference.longEdge` is the whole picture's edge, so the ratio
        // below puts the crop back on the finished frame's scale. Unset (0) —
        // every whole-frame caller and every test — leaves the arithmetic
        // exactly as it was.
        let footprintScale = reference.longEdge > 0
            ? Float(reference.longEdge) / Float(max(source.width, source.height))
            : 1

        let usesBase = params.usesBase != 0
        let needsQuarter = usesBase || params.chromaProtect != 0 || params.colorNoise > 0
        var gradeParams = params

        if needsQuarter {
            guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
                throw LapseError.gpuSetupFailed("could not encode the base prep pass")
            }
            encoder.setTexture(source, index: 0)
            encoder.setTexture(quarter, index: 1)
            encoder.setTexture(momentsA, index: 2)
            encoder.setBytes(&gradeParams, length: MemoryLayout<GPUGradeParams>.stride, index: 0)
            core.dispatch(core.basePrepPipeline, encoder: encoder, width: quarter.width, height: quarter.height)
            encoder.endEncoding()
        }

        if usesBase {
            // Guided filter over the quarter-res log-luma: Gaussian means of
            // the moments, coefficients, Gaussian means of the coefficients,
            // resolve. Sigma follows the image so a preview and an export get
            // the same look.
            let longEdge = Float(max(quarter.width, quarter.height))
            let sigma = max(longEdge * 0.025 * footprintScale, 1)
            var blurParams = GPUBlurParams(
                sigma: sigma,
                radius: Int32(min(max(Int(sigma * 2.5), 1), 128)))
            var guidedParams = GPUGuidedParams(epsilon: ToneMath.guidedFilterEpsilon)

            func blurPair(from: MTLTexture, via: MTLTexture) throws {
                guard let horizontal = commandBuffer.makeComputeCommandEncoder() else {
                    throw LapseError.gpuSetupFailed("could not encode the base blur")
                }
                horizontal.setTexture(from, index: 0)
                horizontal.setTexture(via, index: 1)
                horizontal.setBytes(&blurParams, length: MemoryLayout<GPUBlurParams>.stride, index: 0)
                core.dispatch(core.blurHorizontalPipeline, encoder: horizontal, width: from.width, height: from.height)
                horizontal.endEncoding()

                guard let vertical = commandBuffer.makeComputeCommandEncoder() else {
                    throw LapseError.gpuSetupFailed("could not encode the base blur")
                }
                vertical.setTexture(via, index: 0)
                vertical.setTexture(from, index: 1)
                vertical.setBytes(&blurParams, length: MemoryLayout<GPUBlurParams>.stride, index: 0)
                core.dispatch(core.blurVerticalPipeline, encoder: vertical, width: from.width, height: from.height)
                vertical.endEncoding()
            }

            try blurPair(from: momentsA, via: momentsB)   // momentsA = blurred moments

            guard let abEncoder = commandBuffer.makeComputeCommandEncoder() else {
                throw LapseError.gpuSetupFailed("could not encode the guided coefficients")
            }
            abEncoder.setTexture(momentsA, index: 0)
            abEncoder.setTexture(momentsB, index: 1)
            abEncoder.setBytes(&guidedParams, length: MemoryLayout<GPUGuidedParams>.stride, index: 0)
            core.dispatch(core.guidedABPipeline, encoder: abEncoder, width: momentsA.width, height: momentsA.height)
            abEncoder.endEncoding()

            try blurPair(from: momentsB, via: momentsA)   // momentsB = blurred coefficients

            guard let resolveEncoder = commandBuffer.makeComputeCommandEncoder() else {
                throw LapseError.gpuSetupFailed("could not encode the base resolve")
            }
            resolveEncoder.setTexture(momentsB, index: 0)
            resolveEncoder.setTexture(quarter, index: 1)
            resolveEncoder.setTexture(baseTexture, index: 2)
            core.dispatch(core.guidedResolvePipeline, encoder: resolveEncoder, width: baseTexture.width, height: baseTexture.height)
            resolveEncoder.endEncoding()
        }

        if params.colorNoise > 0, let quarterBlur {
            // Widen the neighbourhood chroma with the slider — after the
            // guided resolve (which needs the unblurred log-luma) and before
            // the tone pass samples it.
            let sigma = 1 + ToneMath.colorNoiseBlurSigmaMax * recipe.colorNoiseReduction
            var blurParams = GPUBlurParams(
                sigma: sigma,
                radius: Int32(min(max(Int(sigma * 2.5), 1), 128)))
            guard let horizontal = commandBuffer.makeComputeCommandEncoder() else {
                throw LapseError.gpuSetupFailed("could not encode the chroma blur")
            }
            horizontal.setTexture(quarter, index: 0)
            horizontal.setTexture(quarterBlur, index: 1)
            horizontal.setBytes(&blurParams, length: MemoryLayout<GPUBlurParams>.stride, index: 0)
            core.dispatch(core.blurHorizontal4Pipeline, encoder: horizontal, width: quarter.width, height: quarter.height)
            horizontal.endEncoding()

            guard let vertical = commandBuffer.makeComputeCommandEncoder() else {
                throw LapseError.gpuSetupFailed("could not encode the chroma blur")
            }
            vertical.setTexture(quarterBlur, index: 0)
            vertical.setTexture(quarter, index: 1)
            vertical.setBytes(&blurParams, length: MemoryLayout<GPUBlurParams>.stride, index: 0)
            core.dispatch(core.blurVertical4Pipeline, encoder: vertical, width: quarter.width, height: quarter.height)
            vertical.endEncoding()
        }

        guard let toneEncoder = commandBuffer.makeComputeCommandEncoder() else {
            throw LapseError.gpuSetupFailed("could not encode the tone pass")
        }
        toneEncoder.setTexture(source, index: 0)
        toneEncoder.setTexture(scratchA, index: 1)
        toneEncoder.setTexture(baseTexture, index: 2)
        toneEncoder.setTexture(quarter, index: 3)
        toneEncoder.setBytes(&gradeParams, length: MemoryLayout<GPUGradeParams>.stride, index: 0)
        lut.withUnsafeBufferPointer { buffer in
            toneEncoder.setBytes(buffer.baseAddress!, length: buffer.count * MemoryLayout<Float>.stride, index: 1)
        }
        core.dispatch(core.gradeTonePipeline, encoder: toneEncoder, width: source.width, height: source.height)
        toneEncoder.endEncoding()
        var current = scratchA
        var spare = scratchB

        if recipe.noiseReduction > 0 {
            // Luma NR runs before texture and sharpen, so neither amplifies
            // the grain it is meant to remove. The footprint is anchored to
            // the reference long edge and scaled to this render, so a preview
            // and its export smooth the same picture — here it sets the width
            // of the frequency split's base layer rather than a blur radius.
            // `tau` carries the Detail sub-slider through raw: the kernel's
            // soft threshold owns the mapping into encoded luma, so there is
            // no range gate left to pre-scale.
            let longEdge = Float(max(source.width, source.height))
            let scale = longEdge * footprintScale / ToneMath.noiseReferenceLongEdge
            let sigma = max(ToneMath.noiseSpatialSigma * scale, ToneMath.noiseSpatialSigmaFloor)
            let radius = min(max(Int((Float(ToneMath.noiseSpatialRadius) * scale).rounded()), 1), 6)
            var noiseParams = GPUDetailParams(
                amount: recipe.noiseReduction,
                tau: min(max(recipe.noiseDetail, 0), 1),
                sigma: sigma,
                radius: Int32(radius))
            guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
                throw LapseError.gpuSetupFailed("could not encode the noise pass")
            }
            encoder.setTexture(current, index: 0)
            encoder.setTexture(spare, index: 1)
            encoder.setBytes(&noiseParams, length: MemoryLayout<GPUDetailParams>.stride, index: 0)
            core.dispatch(core.lumaNoisePipeline, encoder: encoder, width: source.width, height: source.height)
            encoder.endEncoding()
            swap(&current, &spare)
        }

        if recipe.colorNoise > 0 {
            // Chroma NR sits beside luma NR and ahead of texture/sharpen: both
            // of those are luma-only, so the order between them is free, and
            // keeping the two noise passes together means the picture the
            // detail band sees is already denoised. Same reference-anchored
            // scaling as luma NR — the footprint is a fraction of the finished
            // frame, not of whatever crop this call happens to be grading —
            // with a floor of 2 (a 5×5 window, the smallest that averages
            // anything on a thumbnail) and a ceiling that keeps the O(r²) tap
            // count sane on the largest sensors.
            let longEdge = Float(max(source.width, source.height))
            let scale = longEdge * footprintScale / ToneMath.noiseReferenceLongEdge
            let radius = min(
                max(Int((ToneMath.chromaNoiseSpatialRadius * scale).rounded()), 2),
                ToneMath.chromaNoiseRadiusCap)
            var chromaParams = GPUColorNoiseParams(
                amount: min(max(recipe.colorNoise, 0), 1),
                radius: Int32(radius))
            guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
                throw LapseError.gpuSetupFailed("could not encode the chroma noise pass")
            }
            encoder.setTexture(current, index: 0)
            encoder.setTexture(spare, index: 1)
            encoder.setBytes(&chromaParams, length: MemoryLayout<GPUColorNoiseParams>.stride, index: 0)
            core.dispatch(core.chromaNoisePipeline, encoder: encoder, width: source.width, height: source.height)
            encoder.endEncoding()
            swap(&current, &spare)
        }

        if recipe.texture != 0, let halfLumaA, let halfLumaB {
            // Mid-frequency band: blur half-res encoded luma at sigma
            // proportional to the image, then add the tanh-limited residual.
            let halfLong = Float(max(halfLumaA.width, halfLumaA.height))
            let sigma = max(halfLong * ToneMath.textureSigmaFraction * footprintScale, 1)
            var blurParams = GPUBlurParams(
                sigma: sigma,
                radius: Int32(min(max(Int(sigma * 2.5), 1), 128)))
            var textureParams = GPUDetailParams(
                amount: ToneMath.textureStrength * recipe.texture,
                tau: ToneMath.textureTau,
                sigma: sigma,
                radius: blurParams.radius)

            guard let lumaEncoder = commandBuffer.makeComputeCommandEncoder() else {
                throw LapseError.gpuSetupFailed("could not encode the texture luma pass")
            }
            lumaEncoder.setTexture(current, index: 0)
            lumaEncoder.setTexture(halfLumaA, index: 1)
            core.dispatch(core.detailLumaPipeline, encoder: lumaEncoder, width: halfLumaA.width, height: halfLumaA.height)
            lumaEncoder.endEncoding()

            guard let horizontal = commandBuffer.makeComputeCommandEncoder() else {
                throw LapseError.gpuSetupFailed("could not encode the texture blur")
            }
            horizontal.setTexture(halfLumaA, index: 0)
            horizontal.setTexture(halfLumaB, index: 1)
            horizontal.setBytes(&blurParams, length: MemoryLayout<GPUBlurParams>.stride, index: 0)
            core.dispatch(core.blurHorizontalPipeline, encoder: horizontal, width: halfLumaA.width, height: halfLumaA.height)
            horizontal.endEncoding()

            guard let vertical = commandBuffer.makeComputeCommandEncoder() else {
                throw LapseError.gpuSetupFailed("could not encode the texture blur")
            }
            vertical.setTexture(halfLumaB, index: 0)
            vertical.setTexture(halfLumaA, index: 1)
            vertical.setBytes(&blurParams, length: MemoryLayout<GPUBlurParams>.stride, index: 0)
            core.dispatch(core.blurVerticalPipeline, encoder: vertical, width: halfLumaA.width, height: halfLumaA.height)
            vertical.endEncoding()

            guard let applyEncoder = commandBuffer.makeComputeCommandEncoder() else {
                throw LapseError.gpuSetupFailed("could not encode the texture apply")
            }
            applyEncoder.setTexture(current, index: 0)
            applyEncoder.setTexture(halfLumaA, index: 1)
            applyEncoder.setTexture(spare, index: 2)
            applyEncoder.setBytes(&textureParams, length: MemoryLayout<GPUDetailParams>.stride, index: 0)
            core.dispatch(core.textureApplyPipeline, encoder: applyEncoder, width: source.width, height: source.height)
            applyEncoder.endEncoding()
            swap(&current, &spare)
        }

        if recipe.sharpen > 0 {
            // Capture sharpen: inline small-radius unsharp, resolution-anchored
            // so a preview and an export carry the same acutance.
            let longEdge = Float(max(source.width, source.height))
            let sigma = max(longEdge * ToneMath.sharpenSigmaFraction * footprintScale, 0.4)
            var sharpenParams = GPUDetailParams(
                amount: ToneMath.sharpenStrength * recipe.sharpen,
                tau: ToneMath.sharpenTau,
                sigma: sigma,
                mask: min(max(recipe.sharpenMasking, 0), 1),
                radius: Int32(min(max(Int((sigma * 2.5).rounded(.up)), 1), 3)))
            guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
                throw LapseError.gpuSetupFailed("could not encode the sharpen pass")
            }
            encoder.setTexture(current, index: 0)
            encoder.setTexture(spare, index: 1)
            encoder.setBytes(&sharpenParams, length: MemoryLayout<GPUDetailParams>.stride, index: 0)
            core.dispatch(core.sharpenPipeline, encoder: encoder, width: source.width, height: source.height)
            encoder.endEncoding()
            swap(&current, &spare)
        }

        if recipe.vignette != 0 {
            // Signed: the kernel darkens for a positive strength and lightens
            // for a negative one. The 0.85 keeps full travel short of a
            // black (or white) corner.
            // Measured over the whole picture — this texture, unless the
            // caller says it is a piece of one (`GradeReference.frameRect`).
            let frame = reference.frameRect
                ?? CGRect(x: 0, y: 0, width: source.width, height: source.height)
            var vignetteParams = GPUVignetteParams(
                strength: Float(recipe.vignette) * 0.85,
                midpoint: min(max(recipe.vignetteMidpoint, 0), 1),
                frameOrigin: SIMD2(Float(frame.minX), Float(frame.minY)),
                frameSize: SIMD2(Float(frame.width), Float(frame.height)))
            guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
                throw LapseError.gpuSetupFailed("could not encode the vignette pass")
            }
            encoder.setTexture(current, index: 0)
            encoder.setTexture(spare, index: 1)
            encoder.setBytes(&vignetteParams, length: MemoryLayout<GPUVignetteParams>.stride, index: 0)
            core.dispatch(core.vignettePipeline, encoder: encoder, width: source.width, height: source.height)
            encoder.endEncoding()
            swap(&current, &spare)
        }

        if ditherFor8Bit {
            var ditherParams = GPUDitherParams(amplitude: 1.0 / 255.0, seed: 0x9E37)
            guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
                throw LapseError.gpuSetupFailed("could not encode the dither pass")
            }
            encoder.setTexture(current, index: 0)
            encoder.setTexture(spare, index: 1)
            encoder.setBytes(&ditherParams, length: MemoryLayout<GPUDitherParams>.stride, index: 0)
            core.dispatch(core.ditherPipeline, encoder: encoder, width: source.width, height: source.height)
            encoder.endEncoding()
            swap(&current, &spare)
        }

        return current
    }

    /// Convenience for one-shot callers (previews, tests): runs `encode` on
    /// the engine's own queue and blocks until the GPU finishes.
    public func apply(to source: MTLTexture, ditherFor8Bit: Bool = false) throws -> MTLTexture {
        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            throw LapseError.gpuSetupFailed("could not create a grade command buffer")
        }
        let output = try encode(from: source, commandBuffer: commandBuffer, ditherFor8Bit: ditherFor8Bit)
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        if let error = commandBuffer.error {
            throw LapseError.gpuSetupFailed("GPU error: \(error.localizedDescription)")
        }
        return output
    }

    private func ensureScratch(width: Int, height: Int) throws {
        guard width != scratchWidth || height != scratchHeight else { return }
        func make(_ pixelFormat: MTLPixelFormat, _ w: Int, _ h: Int, shared: Bool = false) throws -> MTLTexture {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: pixelFormat, width: w, height: h, mipmapped: false)
            descriptor.usage = [.shaderRead, .shaderWrite]
            descriptor.storageMode = shared ? .shared : .private
            guard let texture = core.device.makeTexture(descriptor: descriptor) else {
                throw LapseError.textureCreationFailed("\(w)x\(h) grade scratch")
            }
            return texture
        }
        // Output scratch is shared so one-shot callers can read results back
        // without an extra blit; the blend path only ever reads it on-GPU.
        scratchA = try make(.rgba16Float, width, height, shared: true)
        scratchB = try make(.rgba16Float, width, height, shared: true)
        // Quarter-res spatial scratch. The moments hold l and l² — l² reaches
        // ~200 and the guided variance is their small difference, so those two
        // are 32-bit float; everything else is fine at half precision.
        let quarterWidth = max(width / 4, 1)
        let quarterHeight = max(height / 4, 1)
        quarter = try make(.rgba16Float, quarterWidth, quarterHeight)
        quarterBlur = try make(.rgba16Float, quarterWidth, quarterHeight)
        momentsA = try make(.rg32Float, quarterWidth, quarterHeight)
        momentsB = try make(.rg32Float, quarterWidth, quarterHeight)
        baseTexture = try make(.r16Float, quarterWidth, quarterHeight)
        // Half-res luma pair for the texture band's separable blur.
        let halfWidth = max(width / 2, 1)
        let halfHeight = max(height / 2, 1)
        halfLumaA = try make(.r16Float, halfWidth, halfHeight)
        halfLumaB = try make(.r16Float, halfWidth, halfHeight)
        scratchWidth = width
        scratchHeight = height
    }
}
