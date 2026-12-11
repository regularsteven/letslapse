import AVFoundation
import CoreGraphics
import ImageIO
import LetsLapseKit

/// How big a piece of media *displays*, as opposed to how it is stored.
///
/// Both answers need a correction that is easy to forget and invisible until a
/// portrait asset lays out landscape:
///
/// - a movie's `naturalSize` ignores `preferredTransform`, so a phone-shot
///   portrait clip reports 1920×1080;
/// - a still's `kCGImagePropertyPixelWidth`/`Height` are the *stored* dimensions,
///   so a camera that writes landscape pixels plus an EXIF rotation tag reports
///   landscape too.
///
/// Both incantations were already open-coded around the app —
/// `AppModel.probeBlendMediaIfNeeded`, `refreshVideoMetadata`,
/// `CollectionExporter`, `VideoCanvasCropper` for video, and
/// `PhotoGrader.sourceLongEdge` for stills (which skips orientation entirely,
/// because it only ever wanted the longer edge to size a decode). This is the
/// one place that gets it right; the others can adopt it as they are touched.
///
/// AVFoundation + ImageIO only, so it builds for macOS as well as iOS.
enum MediaGeometry {
    /// A movie's oriented display size — `naturalSize` put through
    /// `preferredTransform` — or nil if the file has no video track.
    ///
    /// A project file shows its project's quarter turns on top (Rotate 90° as
    /// a record, 2026-09-24): an odd turn swaps the answer.
    static func videoDisplaySize(asset: AVAsset) async -> CGSize? {
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let natural = try? await track.load(.naturalSize),
              let transform = try? await track.load(.preferredTransform) else { return nil }
        let oriented = CGRect(origin: .zero, size: natural).applying(transform).standardized
        let size = CGSize(width: abs(oriented.width), height: abs(oriented.height))
        guard size.width > 0, size.height > 0 else { return nil }
        let turns = (asset as? AVURLAsset).map { ProjectOrientation.shared.turns(for: $0.url) } ?? 0
        return QuarterTurns.size(size, turnedBy: turns)
    }

    /// A still's oriented display size — how many pixels the decoders hand
    /// back, the project's quarter turns included — without a pixel decode.
    /// The Kit's `StillPixelSize`: a raw file is measured by its converter,
    /// never its header, which on iOS describes a LetsLapse DNG's 512-px
    /// preview (#46 — the editor's 1:1 is measured against this).
    static func stillDisplaySize(url: URL) -> CGSize? {
        StillPixelSize.of(url)
    }
}
