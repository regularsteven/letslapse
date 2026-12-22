import Foundation

/// What a Shape guide shoot knew about each frame as it took it: where the
/// subject should have been, where it was, why the frame was flagged if it
/// was, what the countdown was doing, and where the phone stood.
///
/// One JSON object per line beside the frames (`frames.guide`), appended as
/// each frame lands — the same shape, and for the same reason, as
/// `frames.timestamps`: a shoot that ends in a flat battery keeps every line
/// it finished. `frames.timestamps` stays the time axis the blend reads; this
/// is the record a review reads (which frames to drop, and why) and the one a
/// field test is judged from (how far the subject really drifted).
public struct ShapeGuideLog: Equatable, Sendable {

    public struct Entry: Codable, Equatable, Sendable {
        /// The capture index, 0-based — the same number `frames.timestamps`
        /// gives the frame.
        public var frame: Int
        public var captureTime: Date
        /// Where the subject should have been.
        public var target: ShapeGuide
        /// Where the tracker had it. Absent when tracking was lost.
        public var measured: ShapeGuide?
        /// The tracker's own confidence in `measured`, 0…1.
        public var confidence: Double?
        /// Why the frame was flagged. Empty for a clean frame.
        public var flags: ShapeGuideFlags
        /// Subject centre minus target centre, as fractions of the frame.
        public var offsetX: Double?
        public var offsetY: Double?
        /// Subject extent ÷ target extent.
        public var sizeRatio: Double?
        /// Device motion at the shutter, in g (`SteadinessMonitor.magnitude`).
        public var motion: Double?
        /// Degrees off level at the shutter. Absent with no reading.
        public var levelDegrees: Double?
        /// The countdown this frame ran on, in seconds. Absent while the pace
        /// was being set.
        public var interval: Double?
        /// The pace the countdown was easing toward.
        public var pace: Double?
        /// Real seconds since the frame before, pauses taken out.
        public var gap: Double?
        /// Seconds the shoot stood paused before this frame.
        public var pausedBefore: Double?
        /// Taken while the first few shots were setting the pace.
        public var settingPace: Bool?
        /// With a plan: the leg this frame fell on and how far through it.
        public var leg: Int?
        public var legFraction: Double?
        public var location: GeoFix?
        public var heading: HeadingFix?

        public init(frame: Int, captureTime: Date, target: ShapeGuide, measured: ShapeGuide? = nil,
                    confidence: Double? = nil, flags: ShapeGuideFlags = [], offsetX: Double? = nil,
                    offsetY: Double? = nil, sizeRatio: Double? = nil, motion: Double? = nil,
                    levelDegrees: Double? = nil, interval: Double? = nil, pace: Double? = nil,
                    gap: Double? = nil, pausedBefore: Double? = nil, settingPace: Bool? = nil,
                    leg: Int? = nil, legFraction: Double? = nil, location: GeoFix? = nil,
                    heading: HeadingFix? = nil) {
            self.frame = frame
            self.captureTime = captureTime
            self.target = target
            self.measured = measured
            self.confidence = confidence
            self.flags = flags
            self.offsetX = offsetX
            self.offsetY = offsetY
            self.sizeRatio = sizeRatio
            self.motion = motion
            self.levelDegrees = levelDegrees
            self.interval = interval
            self.pace = pace
            self.gap = gap
            self.pausedBefore = pausedBefore
            self.settingPace = settingPace
            self.leg = leg
            self.legFraction = legFraction
            self.location = location
            self.heading = heading
        }

        public var isFlagged: Bool { !flags.isEmpty }
    }

    public var entries: [Entry]

    public init(entries: [Entry]) { self.entries = entries }

    /// The sidecar's name inside a capture's staging directory and, after
    /// registration, inside the project's `source/` folder.
    public static let fileName = "frames.guide"

    // MARK: Reading

    public static func load(from url: URL) throws -> ShapeGuideLog {
        decode(try String(contentsOf: url, encoding: .utf8))
    }

    /// Finds the sidecar beside a set of frames, or nil — every shoot that
    /// was not a Shape guide shoot has none.
    public static func load(besideFrames urls: [URL]) -> ShapeGuideLog? {
        guard let first = urls.first else { return nil }
        let url = first.deletingLastPathComponent().appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try? load(from: url)
    }

    /// Parses NDJSON, skipping blank and torn lines.
    public static func decode(_ text: String) -> ShapeGuideLog {
        var entries: [Entry] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8),
                  let entry = try? ShapeGuidePlan.decoder.decode(Entry.self, from: data)
            else { continue }
            entries.append(entry)
        }
        return ShapeGuideLog(entries: entries)
    }

    // MARK: Reading a shoot

    /// What a shoot's log adds up to — the line a project shows and a field
    /// test quotes.
    public struct Summary: Equatable, Sendable {
        public var frames: Int
        public var flagged: Int
        /// Frames flagged for each reason, by the reason's stored word.
        public var byReason: [String: Int]
        /// How far the subject's centre strayed from its target across the
        /// frames that had a measurement: the largest and the typical
        /// (median) distance, as fractions of the frame.
        public var worstOffset: Double?
        public var medianOffset: Double?
        /// The spread of the subject's horizontal position, as fractions of
        /// the frame — the number the reference shoot's "29 % to 51 %" is.
        public var horizontalRange: ClosedRange<Double>?
        /// The countdown's shortest and longest length over the shoot.
        public var intervalRange: ClosedRange<Double>?
    }

    public var summary: Summary {
        var byReason: [String: Int] = [:]
        for entry in entries {
            for reason in entry.flags.reasons { byReason[reason, default: 0] += 1 }
        }
        let offsets = entries.compactMap { entry -> Double? in
            guard let x = entry.offsetX, let y = entry.offsetY else { return nil }
            return (x * x + y * y).squareRoot()
        }
        let centres = entries.compactMap { $0.measured?.centerX }
        let intervals = entries.compactMap(\.interval)
        return Summary(
            frames: entries.count,
            flagged: entries.filter(\.isFlagged).count,
            byReason: byReason,
            worstOffset: offsets.max(),
            medianOffset: ShapeGuideCadence.median(offsets),
            horizontalRange: centres.min().flatMap { low in centres.max().map { low...$0 } },
            intervalRange: intervals.min().flatMap { low in intervals.max().map { low...$0 } })
    }

    /// The capture indices of the flagged frames, in order.
    public var flaggedFrames: [Int] { entries.filter(\.isFlagged).map(\.frame) }
}

/// Appends `ShapeGuideLog.Entry` lines as a shoot runs. Line-at-a-time and
/// written through on every append, for the reason `FrameTimestampWriter` is.
/// Not thread-safe — the capture code confines it to one queue.
public final class ShapeGuideLogWriter {
    public let url: URL
    private var handle: FileHandle?

    /// Creates (or truncates) `directory/frames.guide`. Nil if the file can't
    /// be opened: a shoot must never fail because its record could not be
    /// written.
    public init?(directory: URL) {
        let url = directory.appendingPathComponent(ShapeGuideLog.fileName)
        guard FileManager.default.createFile(atPath: url.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: url) else { return nil }
        self.url = url
        self.handle = handle
    }

    @discardableResult
    public func append(_ entry: ShapeGuideLog.Entry) -> Bool {
        guard let handle, var data = try? ShapeGuidePlan.encoder.encode(entry) else { return false }
        data.append(0x0A)
        do {
            try handle.write(contentsOf: data)
            return true
        } catch {
            return false
        }
    }

    public func close() {
        try? handle?.close()
        handle = nil
    }

    deinit { close() }
}
