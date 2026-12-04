import Foundation

/// How a picture made from a shoot's frames was made — kept with it in
/// `project.json` (`BlendProject.stack`), so the picture is a cache of the
/// recipe: it can be made again from the frames at any time, nothing about
/// the frames changed to make it, and a later change to the frames or to the
/// stabilisation shows it is out of date (docs/burst-stacking.md › In the app).
public struct StackRecipe: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        /// Many frames into one crisp moment with less noise.
        case denoise
        /// The scene without the people who passed through it.
        case crowd
        /// The frames' light added together.
        case brighten
        /// The plain average — the long exposure — on stabilised frames.
        case stabilised

        public var title: String {
            switch self {
            case .denoise: return "Denoised"
            case .crowd: return "Crowd removed"
            case .brighten: return "Brightened"
            case .stabilised: return "Stabilised long exposure"
            }
        }
    }

    /// Bumped when an engine change would make the same recipe render a
    /// different picture.
    public static let engineVersion = 1

    public var kind: Kind
    /// The frames that went in (file names, capture order) and the one the
    /// others were lined up on.
    public var frames: [String]
    public var referenceName: String
    /// The frames it was asked to use, before any were left out for being
    /// soft or not matching — what a later request is compared with to know
    /// whether this picture is still the one asked for. nil on recipes
    /// written before 2026-12-04's photo renders: `frames` stands in.
    public var sources: [String]?
    /// The frames asked for: `sources`, else `frames`.
    public var requestedFrames: [String] { sources ?? frames }
    /// The committed analysis this used (`framing.json`'s `reviewedAt`), or
    /// nil when the frames were measured for this picture alone.
    public var analysisReviewedAt: Date?
    /// The knobs that shaped it: strength, gain, window, …
    public var settings: [String: Double]
    public var engine: Int
    public var createdAt: Date

    public init(
        kind: Kind, frames: [String], referenceName: String, sources: [String]? = nil, analysisReviewedAt: Date?,
        settings: [String: Double], engine: Int = StackRecipe.engineVersion, createdAt: Date = Date()
    ) {
        self.kind = kind
        self.frames = frames
        self.referenceName = referenceName
        self.sources = sources
        self.analysisReviewedAt = analysisReviewedAt
        self.settings = settings
        self.engine = engine
        self.createdAt = createdAt
    }
}
