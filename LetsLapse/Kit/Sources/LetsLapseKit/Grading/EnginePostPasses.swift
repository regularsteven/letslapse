import CoreImage
import Foundation

/// The controls that render AFTER the tone engine, over its display-referred
/// output, rather than inside the Metal kernel.
///
/// Today that is Dehaze, the HSL panel and the LUT. The dark-channel prior estimates the haze's colour
/// from the brightest of the picture's darkest patches, which needs the whole
/// frame in one place; and it acts on the rendered picture, the way it does
/// in Lightroom's own pipeline. So it runs here, once, on the image the
/// engine hands back — and every path that renders a recipe (the editor
/// preview, a JPEG export, a stills blend, the CLI) calls this same function
/// after the engine, so the control means one thing everywhere.
///
/// A neutral recipe costs nothing: `apply` hands back the input.
public enum EnginePostPasses {

    /// True when `recipe` asks for anything rendered here — the cheap check
    /// a caller makes before bothering to wrap a texture as a `CIImage`.
    public static func isNeeded(_ recipe: GradeRecipe) -> Bool {
        abs(recipe.dehaze) > 1e-6 || recipe.hasHSL || recipe.hasLUT
    }

    /// `image` with the recipe's post-engine controls applied.
    ///
    /// `dehazeAirlight` and `dehazeLongEdge` are for a piece of a picture —
    /// see `Dehaze.apply`. HSL and the LUT are per-pixel and need nothing
    /// to be applied to a piece; dehaze is the one pass here measured over
    /// the whole frame.
    public static func apply(
        _ image: CIImage, recipe: GradeRecipe, context: CIContext? = nil,
        dehazeAirlight: Double? = nil, dehazeLongEdge: Double? = nil
    ) -> CIImage {
        guard isNeeded(recipe) else { return image }
        var out = image
        if abs(recipe.dehaze) > 1e-6,
           let hazed = Dehaze.apply(
            out, amount: Double(recipe.dehaze), context: context,
            airlight: dehazeAirlight, longEdge: dehazeLongEdge) {
            out = hazed
        }
        // HSL after dehaze: the panel judges colours as the picture shows
        // them, and dehaze has just changed what it shows.
        if let hsl = recipe.hsl, !hsl.isNeutral, let shifted = HSLAdjustments.apply(hsl, to: out) {
            out = shifted
        }
        // The LUT last: a look somebody else made, applied to the finished
        // picture the way its author applied it. A cube the registry cannot
        // find renders as no LUT rather than as nothing — the id is logged
        // by the app when it imports, so a miss here is a store problem.
        if let layer = recipe.lut, layer.isActive, let cube = LUTRegistry.shared.cube(for: layer.id) {
            out = cube.apply(to: out, strength: layer.strength)
        }
        return out
    }
}
