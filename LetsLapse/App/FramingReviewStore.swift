import Foundation
import LetsLapseKit

/// The framing reviews the app has read or made this session, keyed by
/// project, plus the one measurement that may be running. One store for
/// every screen that shows the state — the project detail's Originals rows,
/// the review sheet/window — so a review finished in one place is the
/// review the other shows.
///
/// The file on disk (`source/framing.json`) is the truth; this is a cache
/// in front of it. Reads and writes happen off the main actor.
@MainActor
final class FramingReviewStore: ObservableObject {
    static let shared = FramingReviewStore()

    struct Run: Equatable {
        var progress: Double = 0
        var startedAt = Date()
        var total: Int

        /// Seconds left at the run's own pace; nil until the pace is known.
        var secondsLeft: Double? {
            guard progress > 0.02 else { return nil }
            let elapsed = Date().timeIntervalSince(startedAt)
            return elapsed / progress * (1 - progress)
        }
    }

    @Published private(set) var reviews: [UUID: FramingReview] = [:]
    /// Projects whose sidecar has been read at least once — an absent entry
    /// in `reviews` then means "not reviewed", not "not loaded yet".
    @Published private(set) var loadedIDs: Set<UUID> = []
    @Published private(set) var runs: [UUID: Run] = [:]
    @Published private(set) var failures: [UUID: String] = [:]
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var cancelFlags: [UUID: CancelFlag] = [:]

    /// Called with the project's id once `source/framing.json` is written —
    /// a review landing, a stabilisation committed or withdrawn. Each is a
    /// person's edit: the app marks it (`AppModel.markEdited`) so auto-sync
    /// pushes the file, and another device's later pull can't unpack an
    /// older review over it without a word (2026-09-24; it could, because
    /// nothing moved the project's revision).
    var onReviewWritten: ((UUID) -> Void)?

    private final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
        func cancel() { lock.lock(); value = true; lock.unlock() }
    }

    /// Reports whole percents only: the measurement calls back from its
    /// worker threads for every photo, and a main-actor hop per photo would
    /// be five thousand hops on a long shoot. Forward only, since two
    /// workers can report out of order. It also keeps the run's peak memory
    /// footprint, sampled once a percent, for the console.
    private final class ProgressGate: @unchecked Sendable {
        private let lock = NSLock()
        private var lastPercent = -1
        private var peakMB = 0.0

        /// The new whole percent, or nil when `fraction` does not move it on.
        func admit(_ fraction: Double) -> Int? {
            let percent = Int(fraction * 100)
            lock.lock(); defer { lock.unlock() }
            guard percent > lastPercent else { return nil }
            lastPercent = percent
            peakMB = max(peakMB, DNGArchive.ProcessMemory.footprintMB())
            return percent
        }

        var percent: Int { lock.lock(); defer { lock.unlock() }; return max(0, lastPercent) }

        /// The footprint now in MB, and the run's peak with it folded in.
        func footprint() -> (now: Int, peak: Int) {
            let now = DNGArchive.ProcessMemory.footprintMB()
            lock.lock(); defer { lock.unlock() }
            peakMB = max(peakMB, now)
            return (Int(now), Int(peakMB))
        }
    }

    // MARK: - Reading

    func review(for id: UUID) -> FramingReview? { reviews[id] }
    func isLoaded(_ id: UUID) -> Bool { loadedIDs.contains(id) }
    func isMeasuring(_ id: UUID) -> Bool { runs[id] != nil }
    func run(for id: UUID) -> Run? { runs[id] }
    func failure(for id: UUID) -> String? { failures[id] }

    /// Reads the sidecar beside `sourceFolder` once; later calls are free.
    func load(id: UUID, sourceFolder: URL) {
        guard !loadedIDs.contains(id), tasks[id] == nil else { return }
        let task = Task { [weak self] in
            let review = await Task.detached(priority: .utility) {
                FramingReview.load(inSourceFolder: sourceFolder)
            }.value
            guard let self else { return }
            if let review { self.reviews[id] = review }
            self.loadedIDs.insert(id)
            self.tasks[id] = nil
        }
        tasks[id] = task
    }

    // MARK: - Measuring

    /// Runs the framing review over `urls` (capture order) and writes it
    /// beside them. An earlier review stays until the new one lands, so a
    /// cancelled run changes nothing.
    func startReview(id: UUID, urls: [URL], sourceFolder: URL) {
        guard runs[id] == nil, urls.count >= 2 else { return }
        tasks[id]?.cancel()
        failures[id] = nil
        runs[id] = Run(total: urls.count)
        let flag = CancelFlag()
        cancelFlags[id] = flag
        let gate = ProgressGate()
        // The review said nothing to the console until 2026-09-28, when a
        // 641-photo HEIC shoot was jetsam-killed mid-review and the log held
        // no trace of it. Start, every tenth and the end now each carry the
        // footprint (`phys_footprint`, the figure jetsam bills), so a leak
        // shows as a climbing number in a Logs pull.
        let started = Date()
        let tag = id.uuidString.prefix(8)
        let total = urls.count
        let seconds: @Sendable () -> String = { String(format: "%.1f", Date().timeIntervalSince(started)) }
        let task = Task { [weak self] in
            let outcome: Result<FramingReview, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    guard let size = FramingMeasurement.fullSize(of: urls[0]) else {
                        throw LapseError.imageLoadFailed(urls[0])
                    }
                    let decoder = FramingLumaDecoder(scale: 0.5)
                    let workers = FramingMeasurement.defaultWorkers
                    LLog("framing: measuring \(total) photo(s) of \(tag) at 0.5× with \(workers) workers — footprint \(gate.footprint().now) MB")
                    let offsets = try FramingMeasurement.measure(
                        urls: urls, scale: 0.5, luma: { try decoder.luma(at: $0) },
                        workers: workers,
                        progress: { fraction in
                            guard let percent = gate.admit(fraction) else { return }
                            if percent % 10 == 0, percent > 0, percent < 100 {
                                let done = Int((fraction * Double(total)).rounded())
                                LLog("framing: \(percent)% (\(done) of \(total)) in \(seconds()) s — footprint \(gate.footprint().now) MB")
                            }
                            Task { @MainActor in
                                FramingReviewStore.shared.runs[id]?.progress = fraction
                            }
                        },
                        isCancelled: { flag.isCancelled })
                    let span: Double? = {
                        guard let stamps = try? FrameTimestamps.load(
                                from: sourceFolder.appendingPathComponent(FrameTimestamps.fileName)),
                              let first = stamps.entries.first?.captureTime,
                              let last = stamps.entries.last?.captureTime else { return nil }
                        return last.timeIntervalSince(first)
                    }()
                    let review = FramingReview.make(
                        width: size.width, height: size.height, measurementScale: 0.5,
                        offsets: offsets, captureSpanSeconds: span,
                        quarterTurns: ProjectOrientation.shared.turns(for: urls[0]))
                    try review.write(inSourceFolder: sourceFolder)
                    LLog("framing: measured \(total) in \(seconds()) s — \(review.verdict.rawValue), \(review.events.count) knock(s); peak footprint \(gate.footprint().peak) MB")
                    return .success(review)
                } catch is CancellationError {
                    LLog("framing: cancelled at \(gate.percent)% after \(seconds()) s")
                    return .failure(CancellationError())
                } catch {
                    LLog("framing: failed at \(gate.percent)% after \(seconds()) s — \(error.localizedDescription); peak footprint \(gate.footprint().peak) MB")
                    return .failure(error)
                }
            }.value
            guard let self else { return }
            self.runs[id] = nil
            self.cancelFlags[id] = nil
            self.tasks[id] = nil
            switch outcome {
            case .success(let review):
                self.reviews[id] = review
                self.loadedIDs.insert(id)
                self.onReviewWritten?(id)
            case .failure(let error):
                if !(error is CancellationError) {
                    self.failures[id] = error.localizedDescription
                }
            }
        }
        tasks[id] = task
    }

    /// A Photo burst's analysis (docs/burst-stacking.md › In the app): every
    /// frame lined up on the sharpest — shift, turn, scale, perspective —
    /// the same `framing.json` an interval review writes, so the Stabilise
    /// commit and its undo are the interval shoot's own.
    ///
    /// `automatic` (the project screen opening on a burst never analysed)
    /// keeps the analysis in memory: looking at a project is not an edit, so
    /// nothing is written — or synced — until Stabilise commits it. Pressed
    /// by hand it is written; and a burst that was stabilised stays
    /// stabilised, on the new analysis.
    func startBurstReview(id: UUID, urls: [URL], sourceFolder: URL, automatic: Bool = false) {
        guard runs[id] == nil, urls.count >= 2 else { return }
        if automatic, reviews[id] != nil || failures[id] != nil { return }
        let wasStabilised = reviews[id]?.isStabilised == true
        tasks[id]?.cancel()
        failures[id] = nil
        runs[id] = Run(total: urls.count)
        let flag = CancelFlag()
        cancelFlags[id] = flag
        let tag = id.uuidString.prefix(8)
        let task = Task { [weak self] in
            let outcome: Result<FramingReview, Error> = await Task.detached(priority: .userInitiated) {
                do {
                    LLog("framing: analysing \(urls.count) burst frame(s) of \(tag)")
                    let result = try BurstAlignment.align(
                        urls: urls,
                        progress: { fraction in
                            Task { @MainActor in FramingReviewStore.shared.runs[id]?.progress = fraction }
                        },
                        isCancelled: { flag.isCancelled })
                    let times = CrowdRemoval.captureTimes(urls)
                    let span = times.flatMap { $0.count >= 2 ? $0.last!.timeIntervalSince($0.first!) : nil }
                    var review = FramingReview.make(
                        burst: result, captureSpanSeconds: span,
                        quarterTurns: ProjectOrientation.shared.turns(for: urls[0]))
                    // On a whole second, as `framing.json` keeps it: a photo
                    // rendered on this analysis names it, and must still name
                    // it once the file is read back.
                    review.reviewedAt = Date(timeIntervalSince1970: review.reviewedAt.timeIntervalSince1970.rounded(.down))
                    if wasStabilised { review = review.applyingPlan(at: review.reviewedAt) }
                    if !automatic { try review.write(inSourceFolder: sourceFolder) }
                    LLog("framing: burst \(tag)\(automatic ? " (automatic, not written)" : "")\(wasStabilised ? " (stabilisation kept)" : "") — \(result.summary)")
                    return .success(review)
                } catch {
                    return .failure(error)
                }
            }.value
            guard let self else { return }
            self.runs[id] = nil
            self.cancelFlags[id] = nil
            self.tasks[id] = nil
            switch outcome {
            case .success(let review):
                self.reviews[id] = review
                self.loadedIDs.insert(id)
                if !automatic { self.onReviewWritten?(id) }
            case .failure(let error):
                if !(error is CancellationError) {
                    self.failures[id] = (error as? LapseError)?.errorDescription ?? error.localizedDescription
                }
            }
        }
        tasks[id] = task
    }

    func cancel(id: UUID) {
        cancelFlags[id]?.cancel()
    }

    // MARK: - Committing

    /// Commits the review's plan as metadata: `stabilisation` in the sidecar.
    /// Nothing on disk but that file changes.
    func stabilise(id: UUID, sourceFolder: URL) {
        guard let review = reviews[id] else { return }
        write(review.applyingPlan(), id: id, sourceFolder: sourceFolder)
    }

    func withdraw(id: UUID, sourceFolder: URL) {
        guard let review = reviews[id] else { return }
        write(review.withdrawingStabilisation(), id: id, sourceFolder: sourceFolder)
    }

    private func write(_ review: FramingReview, id: UUID, sourceFolder: URL) {
        reviews[id] = review
        Task.detached(priority: .utility) {
            do {
                try review.write(inSourceFolder: sourceFolder)
                await MainActor.run { FramingReviewStore.shared.onReviewWritten?(id) }
            } catch {
                await MainActor.run {
                    FramingReviewStore.shared.failures[id] = error.localizedDescription
                }
            }
        }
    }

    // MARK: - Copy

    /// The Originals row's one-line verdict.
    static func rowSummary(_ review: FramingReview) -> String {
        let when = reviewedWhen(review.reviewedAt)
        switch review.verdict {
        case .recommended:
            let peak = review.events.map(\.peakPixels).max() ?? 0
            let knocks = review.events.count
            return "\(knocks) knock\(knocks == 1 ? "" : "s") · largest \(String(format: "%.1f", peak)) px · locking crops \(percent(review.plan.cropFraction)) · \(when)"
        case .steady:
            let held = max(review.plan.insetX, review.plan.insetY) * 2
            return "Framing held within \(String(format: "%.1f", held)) px · \(when)"
        case .inconclusive:
            return "Could not judge the framing · \(when)"
        }
    }

    /// A burst analysis's one line: how far the frames moved, what was left
    /// out, and when.
    static func burstRowSummary(_ review: FramingReview) -> String {
        guard let burst = review.burst else { return rowSummary(review) }
        let when = reviewedWhen(review.reviewedAt)
        let left = review.frames.filter { $0.dropReason != nil }.count
        let leftCopy = left > 0 ? " · \(left) left out" : ""
        switch review.verdict {
        case .recommended:
            return "\(burst.keptFrames) frames · moved up to \(String(format: "%.1f", burst.maxShiftPixels)) px, \(String(format: "%.2f", burst.maxDegrees))°\(leftCopy) · \(when)"
        case .steady:
            return "\(burst.keptFrames) frames · already steady\(leftCopy) · \(when)"
        case .inconclusive:
            return "Too few frames matched to stack · \(when)"
        }
    }

    static func percent(_ fraction: Double) -> String {
        String(format: "%.1f%%", fraction * 100)
    }

    static func reviewedWhen(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) {
            return "today"
        }
        if Calendar.current.isDateInYesterday(date) {
            return "yesterday"
        }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    static func reviewedAt(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDateInToday(date) { return "today at \(time)" }
        if Calendar.current.isDateInYesterday(date) { return "yesterday at \(time)" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}
