import CoreGraphics
import CoreImage
import Foundation
import LetsLapseKit

/// The fine rotation the Adjust and Guided screens' source-frame previews
/// are levelled by, so a punch or a canvas crop is composed on the picture
/// the render will actually crop — the levelled one — rather than on the
/// raw frame.
///
/// A main-actor lookup rather than a parameter because the previews are
/// drawn by a dozen small views (`WarpPreviewLoader`, `ExactFrameLoader`
/// and their owners), none of which otherwise knows the project; threading
/// one number through all of them to answer "which project is open" is
/// what `AppModel` already exists for. `AppModel` installs the provider
/// once, at launch.
@MainActor
enum AdjustPreviewLevel {
    /// Answers with the current project's rotation in degrees, 0 when no
    /// project is open. Installed by `AppModel.init`.
    static var provider: () -> Double = { 0 }

    static var degrees: Double { provider() }

    /// `image` levelled by the current project's rotation — a no-op copy of
    /// the reference at zero.
    static func apply(_ image: CGImage) -> CGImage {
        PhotoGrader.rotated(image, degrees: degrees)
    }
}

/// The colour half of the same promise (#47): the blend flow's source-frame
/// previews show the project's grade, frozen at the frame's own SOURCE
/// moment, because that is what the render bakes into it — stills graded on
/// their way into the blend, a movie graded per output frame through the
/// warp's source map. Without it the New blended clip and Guided screens
/// showed the raw media while the export came out graded.
///
/// Same lookup pattern as the level, for the same reason: the loaders don't
/// know the project. `AppModel` installs the provider at launch; it answers
/// nil for an untouched colour grade, which keeps those previews on their
/// existing, cheaper decode.
@MainActor
enum AdjustPreviewGrade {
    /// The colour grade (geometry stripped — the level is applied on its own,
    /// above) at the source moment of `seconds` into `url`, or nil when the
    /// project's colour is the identity or no project is open.
    static var provider: (URL, Double) -> PhotoGrade? = { _, _ in nil }

    static func moment(url: URL, seconds: Double) -> PhotoGrade? {
        provider(url, seconds)
    }
}

/// The pixel side of `AdjustPreviewGrade`, off the main actor.
enum AdjustPreviewGrader {
    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    /// A movie frame through the colour chain the movie render uses
    /// (`VideoGrader` → `PhotoGrader.filterChain`), on an already-levelled
    /// frame — the render's order too: levelled first, colour second. Falls
    /// back to the ungraded frame rather than an empty pane.
    static func gradedMovieFrame(_ image: CGImage, grade: PhotoGrade) -> CGImage {
        let source = CIImage(cgImage: image)
        let output = PhotoGrader.filterChain(grade)(source).cropped(to: source.extent)
        guard output.extent.width > 0, output.extent.height > 0 else { return image }
        return context.createCGImage(output, from: source.extent) ?? image
    }

    /// A still through the tone engine, the same decoder and engine the
    /// stills blend grades its frames with (`PhotoGrader.renderForBlend`) —
    /// colour only, uncropped and unlevelled, because the caller levels it the
    /// way every other preview frame is levelled. Bounded like the plain
    /// decode it stands in for.
    static func gradedStill(url: URL, grade: PhotoGrade, maxPixelSize: CGFloat) -> CGImage? {
        PhotoGrader.render(
            url: url,
            preset: grade.preset,
            adjustments: grade.adjustments,
            rotationDegrees: 0,
            whiteBalance: grade.whiteBalance,
            maxDimension: maxPixelSize,
            cropped: false)
    }
}
