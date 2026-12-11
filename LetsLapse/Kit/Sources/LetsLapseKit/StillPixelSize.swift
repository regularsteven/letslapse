import CoreGraphics
import CoreImage
import Foundation

/// How many pixels a still has, as the app's decoders hand it back — oriented,
/// with the project's quarter turns — without decoding it.
///
/// The one answer to "how big is this picture" for anything that measures
/// against it: the editor's 1:1 and its detail patches, the preview's decode
/// scale, the stacker's alignment. For a raw file it is the converter's own
/// output extent, never the file's header: on iOS, ImageIO reports a DNG at
/// its embedded preview's size — 512×384 for LetsLapse's own interval DNGs,
/// 1004×752 for a stacked one (the Mac reads both at full size). Sized from
/// the header, alignment peaked at 6.3 GB on the 18 Pro (2026-12-04), and the
/// editor put 1:1 at under half of fit and read its 8× ceiling as 1900%
/// (2026-12-11, #46).
///
/// Memoised on path, modification date and quarter turns: a raw probe builds
/// a converter (and repacks an Adobe lossy DNG), which is worth doing once a
/// file, not once a render.
public enum StillPixelSize {
    public static func of(_ url: URL) -> CGSize? {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate?.timeIntervalSince1970 ?? 0
        let key = "\(url.path)|\(modified)|\(ProjectOrientation.shared.turns(for: url))"
        lock.lock()
        if let hit = memo[key] {
            lock.unlock()
            return hit
        }
        lock.unlock()
        guard let size = measure(url) else { return nil }
        lock.lock()
        if memo.count > 4096 { memo.removeAll(keepingCapacity: true) }
        memo[key] = size
        lock.unlock()
        return size
    }

    private static let lock = NSLock()
    private static var memo: [String: CGSize] = [:]

    private static func measure(_ url: URL) -> CGSize? {
        if ImportedStills.isRaw(url), let raw = LossyLinearDNG.rawFilter(for: url),
           let extent = raw.outputImage?.extent, extent.width >= 1, extent.height >= 1 {
            return CGSize(width: extent.width.rounded(), height: extent.height.rounded())
        }
        return FramingMeasurement.fullSize(of: url).map {
            CGSize(width: $0.width, height: $0.height)
        }
    }
}
