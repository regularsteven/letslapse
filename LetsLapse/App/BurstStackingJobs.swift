import CoreImage
import Foundation
import ImageIO
import LetsLapseKit
#if os(iOS)
import UIKit
#endif

// Burst stacking in the app (docs/burst-stacking.md › In the app, › The
// photo as a recipe). Two kinds of work, one queue:
//
// - **The photo.** A Photo burst's photo is a recipe — lined up or not
//   (`framing.json`'s Stabilise), long exposure or denoise
//   (`CaptureProject.photoMerge`) — and the picture is a cache of it: a blend
//   of role `photo`, which `heroImageURL` prefers, so the hero, the editor,
//   the tiles, Share and the poster all follow. `reconcilePhoto` renders it
//   when the recipe changes and drops it when the recipe is "as shot" again;
//   the capture-time stack is never touched.
// - **Outputs.** Crowd removal and an interval's Brighten make pictures kept
//   beside the project's other outputs (*Made from the frames*).
//
// Nothing here changes a frame. A rendered stack is a 10-bit HEIC at the
// frames' own size (raw frames make a DNG).

/// The stack jobs: one at a time, with progress for the rows that started
/// them. A job that the app leaves behind in the background stops (iOS runs
/// no GPU work there and the decode is on the GPU) and says so; a photo
/// render starts again when the app comes back.
@MainActor
final class StackJobStore: ObservableObject {
    static let shared = StackJobStore()

    /// What a Photo burst's photo should be made of now.
    struct PhotoTarget: Equatable {
        /// `.stabilised` (the long exposure, lined up) or `.denoise`.
        var kind: StackRecipe.Kind
        /// The frames asked for, capture order (the ones not hidden).
        var frames: [String]
        /// The committed analysis it lines up on; nil measures afresh.
        var analysis: Date?

        /// True when `recipe` made this picture.
        func matches(_ recipe: StackRecipe?) -> Bool {
            guard let recipe, recipe.kind == kind, recipe.requestedFrames == frames,
                  recipe.engine == StackRecipe.engineVersion else { return false }
            switch (analysis, recipe.analysisReviewedAt) {
            case (nil, nil): return true
            // `framing.json` keeps whole seconds; the analysis is stamped on
            // a whole second, so this only forgives a file written before.
            case let (a?, b?): return abs(a.timeIntervalSince(b)) < 1
            default: return false
            }
        }
    }

    struct Job: Equatable {
        var captureID: UUID
        var kind: StackRecipe.Kind
        /// Set for the photo's own render.
        var photo: PhotoTarget?
        var progress: Double
        var startedAt: Date
    }

    /// The job running now, if any.
    @Published private(set) var current: Job?
    /// Jobs waiting behind it.
    @Published private(set) var waiting: [Job] = []
    /// The last thing that went wrong, per project — shown in the row of
    /// the tool it happened to (`photo` failures under the photo's rows).
    struct Failure: Equatable {
        var kind: StackRecipe.Kind
        var isPhoto: Bool
        var message: String
    }
    @Published private(set) var failures: [UUID: Failure] = [:]
    /// Brighten's last word on a project ("Exposure +1.3 EV").
    @Published private(set) var notes: [UUID: String] = [:]
    /// How many seconds each project's frames span (Remove crowd needs the
    /// people to have moved on), read once per project off the main actor.
    @Published private(set) var spans: [UUID: Double] = [:]
    private var spansAsked: Set<UUID> = []

    private var chain: Task<Void, Never>?
    private var cancelFlag: CancelFlag?
    private var stopReason: String?
    private var idleTimerWasOn = false
    private weak var model: AppModel?
    /// Photos whose render the background stopped: started again on return.
    private var resumeOnForeground: Set<UUID> = []
    /// The recipe each project's last failed photo render was for — not
    /// tried again by itself (`retryPhoto` does), or a broken frame would
    /// loop.
    private var failedTargets: [UUID: PhotoTarget] = [:]

    final class CancelFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
        func cancel() { lock.lock(); value = true; lock.unlock() }
    }

    /// Hops progress to the main actor at whole percents only: the engines
    /// report from worker threads, often.
    private final class ProgressGate: @unchecked Sendable {
        private let lock = NSLock()
        private var last = -1
        func admit(_ fraction: Double) -> Bool {
            let percent = Int(fraction * 100)
            lock.lock(); defer { lock.unlock() }
            guard percent > last else { return false }
            last = percent
            return true
        }
    }

    private init() {
        #if os(iOS)
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                StackJobStore.shared.stopAll(reason: "Stopped — LetsLapse went to the background. Start it again with the app open.")
            }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { StackJobStore.shared.resumePhotos() }
        }
        #endif
    }

    // MARK: - Reading

    func job(for captureID: UUID) -> Job? {
        if let current, current.captureID == captureID { return current }
        return waiting.first { $0.captureID == captureID }
    }

    /// An output job (not the photo) of `kind` on the project, running or
    /// waiting.
    func isBusy(_ kind: StackRecipe.Kind, for captureID: UUID) -> Bool {
        if let current, current.captureID == captureID, current.kind == kind, current.photo == nil { return true }
        return waiting.contains { $0.captureID == captureID && $0.kind == kind && $0.photo == nil }
    }

    /// The photo's own render on the project, running or waiting.
    func photoJob(for captureID: UUID) -> Job? {
        if let current, current.captureID == captureID, current.photo != nil { return current }
        return waiting.first { $0.captureID == captureID && $0.photo != nil }
    }

    var isRunningAnything: Bool { current != nil || !waiting.isEmpty }

    func failure(_ kind: StackRecipe.Kind, for captureID: UUID) -> String? {
        failures[captureID].flatMap { $0.kind == kind && !$0.isPhoto ? $0.message : nil }
    }

    /// Why the photo couldn't be made, if it couldn't.
    func photoFailure(for captureID: UUID) -> String? {
        failures[captureID].flatMap { $0.isPhoto ? $0.message : nil }
    }

    func note(for captureID: UUID) -> String? { notes[captureID] }

    // MARK: - Stopping

    /// Stops the running job and drops the waiting ones; a photo among them
    /// starts again when the app comes back.
    func stopAll(reason: String? = nil) {
        guard isRunningAnything else { return }
        stopReason = reason
        for job in waiting {
            if job.photo != nil { resumeOnForeground.insert(job.captureID); continue }
            if let reason { failures[job.captureID] = Failure(kind: job.kind, isPhoto: false, message: reason) }
        }
        if let current, current.photo != nil { resumeOnForeground.insert(current.captureID) }
        waiting = []
        cancelFlag?.cancel()
    }

    /// Stops `kind` on the project: the running job, or its place in line.
    func cancel(_ kind: StackRecipe.Kind, for captureID: UUID) {
        if let current, current.captureID == captureID, current.kind == kind, current.photo == nil {
            stopReason = nil
            cancelFlag?.cancel()
        } else {
            waiting.removeAll { $0.captureID == captureID && $0.kind == kind && $0.photo == nil }
        }
    }

    /// Drops the project's photo render, running or waiting — a newer
    /// recipe replaces it.
    private func dropPhotoJobs(for captureID: UUID) {
        waiting.removeAll { $0.captureID == captureID && $0.photo != nil }
        if let current, current.captureID == captureID, current.photo != nil {
            stopReason = nil
            cancelFlag?.cancel()
        }
    }

    private func resumePhotos() {
        guard let model, !resumeOnForeground.isEmpty else { return }
        let ids = resumeOnForeground
        resumeOnForeground = []
        for id in ids {
            if let capture = model.capture(id: id) { reconcilePhoto(capture, model: model) }
        }
    }

    /// Reads the span of the project's frames once (their capture times).
    func loadSpan(for capture: AppModel.CaptureProject, model: AppModel) {
        guard !spansAsked.contains(capture.id) else { return }
        spansAsked.insert(capture.id)
        let frames = model.stackFrames(for: capture)
        guard frames.count >= 2 else { return }
        let id = capture.id
        Task.detached(priority: .utility) {
            guard let times = CrowdRemoval.captureTimes(frames), let first = times.min(), let last = times.max() else { return }
            let span = last.timeIntervalSince(first)
            await MainActor.run { StackJobStore.shared.spans[id] = span }
        }
    }

    // MARK: - The photo

    /// What the burst's photo should be made of now; nil when it is the
    /// photo as shot (not stabilised, not denoised).
    func photoTarget(for capture: AppModel.CaptureProject, model: AppModel) -> PhotoTarget? {
        guard capture.isPhotoCapture else { return nil }
        let review = FramingReviewStore.shared.review(for: capture.id).flatMap { $0.burst != nil ? $0 : nil }
        // An analysis holds at the turns it was measured at: the decoders
        // turn the frames (Rotate 90° is a record).
        let stabilised = review.map {
            $0.isStabilisationCurrent && ($0.quarterTurns ?? 0) == QuarterTurns.normalized(capture.quarterTurns ?? 0)
        } ?? false
        let denoise = capture.photoMerge == StackRecipe.Kind.denoise.rawValue
        guard stabilised || denoise else { return nil }
        return PhotoTarget(
            kind: denoise ? .denoise : .stabilised,
            frames: model.stackFrames(for: capture).map(\.lastPathComponent),
            analysis: stabilised ? review?.reviewedAt : nil)
    }

    /// Brings the burst's photo in line with its recipe: keeps a render
    /// that matches (here or on PicPlace — never a second one for the same
    /// recipe), renders one that doesn't, and drops the render when the
    /// recipe is "as shot" again. Safe to call as often as the screen likes.
    func reconcilePhoto(_ capture: AppModel.CaptureProject, model: AppModel) {
        self.model = model
        guard capture.isPhotoCapture, FramingReviewStore.shared.isLoaded(capture.id),
              !FramingReviewStore.shared.isMeasuring(capture.id) else { return }
        let renders = model.photoRenders(for: capture)
        guard let target = photoTarget(for: capture, model: model) else {
            dropPhotoJobs(for: capture.id)
            for render in renders { retire(render, of: capture, model: model, why: "the photo is as shot again") }
            return
        }
        if let keep = renders.first(where: { target.matches($0.stack) }) {
            dropPhotoJobs(for: capture.id)
            for render in renders where render.id != keep.id {
                retire(render, of: capture, model: model, why: "replaced by \(keep.outputFileName)")
            }
            return
        }
        if let job = photoJob(for: capture.id), job.photo == target { return }
        dropPhotoJobs(for: capture.id)
        guard target.frames.count >= 2 else { return }
        if photoFailure(for: capture.id) != nil, failedTargets[capture.id] == target { return }
        start(target.kind, for: capture, model: model, photo: target)
    }

    /// *Try again* after a failed photo render.
    func retryPhoto(_ capture: AppModel.CaptureProject, model: AppModel) {
        failedTargets[capture.id] = nil
        if photoFailure(for: capture.id) != nil { failures[capture.id] = nil }
        reconcilePhoto(capture, model: model)
    }

    private func retire(_ render: AppModel.BlendProject, of capture: AppModel.CaptureProject, model: AppModel, why: String) {
        do {
            try model.deleteBlend(render)
            LLog("stack: \(capture.displayTitle) — photo render \(render.outputFileName) retired, \(why)")
        } catch {
            LLog("stack: \(capture.displayTitle) — couldn't retire \(render.outputFileName): \(error.localizedDescription)")
        }
    }

    // MARK: - Brighten (a Photo burst)

    /// Brighten on a burst's photo: the frames' light added together is N ×
    /// their average, so on the stacked photo it is Exposure — written to the
    /// grade, instant, undone in Edit ▸ Light. How much: enough to bring the
    /// picture's middle (its median luminance) up to middle grey, never more
    /// than the N frames hold (log2 N stops). Highlights are not the guide —
    /// a night scene's lamps clip in every frame, and the sum clips them too.
    func brightenPhoto(_ capture: AppModel.CaptureProject, model: AppModel) {
        guard let url = model.heroImageURL(for: capture) else { return }
        let frames = max(2, capture.sourceMediaCount)
        let id = capture.id
        notes[id] = "Measuring the photo…"
        Task.detached(priority: .userInitiated) {
            let middle = Self.medianLuminance(of: url)
            await MainActor.run {
                guard let capture = model.capture(id: id) else { return }
                guard let middle, middle > 0 else {
                    StackJobStore.shared.notes[id] = "Couldn\u{2019}t read the photo"
                    return
                }
                let stops = min(log2(Double(frames)), max(0, log2(Self.middleGrey / Double(middle))))
                let rounded = Float((stops * 20).rounded() / 20)
                var adjustments = model.photoAdjustments(for: capture)
                guard rounded >= 0.05 else {
                    StackJobStore.shared.notes[id] = "Already bright \u{2014} Exposure left as it is"
                    LLog("brighten: \(capture.displayTitle) — middle at \(String(format: "%.3f", middle)), nothing to add")
                    return
                }
                let before = adjustments.exposure
                adjustments.exposure = min(PhotoAdjustments.exposureRange.upperBound, rounded)
                let preset = model.photoPreset(for: capture)
                let timeline = model.gradeTimeline(for: capture)
                let state = PresetStateResolver.resolve(
                    preset: preset, adjustments: adjustments, timeline: timeline,
                    anchor: model.presetState(for: capture), customPresets: CustomPresetStore.shared.presets)
                model.setPhotoGrade(preset: preset, adjustments: adjustments, state: state, timeline: timeline, for: capture)
                StackJobStore.shared.notes[id] = "Exposure +\(String(format: "%.2f", adjustments.exposure)) EV \u{00B7} change it in Edit \u{25B8} Light"
                LLog("brighten: \(capture.displayTitle) — middle at \(String(format: "%.3f", middle)), \(frames) frames → exposure \(before) → +\(adjustments.exposure) EV")
            }
        }
    }

    /// Middle grey, linear.
    nonisolated static let middleGrey = 0.18

    /// The picture's median luminance, linear 0…1, from a 512-pixel read.
    nonisolated static func medianLuminance(of url: URL) -> Float? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 512,
                  kCGImageSourceCreateThumbnailWithTransform: true,
              ] as CFDictionary) else { return nil }
        let width = thumb.width, height = thumb.height
        var pixels = [Float](repeating: 0, count: width * height * 4)
        let linear = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!
        let context = CIContext(options: [.workingColorSpace: linear, .cacheIntermediates: false])
        pixels.withUnsafeMutableBytes { raw in
            context.render(CIImage(cgImage: thumb), toBitmap: raw.baseAddress!, rowBytes: width * 16,
                           bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBAf, colorSpace: linear)
        }
        var luma: [Float] = []
        luma.reserveCapacity(width * height)
        for p in stride(from: 0, to: pixels.count, by: 4) {
            luma.append(0.2126 * pixels[p] + 0.7152 * pixels[p + 1] + 0.0722 * pixels[p + 2])
        }
        luma.sort()
        return luma.isEmpty ? nil : luma[luma.count / 2]
    }

    // MARK: - Running

    /// Queues `kind` on `capture` — an output, or with `photo` the photo's
    /// own render; returns the task that finishes with it.
    @discardableResult
    func start(_ kind: StackRecipe.Kind, for capture: AppModel.CaptureProject, model: AppModel, photo: PhotoTarget? = nil) -> Task<Void, Never> {
        self.model = model
        if let failure = failures[capture.id], failure.kind == kind, failure.isPhoto == (photo != nil) { failures[capture.id] = nil }
        let job = Job(captureID: capture.id, kind: kind, photo: photo, progress: 0, startedAt: Date())
        waiting.append(job)
        let previous = chain
        let task = Task { [weak self, weak model] in
            await previous?.value
            guard let self, let model else { return }
            guard let index = self.waiting.firstIndex(where: { $0 == job }) else { return }
            var running = self.waiting.remove(at: index)
            running.startedAt = Date()
            self.current = running
            await self.run(running, model: model)
            self.current = nil
        }
        chain = task
        return task
    }

    private func run(_ job: Job, model: AppModel) async {
        guard let capture = model.capture(id: job.captureID) else { return }
        let title = capture.displayTitle
        var frames = model.stackFrames(for: capture)
        // An interval's Brighten adds the first frames' light — the
        // brightening test's frames come first (docs/burst-stacking.md §4).
        if job.kind == .brighten, !capture.isPhotoCapture { frames = Array(frames.prefix(Self.intervalBrightenFrames)) }
        guard frames.count >= 2 else {
            failures[job.captureID] = Failure(kind: job.kind, isPhoto: job.photo != nil, message: "Needs at least two frames on \(PicPlaceController.deviceWord)")
            return
        }
        // A stabilised burst stacks on the committed analysis.
        var alignment: BurstAlignment.Result?
        var analysisDate: Date?
        let wantsAnalysis = job.photo.map { $0.analysis != nil } ?? (job.kind != .crowd)
        if wantsAnalysis, let review = FramingReviewStore.shared.review(for: capture.id), review.burst != nil,
           review.isStabilisationCurrent,
           (review.quarterTurns ?? 0) == QuarterTurns.normalized(capture.quarterTurns ?? 0),
           let committed = review.burstAlignment(forNames: frames.map(\.lastPathComponent)) {
            alignment = committed
            analysisDate = review.reviewedAt
        }
        LLog("stack: \(job.photo != nil ? "photo (\(job.kind.rawValue))" : job.kind.rawValue) on \(title) — \(frames.count) frames\(alignment != nil ? " · stabilised" : "")")
        let flag = CancelFlag()
        cancelFlag = flag
        stopReason = nil
        keepAwake(true)
        defer { keepAwake(false); cancelFlag = nil }
        let gate = ProgressGate()
        let captureID = job.captureID
        let kind = job.kind
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("LetsLapse-stack-out-\(UUID().uuidString)", isDirectory: true)
        let reports = StorageRoot.logsURL.appendingPathComponent("stacks", isDirectory: true)
        let progress: @Sendable (Double) -> Void = { fraction in
            guard gate.admit(fraction) else { return }
            Task { @MainActor in
                if StackJobStore.shared.current?.captureID == captureID {
                    StackJobStore.shared.current?.progress = fraction
                }
            }
        }
        let outcome: Result<BurstStacking.Output, Error> = await Task.detached(priority: .userInitiated) {
            let log: (String) -> Void = { LLog($0) }
            do {
                try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
                let output: BurstStacking.Output
                if kind == .crowd {
                    var configuration = CrowdRemoval.Configuration()
                    configuration.pictureFormat = .heic10
                    configuration.scaleBackToFrame = true
                    output = try CrowdRemoval.run(
                        urls: frames, output: scratch.appendingPathComponent("stack"), configuration: configuration,
                        log: log, progress: progress, isCancelled: { flag.isCancelled })
                } else {
                    var configuration = BurstStacking.DenoiseConfiguration()
                    configuration.pictureFormat = .heic10
                    configuration.scaleBackToFrame = true
                    output = try BurstStacking.render(
                        kind, urls: frames, output: scratch.appendingPathComponent("stack"),
                        alignment: alignment, analysis: analysisDate, configuration: configuration, log: log,
                        progress: progress, isCancelled: { flag.isCancelled })
                }
                // The run's numbers stay in the log folder for tuning.
                try? FileManager.default.createDirectory(at: reports, withIntermediateDirectories: true)
                try? output.report.write(to: reports.appendingPathComponent(
                    "\(captureID.uuidString.prefix(8))-\(kind.rawValue)-\(Int(Date().timeIntervalSince1970)).json"))
                return .success(output)
            } catch {
                return .failure(error)
            }
        }.value
        defer { try? FileManager.default.removeItem(at: scratch) }
        switch outcome {
        case .success(let output):
            guard let current = model.capture(id: captureID) else { return }
            if let asked = job.photo {
                // The recipe may have moved on while this rendered (Undo, the
                // other merge, a frame hidden): only the picture still asked
                // for becomes the photo.
                guard photoTarget(for: current, model: model) == asked else {
                    LLog("stack: \(title) — photo render no longer what is asked for; set aside")
                    reconcilePhoto(current, model: model)
                    return
                }
                // A picture whose recipe would not match what asked for it
                // would be rendered again on every look: say so instead.
                guard asked.matches(output.report.recipe) else {
                    failedTargets[captureID] = asked
                    failures[captureID] = Failure(kind: kind, isPhoto: true, message: "The photo came out unlike its recipe — not used")
                    LLog("stack: \(title) — photo render's recipe doesn't match the ask (\(output.report.recipe?.requestedFrames.count ?? 0) of \(asked.frames.count) frames, analysis \(String(describing: output.report.recipe?.analysisReviewedAt)) vs \(String(describing: asked.analysis)))")
                    return
                }
            }
            do {
                let blend = try model.storeStackOutput(
                    output.url, for: current, role: job.photo != nil ? .photo : BlendRole(stack: kind),
                    summary: output.report.summary, recipe: output.report.recipe)
                LLog("stack: \(title) → \(blend.outputFileName) (\(blend.summary)) in \(String(format: "%.1f", output.report.totalSeconds)) s\(job.photo != nil ? " — now the photo" : "")")
                if job.photo != nil, let after = model.capture(id: captureID) {
                    reconcilePhoto(after, model: model)
                }
            } catch {
                failures[captureID] = Failure(kind: kind, isPhoto: job.photo != nil, message: "Couldn't keep the result: \(error.localizedDescription)")
                LLog("stack: \(title) — couldn't store the output: \(error.localizedDescription)")
            }
        case .failure(let error):
            if error is CancellationError || flag.isCancelled {
                if let stopReason, job.photo == nil {
                    failures[captureID] = Failure(kind: kind, isPhoto: false, message: stopReason)
                }
                LLog("stack: \(kind.rawValue) on \(title) stopped — \(stopReason ?? "cancelled")")
            } else {
                let message = (error as? LapseError)?.errorDescription ?? error.localizedDescription
                failures[captureID] = Failure(kind: kind, isPhoto: job.photo != nil, message: message)
                if let asked = job.photo { failedTargets[captureID] = asked }
                LLog("stack: \(kind.rawValue) on \(title) failed — \(message)")
            }
        }
    }

    /// How many frames an interval's Brighten adds together.
    static let intervalBrightenFrames = 30

    /// Holds the screen on while a job runs — a lock would stop the GPU.
    /// Gives it back only if it was off before, so a camera screen's own
    /// hold is never undone.
    private func keepAwake(_ on: Bool) {
        #if os(iOS)
        if on {
            idleTimerWasOn = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
        } else if !idleTimerWasOn {
            UIApplication.shared.isIdleTimerDisabled = false
        }
        #endif
    }
}

extension AppModel {
    /// What `LL_STACK` can press: the Burst frames rows and the outputs.
    enum StackJob: String {
        /// The analysis pair and the photo's recipe.
        case analyse, stabilise, undo, denoise, longexposure
        /// Brighten: a burst's auto exposure; an interval's output.
        case brighten
        /// Outputs.
        case crowd
        /// The dark-scene experiment's report (`Logs/brightening/`).
        case report
    }

    /// The still frames a stack reads, in capture order: the frames the
    /// person hasn't hidden (`visibleFrameURLs`), and only those on this
    /// device. Empty for a video.
    func stackFrames(for capture: CaptureProject) -> [URL] {
        guard capture.kind == .photos else { return [] }
        let stills: Set<String> = ["dng", "jpg", "jpeg", "heic", "heif", "png", "tif", "tiff", "arw", "cr2", "cr3", "nef", "raf", "orf", "rw2"]
        return visibleFrameURLs(for: capture)
            .filter { stills.contains($0.pathExtension.lowercased()) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The burst's photo renders (role `photo`), newest first — one, unless
    /// two devices rendered the same recipe at once.
    func photoRenders(for capture: CaptureProject) -> [BlendProject] {
        store.allBlends(for: capture.id)
            .filter { $0.deletedAt == nil && $0.isPhotoRender }
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// The burst's current photo render, if any — `heroImageURL` shows it
    /// while its file is here.
    func photoRender(for capture: CaptureProject) -> BlendProject? {
        guard capture.isPhotoCapture else { return nil }
        return photoRenders(for: capture).first
    }

    /// Which picture is the photo, for the poster's and the working copy's
    /// tokens: nothing for a photo as shot (so no existing token moves), the
    /// render's id once the photo is one — a new photo re-renders both.
    func photoRenderTokenSuffix(for capture: CaptureProject) -> String {
        photoRender(for: capture).map { "|p\($0.id.uuidString.prefix(8))" } ?? ""
    }

    /// Long exposure (nil) or denoise: the photo's merge, an edit like any
    /// other. The photo follows (`StackJobStore.reconcilePhoto`).
    func setPhotoMerge(_ merge: StackRecipe.Kind?, for capture: CaptureProject) {
        let value = merge?.rawValue
        guard capture.photoMerge != value else { return }
        let now = Date()
        do {
            try store.update(capture.id) { document in
                document.capture.photoMerge = value
                document.capture.modifiedAt = now
                document.capture.modifiedBy = DeviceIdentity.id
            }
        } catch {
            LLog("stack: \(capture.displayTitle) — couldn't write the merge: \(error.localizedDescription)")
            return
        }
        noteIndexChanged()
        LLog("stack: \(capture.displayTitle) — photo merge \(value ?? "long exposure")")
        if let written = self.capture(id: capture.id) { StackJobStore.shared.reconcilePhoto(written, model: self) }
    }

    /// The hook's door: the Burst frames rows, as a finger would press them.
    func runStackJob(_ job: StackJob, for capture: CaptureProject, counts: [Int]? = nil) {
        let framing = FramingReviewStore.shared
        let folder = sourceFolderURL(for: capture)
        switch job {
        case .analyse:
            framing.startBurstReview(id: capture.id, urls: stackFrames(for: capture), sourceFolder: folder)
        case .stabilise:
            framing.stabilise(id: capture.id, sourceFolder: folder)
            StackJobStore.shared.reconcilePhoto(capture, model: self)
        case .undo:
            framing.withdraw(id: capture.id, sourceFolder: folder)
            StackJobStore.shared.reconcilePhoto(capture, model: self)
        case .denoise:
            setPhotoMerge(.denoise, for: capture)
        case .longexposure:
            setPhotoMerge(nil, for: capture)
        case .brighten:
            if capture.isPhotoCapture {
                StackJobStore.shared.brightenPhoto(capture, model: self)
            } else {
                StackJobStore.shared.start(.brighten, for: capture, model: self)
            }
        case .crowd:
            StackJobStore.shared.start(.crowd, for: capture, model: self)
        case .report:
            let frames = stackFrames(for: capture)
            let title = capture.displayTitle
            let directory = StorageRoot.logsURL.appendingPathComponent("brightening", isDirectory: true)
                .appendingPathComponent("\(capture.id.uuidString.prefix(8))-\(ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: ""))", isDirectory: true)
            Task.detached(priority: .userInitiated) {
                var configuration = BrighteningStack.Configuration()
                if let counts { configuration.counts = counts }
                do {
                    let report = try BrighteningStack.run(urls: frames, directory: directory, configuration: configuration, log: { LLog($0) })
                    LLog("brighten: \(title) → \(directory.path)/report.html (\(String(format: "%.1f", report.totalSeconds)) s)")
                } catch {
                    LLog("brighten: \(title) failed — \(error.localizedDescription)")
                }
            }
        }
    }

    /// Stores a stack's picture as one of the project's outputs: `blends/`,
    /// an image record with its recipe and a `role` naming the stack, the
    /// project stamped as edited (a new output is an edit, as a new blend is).
    func storeStackOutput(
        _ file: URL, for capture: CaptureProject, role: BlendRole, summary: String, recipe: StackRecipe? = nil
    ) throws -> BlendProject {
        let id = UUID()
        let outputFileName = "blends/\(id.uuidString).\(file.pathExtension.lowercased())"
        let destination = projectFolderURL(for: capture).appendingPathComponent(outputFileName)
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: file, to: destination)
        // The converter's size, not ImageIO's: on iOS a DNG's header gives
        // its embedded preview (1004×752 was recorded for a 4016×3008 stack).
        let size = StackFrameDecoder.pixelSize(of: destination)
        let turns = QuarterTurns.normalized(capture.quarterTurns ?? 0)
        var blend = BlendProject(
            id: id, captureID: capture.id, kind: .image, createdAt: Date(),
            outputFileName: outputFileName,
            summary: [summary, size.map { "\($0.width)×\($0.height)" }].compactMap { $0 }.joined(separator: " · "),
            compressionRatio: nil, outputFPS: nil,
            linearLight: true, useRamp: false, rampStart: 1, rampEnd: 1,
            curve: BlendCurve.linear.rawValue,
            width: size?.width, height: size?.height, inputFrames: recipe?.frames.count, outputFrames: 1)
        blend.renderedQuarterTurns = turns == 0 ? nil : turns
        blend.role = role.rawValue
        blend.stack = recipe
        do {
            try store.update(capture.id) { document in
                document.blends.append(blend)
                document.capture.modifiedAt = Date()
                document.capture.modifiedBy = DeviceIdentity.id
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
        noteFilesChanged(for: capture.id)
        if let current = self.capture(id: capture.id) {
            recordAssets(for: current, extractMetadata: false)
        }
        noteIndexChanged()
        return blend
    }
}
