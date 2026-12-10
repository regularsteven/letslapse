import AVFoundation
import AVKit
import CoreImage
import ImageIO
import LetsLapseKit
import SwiftUI

// `_AVKit_SwiftUI` — the framework behind SwiftUI's `VideoPlayer` — only
// WEAK-links AVKit and expects the app to carry the real dependency. With the
// Xcode 26.1 SDK, `import AVKit` plus `VideoPlayer`/`AVPlayer` usage autolinks
// just that overlay and AVFoundation: no LC_LOAD_DYLIB for AVKit itself, so
// `AVPlayerView` never loads and the FIRST player on screen aborts inside the
// Swift runtime ("failed to demangle superclass of VideoPlayerView from
// mangled name 'So12AVPlayerViewC'" — the 2026-08-12 mac crash; the iOS binary
// had the identical hole).
//
// This used to be held open from here by a `private let avKitLinkAnchor:
// AnyClass = AVPlayerView.self`. That does not work, and the crash came back on
// 2026-08-13: nothing reads the global, so the optimiser deletes it, and the
// symbol reference it existed to create never reaches the linker. The binary
// proved it — no `_OBJC_CLASS_$_AVPlayerView` among its undefined symbols and
// no AVKit load command, in Debug *and* Release.
//
// The dependency is therefore declared where it cannot be optimised away, as
// `OTHER_LDFLAGS = "-framework AVKit"` on the app target. Verify after any
// link-setting change — this is the check that would have caught both misses:
//
//     otool -L <app binary> | grep AVKit.framework

struct MediaPreviewItem: Identifiable, Hashable {
    var title: String
    var subtitle: String?
    var url: URL
    var kind: AppModel.MediaKind

    var id: String {
        "\(kind)-\(url.path)"
    }
}

struct ProjectThumbnailView: View {
    var url: URL?
    var kind: AppModel.MediaKind
    /// The tile's own rounding. Parameterised rather than clipped by the
    /// caller: an outer clip tighter than this radius cuts through the
    /// already-rounded corner and leaves a notch of card showing through.
    var cornerRadius: CGFloat = 9
    /// When set (and not identity), the tile renders through this grade —
    /// the Gallery's tiles and its panel's hero, so a preset shows the moment
    /// it lands (2026-09-13). Nil is the plain, file-keyed thumbnail.
    var grade: PhotoGrade? = nil
    /// True: the view takes the picture's own shape at the width it is given
    /// — the Gallery pane's hero (2026-10-11), whole, its height following
    /// the picture. False: it fills whatever frame the caller set, cutting
    /// the picture to it (every grid tile).
    var fitsPicture = false
    /// With `fitsPicture`: the tallest the picture may stand. It narrows
    /// rather than crops, so the picture stays whole — the Gallery's drawer
    /// (#45), where the column's full width would stand a portrait taller
    /// than the drawer. Nil: the height follows the width, as before.
    var maxFittedHeight: CGFloat? = nil
    @State private var thumbnail: Image?
    /// Which asset `thumbnail` belongs to, so a reload for the *same* asset can
    /// keep the current image on screen while it runs.
    @State private var loadedPath: String?
    /// Re-runs the load when thumbnails are invalidated (files rewritten in
    /// place keep their URL, so the URL alone can't retrigger the task).
    @ObservedObject private var cache = ProjectThumbnailCache.shared

    var body: some View {
        // The base rectangle defines the reported size; the fill image lives
        // in an overlay so it can never push the view past its frame.
        slot
            .overlay {
                if let thumbnail {
                    thumbnail
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: kind == .video ? "film" : "photo")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            // The clip trims the drawing, not the hit test: a 16:9 picture
            // filling a 4:3 tile still took taps 19 pt into the gap either
            // side of it, which is how a click "between" two Gallery tiles
            // opened one of them (2026-09-13). The shape is the tile.
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            // The project's quarter turns in the id too (2026-09-24): a turn
            // leaves the file, its path and its date as they were.
            .task(id: "\(url?.path ?? "-")|\(cache.generation)|\(effectiveGrade?.cacheToken ?? "-")\(url.map(ProjectThumbnailCache.turnSuffix) ?? "")") {
                // Only blank for a *different* asset. Re-requesting the same one
                // (cache invalidated, or the row was rebuilt) used to clear here
                // first, which turned any cache purge into a wall of gray tiles
                // even when the reload was about to succeed.
                if loadedPath != url?.path {
                    thumbnail = nil
                    loadedPath = url?.path
                }
                guard let url else { return }
                // nil means "no answer" — a failed decode or a cancelled load —
                // so never overwrite an image already on screen with it.
                if let image = await ProjectThumbnailCache.shared.thumbnail(for: url, kind: effectiveKind, grade: effectiveGrade) {
                    thumbnail = image
                }
            }
    }

    /// The base rectangle. Fitted, it reads the shape the grid tile already
    /// taught the cache, so the slot is right on its first paint; 4:3 only
    /// for a picture nothing has drawn yet, until its own load lands.
    @ViewBuilder private var slot: some View {
        if fitsPicture {
            let aspect = cache.aspect(for: url) ?? 4 / 3
            Rectangle()
                .fill(.quaternary)
                .aspectRatio(aspect, contentMode: .fit)
                .frame(maxWidth: maxFittedHeight.map { $0 * aspect })
        } else {
            Rectangle()
                .fill(.quaternary)
        }
    }

    /// A project's `poster.jpg` standing in for media that is not on this
    /// device (v2 plan §3.5) is a finished, already-graded picture — decoded
    /// as the image it is whatever the project's kind, and never graded a
    /// second time.
    private var isPoster: Bool { url.map { ProjectFileRegistry.isFinishedPicture(fileName: $0.lastPathComponent) } ?? false }
    private var effectiveKind: AppModel.MediaKind { isPoster ? .image : kind }
    private var effectiveGrade: PhotoGrade? { isPoster ? nil : grade }
}

struct ProjectMediaPreviewSheet: View {
    var item: MediaPreviewItem
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                switch item.kind {
                case .video:
                    VideoPlayer(player: player)
                        .frame(minHeight: 280)
                        .background(Color.black)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                case .image:
                    ProjectPreviewImage(url: item.url)
                        .frame(minHeight: 280)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                if let subtitle = item.subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .padding()
            .navigationTitle(item.title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            if item.kind == .video {
                PlaybackAudioSession.configureAmbient()
                let player = AVPlayer()
                self.player = player
                // The project's quarter turns ride the item (2026-09-24).
                Task { @MainActor in
                    player.replaceCurrentItem(with: await TurnedMedia.playerItem(for: item.url))
                    player.play()
                }
            }
        }
        .onDisappear {
            player?.pause()
            player = nil
        }
    }
}

/// The full-image loader behind both the preview sheet and the fullscreen frame
/// viewer. `background` is what shows while the decode runs — the sheet wants a
/// card-coloured plate, the fullscreen viewer black.
///
/// `grade`, when set, renders the still through a project's colour grade instead
/// of decoding it plainly, so a graded project's frames look the same here as on
/// its detail card. The file on disk is untouched either way.
struct ProjectPreviewImage: View {
    var url: URL
    var background: AnyShapeStyle = AnyShapeStyle(.quaternary)
    var grade: PhotoGrade?
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            Rectangle()
                .fill(background)
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
            } else if failed {
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.title2)
                    Text("Couldn't load this image")
                        .font(.footnote)
                }
                .foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .task(id: "\(url.path)|\(grade?.cacheToken ?? "-")\(ProjectThumbnailCache.turnSuffix(url))") {
            image = nil
            failed = false
            if let grade, !grade.isIdentity {
                let rendered = await MediaWorkQueue.shared.run {
                    PhotoGrader.render(
                        url: url, preset: grade.preset, adjustments: grade.adjustments,
                        rotationDegrees: grade.rotationDegrees,
                        whiteBalance: grade.whiteBalance, maxDimension: 2560)
                }
                // Falls back to the plain decode if the grade couldn't render,
                // so a frame still appears.
                if let graded = rendered.flatMap({ $0 }) {
                    image = graded
                } else {
                    image = await ProjectThumbnailGenerator.displayImage(at: url)
                }
            } else {
                image = await ProjectThumbnailGenerator.displayImage(at: url)
            }
            // A cancelled load (the sheet was dismissed) isn't a failure.
            if !Task.isCancelled {
                failed = image == nil
            }
        }
    }
}

/// The decoders behind the thumbnail cache and the full-screen preview. Both
/// entry points block for as long as the decode takes, so they run on
/// `MediaWorkQueue` — never on the main actor or the cooperative pool.
enum ProjectThumbnailGenerator {
    static func thumbnail(for url: URL, kind: AppModel.MediaKind) -> CGImage? {
        switch kind {
        case .video:
            return videoThumbnail(for: url)
        case .image:
            return imageThumbnail(for: url, maxPixelSize: 480)
        }
    }

    /// A screen-sized decode for the full-screen preview. Bounded rather than
    /// full-resolution — a whole-sensor RAW decode is ~50 MB where 2560 px is
    /// plenty for any display — and orientation-corrected, because an
    /// uncorrected decode draws the app's DNG captures sideways.
    static func displayImage(at url: URL) async -> CGImage? {
        let image = await MediaWorkQueue.shared.run { () -> CGImage? in
            sizedImage(for: url, maxPixelSize: 2560)
        }
        // Outer nil is a cancelled load, inner nil a failed decode.
        guard let decoded = image else { return nil }
        if decoded == nil {
            MediaWorkQueue.note("display decode failed for \(url.lastPathComponent)", isError: true)
        }
        return decoded
    }

    private static func videoThumbnail(for url: URL) -> CGImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        return (try? generator.copyCGImage(
            at: CMTime(seconds: 0.2, preferredTimescale: 600),
            actualTime: nil
        )).map { TurnedMedia.turned($0, from: url) }
    }

    /// A bounded, orientation-corrected still decode. Internal rather than
    /// private because the motion preview needs a *sized* decode it can afford
    /// to run at frame rate — 480 px is a tile and 2560 px is too slow to hold
    /// 12 fps on a phone.
    static func imageThumbnail(for url: URL, maxPixelSize: Int) -> CGImage? {
        sizedImage(for: url, maxPixelSize: maxPixelSize)
    }

    /// Every ungraded still decode in the app, at a bounded size — and the one
    /// place that knows RAW cannot go through ImageIO.
    ///
    /// **`CGImageSourceCreateThumbnailAtIndex` does not decode a DNG on iOS.**
    /// Measured on iOS 26, both an app ProRAW capture and an app-authored blend
    /// DNG: asked for 2560 px, ImageIO hands back the file's *embedded
    /// preview* — 189×252 for a 4032×3024 ProRAW frame — tagged sRGB, with the
    /// preview's own rendering rather than the camera profile's, and
    /// `kCGImageSourceCreateThumbnailFromImageAlways` does not change it. The
    /// same call on macOS returns the full decode in Display P3, which is why
    /// this was invisible in every Mac check. A file whose embedded preview is
    /// missing or unrendered is worse than blurry: what gets drawn is close to
    /// the raw plane, and raw sensor data before white balance reads heavy
    /// violet.
    ///
    /// `CIRAWFilter` decodes correctly on both platforms — measured identical
    /// to the macOS ImageIO result to three decimals — honours `orientation`
    /// itself, and takes a `scaleFactor`, so the size bound costs nothing. It
    /// is also already the app's raw decoder everywhere else
    /// (`LinearFrameDecoder`), so this stops the thumbnail tier being the one
    /// surface that saw a different picture from the grading engine.
    ///
    /// Boost is left at its default 1.0 on purpose. These are *ungraded*
    /// previews and should look as captured; `LinearFrameDecoder` asks for 0
    /// only because the grade engine's own base curve supplies that look.
    static func sizedImage(for url: URL, maxPixelSize: Int) -> CGImage? {
        if isRAW(url), let decoded = rawImage(for: url, maxPixelSize: maxPixelSize) {
            return decoded
        }
        // Oriented by `OrientedDecode`, not ImageIO's `…WithTransform` — a
        // transformed ImageIO image reads as scrambled tiles in Core Image and
        // Vision above 16 MP on iOS, and these thumbnails feed both.
        return OrientedDecode.cgImage(url: url, maxPixelSize: maxPixelSize)
    }

    /// The same test `LinearFrameDecoder` uses, so the two decoders cannot
    /// disagree about what a raw file is.
    static func isRAW(_ url: URL) -> Bool {
        ImportedStills.isRaw(url)
    }

    /// A bounded, oriented, Display P3 decode of a raw file. Nil when
    /// `CIRAWFilter` cannot open it, so the ImageIO path stays the fallback
    /// rather than the picture disappearing.
    private static func rawImage(for url: URL, maxPixelSize: Int) -> CGImage? {
        guard let raw = LossyLinearDNG.rawFilter(for: url) else { return nil }
        let native = max(raw.nativeSize.width, raw.nativeSize.height)
        if native > 0 {
            raw.scaleFactor = Float(min(1, Double(maxPixelSize) / native))
        }
        guard let image = raw.outputImage,
              let displayP3 = CGColorSpace(name: CGColorSpace.displayP3) else { return nil }
        return rawContext.createCGImage(
            image, from: image.extent, format: .RGBA8, colorSpace: displayP3)
    }

    /// One context for every raw thumbnail. Building a `CIContext` is
    /// expensive and these renders are stateless; the grid decodes hundreds.
    private static let rawContext = CIContext(options: [.cacheIntermediates: false])
}
