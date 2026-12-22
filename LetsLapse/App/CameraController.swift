import Foundation
import AVFoundation
import CoreLocation
import ImageIO
import LetsLapseKit
#if os(iOS)
import UIKit
#endif

/// Temporary capture diagnostics. Flip `captureDiagEnabled` off to silence.
/// Everything is tagged 🎥LL so it's easy to filter in the Xcode console.
/// Each line is prefixed with a rolling seconds timer so delays are visible as
/// the gap between two lines.
let captureDiagEnabled = true
@inline(__always) func LLog(_ message: @autoclosure () -> String) {
    if captureDiagEnabled {
        let t = ProcessInfo.processInfo.systemUptime.truncatingRemainder(dividingBy: 1000)
        let line = String(format: "🎥LL %7.3f %@", t, message())
        print(line)
        LLogFileSink.shared.append(line)
    }
}

/// The console, kept: every `LLog` line also lands in
/// `Logs/console-<launch>.log` under the storage root, so a run's narrative
/// survives the run. Until 2026-09-05 the diagnostics that name WHY a
/// Holy Grail write was refused, which physical lens a virtual camera was
/// locked to, and whether a ramp ever recovered existed only on an attached
/// Xcode console — and the one shoot that needed them had nobody attached
/// (`docs/fieldtests/2026-09-04-ladder-readout-runaway.md`).
///
/// One file per process launch, appended on a serial background queue (the
/// callers are the session queue and the blend queues; nothing here blocks
/// them), capped at `byteLimit` so a runaway logger cannot fill the disk,
/// and the oldest files pruned so the folder holds the last `keepFiles`
/// launches. Wall-clock stamps go in beside the uptime one `LLog` already
/// carries, because the uptime re-anchors around 1000 s and has been misread
/// as an app restart before.
final class LLogFileSink {
    static let shared = LLogFileSink()

    static let byteLimit = 8 << 20
    static let keepFiles = 12

    private let queue = DispatchQueue(label: "com.letslapse.llog.sink", qos: .utility)
    private var handle: FileHandle?
    private var bytesWritten = 0
    private var opened = false
    private var capped = false
    private let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    func append(_ line: String) {
        let wall = stamp.string(from: Date())
        queue.async { self.write("\(wall) \(line)\n") }
    }

    private func write(_ text: String) {
        if !opened { open() }
        guard let handle, !capped, let data = text.data(using: .utf8) else { return }
        if bytesWritten + data.count > Self.byteLimit {
            capped = true
            try? handle.write(contentsOf: Data("…console log capped at \(Self.byteLimit) bytes\n".utf8))
            return
        }
        try? handle.write(contentsOf: data)
        bytesWritten += data.count
    }

    private func open() {
        opened = true
        let directory = StorageRoot.logsURL
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let url = directory.appendingPathComponent("console-\(formatter.string(from: Date())).log")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try? FileHandle(forWritingTo: url)
        prune(in: directory, keeping: url)
    }

    /// Oldest console logs beyond `keepFiles` go; nothing else in `Logs/`
    /// is touched (the experiment and ladder logs are the bench's).
    private func prune(in directory: URL, keeping current: URL) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        let logs = names.filter { $0.hasPrefix("console-") && $0.hasSuffix(".log") }
            .sorted(by: >)
        for name in logs.dropFirst(Self.keepFiles) where name != current.lastPathComponent {
            try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
        }
    }
}

/// Owns the AVCaptureSession for both capture modes: movie recording and
/// interval photo capture for stacking.
/// Session work runs on a dedicated queue; published state hops to main.
final class CameraController: NSObject, ObservableObject {
    /// Legacy lens vocabulary. No longer the chip model — stops are derived
    /// from hardware at runtime (CaptureOptics.swift) — but kept for the
    /// manage-resolutions probe and the remembered-lens migration.
    enum Lens: String, CaseIterable, Identifiable {
        #if os(iOS)
        case ultraWide
        #endif
        case wide
        #if os(iOS)
        case telephoto
        #endif

        var id: String { rawValue }

        var label: String {
            switch self {
            #if os(iOS)
            case .ultraWide: return "Ultra Wide"
            #endif
            case .wide: return "Wide (1x)"
            #if os(iOS)
            case .telephoto: return "Telephoto"
            #endif
            }
        }

        var deviceType: AVCaptureDevice.DeviceType {
            switch self {
            #if os(iOS)
            case .ultraWide: return .builtInUltraWideCamera
            #endif
            case .wide: return .builtInWideAngleCamera
            #if os(iOS)
            case .telephoto: return .builtInTelephotoCamera
            #endif
            }
        }
    }

    struct CaptureResolution: Identifiable, Hashable {
        var width: Int32
        var height: Int32
        var isProRes: Bool = false

        var id: String { isProRes ? "\(width)x\(height)-prores" : "\(width)x\(height)" }

        var label: String {
            switch (width, height) {
            case (3840, 2160): return "4K"
            case (1920, 1080): return "1080p"
            case (1280, 720): return "720p"
            default: return "\(width)x\(height)"
            }
        }

        /// The same frame in still-photo vocabulary: the video names
        /// ("4K", "1080p") belong to Video mode; stills state pixels.
        var stillLabel: String {
            "\(width)×\(height)"
        }

        /// "4:3" / "16:9" — the photographic ratios are matched with
        /// tolerance (sensors report a few extra readout pixels, 4224×3024),
        /// anything else reduces exactly.
        var aspectRatioLabel: String {
            let ratio = Double(width) / Double(max(height, 1))
            let common: [(label: String, value: Double)] = [
                ("4:3", 4.0 / 3.0), ("3:2", 1.5), ("16:9", 16.0 / 9.0), ("1:1", 1.0),
            ]
            if let match = common.first(where: { abs($0.value - ratio) < 0.02 }) {
                return match.label
            }
            func gcd(_ a: Int, _ b: Int) -> Int { b == 0 ? a : gcd(b, a % b) }
            let divisor = max(gcd(Int(width), Int(height)), 1)
            return "\(Int(width) / divisor):\(Int(height) / divisor)"
        }

        var pixelCount: Int64 {
            Int64(width) * Int64(height)
        }
    }

    /// A resolution the hardware offers, with the capability facts the
    /// manage-resolutions screen sections by. Probed straight from device
    /// format lists — no running session needed, so Settings can show the
    /// list without spinning up the camera.
    struct ResolutionCapability: Identifiable {
        var resolution: CaptureResolution
        var supportsStabilization: Bool
        var id: String { resolution.id }
    }

    /// Every resolution this device's cameras offer, mirroring the criteria
    /// `supportedFrameRatesByResolution` applies to the live format list
    /// (minimum frame, a usable frame rate) — minus its stabilization filter,
    /// which the manage screen presents as sections instead. Unioned across
    /// the back lenses so the list is the device's full vocabulary, not one
    /// lens's.
    static func resolutionCapabilities() -> [ResolutionCapability] {
        #if os(iOS)
        let devices = Lens.allCases.compactMap {
            AVCaptureDevice.default($0.deviceType, for: .video, position: .back)
        }
        #else
        // The camera the human picked in the Camera menu — Manage resolutions
        // must list what THIS camera offers, not the built-in webcam's list.
        let devices = CameraDevices.resolvedDevice().map { [$0] } ?? []
        #endif
        var candidates = preferredFrameRates
        if let custom = RecordingSettingsStore.customFrameRate, !candidates.contains(custom) {
            candidates.append(custom)
        }
        var byID: [String: ResolutionCapability] = [:]
        for device in devices {
            for format in device.formats {
                let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                guard dims.width >= 640, dims.height >= 480 else { continue }
                guard !supportedFrameRates(for: format, candidates: candidates).isEmpty else { continue }
                let subType = CMFormatDescriptionGetMediaSubType(format.formatDescription)
                let resolution = CaptureResolution(
                    width: dims.width,
                    height: dims.height,
                    isProRes: proResFourCCs.contains(subType)
                )
                #if os(iOS)
                // Mirrors `stabilizationMode(for:)` — cinematic or standard.
                let stabilized = format.isVideoStabilizationModeSupported(.cinematic)
                    || format.isVideoStabilizationModeSupported(.standard)
                #else
                let stabilized = false
                #endif
                let existing = byID[resolution.id]
                byID[resolution.id] = ResolutionCapability(
                    resolution: resolution,
                    supportsStabilization: (existing?.supportsStabilization ?? false) || stabilized
                )
            }
        }
        return byID.values.sorted {
            if $0.resolution.pixelCount == $1.resolution.pixelCount {
                if $0.resolution.width == $1.resolution.width {
                    return !$0.resolution.isProRes && $1.resolution.isProRes
                }
                return $0.resolution.width > $1.resolution.width
            }
            return $0.resolution.pixelCount > $1.resolution.pixelCount
        }
    }

    let session = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "com.letslapse.capture")

    /// The one rotation source for this camera (#44): preview and capture
    /// angles from an `AVCaptureDevice.RotationCoordinator` bound to the live
    /// device and the preview layer. Main-thread only — see `CaptureRotation`
    /// for the audit of everything that reads it.
    let rotation = CaptureRotationTracker(label: "capture")

    /// The tracker's angles, published so the capture screen re-lays its
    /// letterbox, overlays and Level against them.
    @Published private(set) var rotationAngles: CaptureRotationTracker.Angles = .initial
    /// Whether `rotationAngles` comes from a rotation coordinator rather than
    /// the no-camera fallback. Only a coordinator's preview angle knows a
    /// display whose reference is not the camera's (the Duo's inner screen),
    /// so the Level takes its interface turn from it only then.
    @Published private(set) var rotationIsCoordinated = false

    #if os(iOS)
    /// Last known capture angle, cached so the capture queue can read it
    /// without touching the main-thread-only tracker or UIKit — reading those
    /// from `sessionQueue` (e.g. the interval timer tick) crashes. Written on
    /// the main thread whenever the tracker's capture angle changes;
    /// lock-protected for cross-thread reads.
    private let orientationLock = NSLock()
    private var _latestCaptureAngle: CGFloat = CaptureRotationTracker.Angles.initial.capture
    private var latestCaptureAngle: CGFloat {
        get { orientationLock.lock(); defer { orientationLock.unlock() }; return _latestCaptureAngle }
        set { orientationLock.lock(); _latestCaptureAngle = newValue; orientationLock.unlock() }
    }
    private var latestCaptureOrientation: AVCaptureVideoOrientation {
        CaptureRotation.pose(forAngle: latestCaptureAngle)
    }

    /// Orientation locked at `startRecording` for every segment of the
    /// sequence — `stitchVideos` applies segment 0's transform to the whole
    /// composition, so segments must agree even if the device rotates mid-run.
    /// sessionQueue-confined.
    private var activeSequenceOrientation: AVCaptureVideoOrientation?
    #endif

    private let movieOutput = AVCaptureMovieFileOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private var videoInput: AVCaptureDeviceInput?
    private var audioInput: AVCaptureDeviceInput?
    private var videoDevice: AVCaptureDevice? {
        didSet {
            #if os(iOS)
            // Every input swap — configure, lens hand-off, the DNG path's
            // physical constituent — rebinds the rotation coordinator, which
            // is per device.
            guard videoDevice !== oldValue else { return }
            let device = videoDevice
            DispatchQueue.main.async { [weak self] in
                self?.rotation.attach(device: device)
            }
            #endif
        }
    }
    /// The device lens stops derive from and the standard world captures
    /// through: the virtual multi-cam where the hardware has one, else the
    /// plain wide/default device. Chosen once at configure. DNG work swaps
    /// the session input to a physical constituent (Bayer RAW is a
    /// physical-device capability — probe 2026-08-04), but stops keep
    /// deriving from this device. sessionQueue-confined.
    private var opticsDevice: AVCaptureDevice?
    /// Every stop the hardware yields, unfiltered. sessionQueue-confined.
    private var fullStops: [DerivedOpticsStop] = []
    /// The stop currently applied — sessionQueue-confined mirror of
    /// `selectedStop`. Format switches read it to re-assert zoom, because
    /// setting `activeFormat` resets `videoZoomFactor` to 1.
    private var currentStop: DerivedOpticsStop?
    /// Bayer RAW capability of the physical wide camera, probed once at
    /// configure before the optics input goes in. The virtual device always
    /// reports none, so this cache is what the DNG gate reads while the
    /// standard world is active. sessionQueue-confined.
    private var wideRAWProbe: (supported: Bool, sensor: CaptureResolution?) = (false, nil)
    /// Which burst rates each recording configuration can reach without the
    /// framing changing, probed once at configure from format metadata and
    /// cached across launches. Optional so a launch that somehow skipped the
    /// probe falls back to the live format scan rather than showing no rates
    /// at all. sessionQueue-confined.
    private var capabilityMatrix: DeviceCapabilityMatrix?
    /// The one lens a movie run records on, and the zoom factor that
    /// reproduces the selected stop on it. Taken at `startRecording`, held
    /// until `resetLiveCaptureState`. While it holds, nothing may swap the
    /// session input or re-derive zoom in virtual-device factor space — a
    /// shoot ends on the lens it started on. sessionQueue-confined.
    private var sequenceLensPin: (device: AVCaptureDevice, zoomFactor: CGFloat)?
    /// True while a ramped blend run (Dynamic / Ladder, JPEG) holds the lens
    /// pin above — its teardown releases it, the way a video take's does.
    /// sessionQueue-confined.
    private var rampRunHoldsLensPin = false
    /// A Photo or Interval run (`startInterval`) took the stop's lens and gives
    /// it back when it finishes. sessionQueue-confined.
    private var stillsRunHoldsLensPin = false
    /// A run proved a format refuses its output (`FormatOutputLedger`); the
    /// menus are rebuilt without it once the run is over. sessionQueue-confined.
    private var formatRefusalLearnedThisRun = false
    /// Stop factor to restore once stops are derived (remembered settings).
    private var preferredStopFactor: Double?
    /// Last-applied "Enhanced lenses" setting, so reconcile re-derives when
    /// Settings changed it while the capture screen was away.
    private var lastEnhancedLensesEnabled = CaptureOpticsStore.enhancedLensesEnabled
    private var selectedPhotoDimensions: CMVideoDimensions?
    private var intervalTimer: DispatchSourceTimer?
    private var photoDirectory: URL?
    private var photoURLs: [URL] = []   // sessionQueue-confined
    // Photo-mode frame cap: stop after this many stills land. nil = an
    // open-ended Interval shoot. `intervalFramesRequested` counts capture
    // requests so the repeating timer stops scheduling once the burst is out
    // (photos land asynchronously, so requests, not writes, gate scheduling).
    // `intervalActive` guards the finish path so a cap-reached finish and a
    // user stop can't both emit. All three are sessionQueue-confined.
    private var intervalFrameCap: Int?
    private var intervalFramesRequested = 0
    private var intervalActive = false
    /// A run's still requests that `PhotoRequestPreflight` corrected or
    /// refused — logged once a run, not once a tick. sessionQueue-confined.
    private var intervalStillSizeNoted = false
    private var intervalStillsRefused = 0
    private var intervalStillRefusal: String?
    /// The per-frame capture sidecar for runs on the plain photo-output timer:
    /// EVERY interval-style shoot writes `frames.timestamps` now, not just the
    /// ramped ones, so a finished project always knows its own pacing. The
    /// blend pipelines write their own (see
    /// `LiveBlendController.Configuration.writesFrameTimestamps`); Holy Grail
    /// and Scanner keep their richer writers below. sessionQueue-confined.
    private var intervalWriter: FrameTimestampWriter?
    /// The plain still path's session document — what the blend pipelines
    /// have always written and this path never did, so a Photo-mode capture
    /// carried no record of its lens, format or the phone's temperature
    /// (2026-09-11). Opened at `startInterval`, one entry per still that
    /// lands (the photo's own EXIF), written into the staging directory at
    /// the finish, where registration picks it up. sessionQueue-confined.
    private var plainRunLog: PlainRunLog?
    /// The project id of the run in progress, minted when it starts (Phase 1
    /// W10). Threaded into the blend controllers as their `sessionID`, into
    /// the experiment log's header as `originID`, into the capture session
    /// log's `capture_start` as `projectID`, and handed to registration as
    /// the project's `id` and `originID` — so every record a run writes can
    /// be joined to its project without the folder path. Written on the
    /// session queue at run start, read on the main thread when the run
    /// hands its files over.
    let runIdentity = RunIdentity()
    final class RunIdentity: @unchecked Sendable {
        private let lock = NSLock()
        private var value: UUID?
        var current: UUID? { lock.lock(); defer { lock.unlock() }; return value }
        @discardableResult func mint() -> UUID {
            let id = UUID()
            lock.lock(); value = id; lock.unlock()
            return id
        }
    }
    struct PlainRunLog {
        var sessionID = UUID().uuidString
        var startedAt = Date()
        var conditions: CaptureExposureLog.Conditions
        var entries: [CaptureExposureLog.Entry] = []
        var issues: [CaptureExposureLog.Issue] = []
        /// Photo mode's capped burst, or an open Interval shoot.
        var isPhoto: Bool
        /// The spacing an Interval run was asked for.
        var intervalSeconds: Double
    }
    /// The auto shape mode dials at the shutter, set by the capture screen
    /// right before it starts a Photo capture (nil = the toggle was off) —
    /// stamped into the session document's `conditions`. Main-thread write,
    /// read on the way into the session queue.
    var shapeSearchTokenForNextRun: String?
    /// What the capture screen called the blend run it just started ("photo"
    /// for a Photo-mode one-shot) and the shape dials at its shutter — read
    /// when the pipeline's configuration is built. sessionQueue-confined.
    private var blendRunLabel: (captureModeName: String?, shapeSearch: String?) = (nil, nil)
    // Holy Grail — the auto-ramping interval shoot. All sessionQueue-confined.
    // `holyGrailEngine` is the exposure policy (a pure struct in the Kit);
    // `holyGrailWriter` appends the per-frame sidecar; `holyGrailPending`
    // gates a tick while the previous frame's exposure is still settling, so
    // a slow frame skips its slot instead of stacking up behind it.
    private var holyGrailEngine: HolyGrailRampEngine?
    private var holyGrailLimits: HolyGrailRampEngine.HardwareLimits?
    private var holyGrailWriter: FrameTimestampWriter?
    /// The clamped exposure most recently WRITTEN to the device by the ramp.
    /// The DNG bracket path reads it (from the session queue, hence the lock)
    /// so per-shot bracket settings carry the ramp's exposure instead of
    /// silently overriding it — the 2026-08-20 field test lost two sunset
    /// runs to auto-exposure brackets resolving against an AE loop that
    /// `.custom` mode had frozen. nil outside holy-grail runs.
    private let holyGrailAppliedExposure = HolyGrailAppliedExposureHolder()
    /// The ramp's per-window record for `capture_log.json` — snapshotted on
    /// the session queue after every advance/apply, read by the blend
    /// controllers at window close. See `HolyGrailRecordHolder`.
    private let holyGrailRecord = HolyGrailRecordHolder()
    /// The refusal trail's bookkeeping: the last write's failure reason (nil
    /// = it landed), whether any write has been attempted this run, and how
    /// many were refused. Issues are recorded on TRANSITIONS — a refusal
    /// that persists for 500 windows is one line, a recovery is one more —
    /// so `issues[]` stays readable. All sessionQueue-confined.
    private var holyGrailLastApplyReason: String?
    private var holyGrailApplyAttempted = false
    private var holyGrailRefusals = 0
    /// The last closed window: the pair its frames were taken at, the AE's
    /// absolute scene EV they imply, and the measurement the engine consumed.
    /// The readout, the Ladder and the log all read these, never the target.
    private var holyGrailLastDelivered: (shutter: Double, iso: Double)?
    private var holyGrailLastSceneEV: Double?
    #if os(iOS)
    private var holyGrailLastMeasurement: HolyGrailMeasurement?
    /// The light gain the ramp wrote as each recent window opened — what
    /// stamps a highlight reading with the exposure its frames were shot at,
    /// since the DNG path's readings land a window or two late.
    private var holyGrailGainByWindow: [Int: Double] = [:]
    /// The highlight guard's state as last logged, and whether the run
    /// readout was last red — both logged on transitions only, like the
    /// refusal trail.
    private var holyGrailLoggedHighlightState: HolyGrailRampEngine.HighlightGuardState = .off
    private var holyGrailReadoutWasRed = false
    #endif
    private var holyGrailActive = false
    private var holyGrailPending = false
    private var holyGrailRawPixelFormat: OSType?
    private var holyGrailArmedPhotoAspect = false
    private var holyGrailFramesWritten = 0
    /// Deliberate over/under exposure, in stops, applied on top of the ramp's
    /// anchor. sessionQueue-confined mirror of `holyGrailBias`.
    private var holyGrailBiasStops: Double = 0
    /// Which pipeline the active Holy Grail run feeds. White balance is the
    /// consumer: DNG runs keep the frozen `.locked` illuminant (recoverable
    /// in RAW, and the stability is wanted — docs/jpeg-holygrail-wb-brief.md
    /// C3), JPEG runs track the scene instead, because gains baked into
    /// 8-bit output destroyed a 2-hour sunrise (red at 14/255 code values).
    /// Set by `beginHolyGrailForBlendRun` — an explicit parameter, because
    /// the controller references and `holyGrailRawPixelFormat` are both
    /// assigned AFTER that call runs. sessionQueue-confined.
    private var holyGrailPipelineIsRAW = false
    #if os(iOS)
    /// Set by `startLiveBlend` when the run is a Holy Grail one, so both blend
    /// controllers can install the ramp without another parameter reaching
    /// through their configurations. sessionQueue-confined.
    private var holyGrailRequestedForRun = false
    /// Whether that run's EVERY dial was on Auto. Same reason as above.
    private var holyGrailAutoRequestedForRun = false
    /// Slew-limited white-balance state for JPEG Holy Grail runs — the WB
    /// analogue of the ramp's 1/3-stop-per-window exposure limit. nil outside
    /// a run and on the DNG pipeline. sessionQueue-confined.
    private var holyGrailWhiteBalance: HolyGrailWhiteBalance?
    /// The spacing a Holy Grail run on EVERY=Auto is currently using, so a
    /// re-pace only happens when the policy's answer has really moved (see
    /// `HolyGrailAutoInterval.isMeaningfulChange`). Nil when EVERY is a fixed
    /// value — Auto is the only mode that re-paces. sessionQueue-confined.
    private var holyGrailAutoIntervalSeconds: Double?

    // MARK: Light Ladder (Interval MODE = Ladder) — sessionQueue-confined
    // The ladder is a box of constraints handed to the ramp per window; see
    // `advanceLadder(window:)` and `docs/light-ladder.md` §4.

    /// The ladder this run follows, or nil for a plain Dynamic run. Set by
    /// `startLiveBlend(ladder:)` before the pipeline is chosen, cleared with
    /// the rest of the ramp state in `endHolyGrailIfActive`.
    private var ladderRequestedForRun: LightLadder?
    private var ladderSelector: LightLadderSelector?
    private var ladderRungIndex: Int?
    private var ladderChangeCount = 0
    private var ladderPacing: LightLadderPacing?
    private var ladderWriter: LadderWindowWriter?
    /// 1 Hz preview metering while Ladder is armed and idle — feeds the light
    /// panel (`setLadderPreview(enabled:)`). Nil when off.
    private var ladderPreviewTimer: DispatchSourceTimer?
    private var ladderPreviewEV: Double?
    #endif
    /// How long the seeded exposure needs to take effect before the run's first
    /// frame is worth capturing. Set by `seedHolyGrailRamp` and consumed once by
    /// `afterHolyGrailSeedSettles`; zero when the seed barely moved the device
    /// (every daylight run) and the write landed first time.
    /// sessionQueue-confined.
    ///
    /// Not iOS-only so the two blend-run start paths can hold the delay without
    /// each carrying a platform branch — on macOS it is always zero, because
    /// there is no ramp to seed.
    private var holyGrailSeedSettleSeconds: TimeInterval = 0
    /// Whether the seed write was refused at arm time and is owed one more
    /// attempt when the hold above elapses. Consumed by
    /// `retryHolyGrailSeedIfNeeded`. sessionQueue-confined.
    private var holyGrailSeedNeedsRetry = false
    #if os(iOS)
    // Scanner — the motion-triggered interval shoot. All sessionQueue-confined
    // except the tap itself, which owns its own queue.
    private var scannerEngine: ScannerEngine?
    private var scannerAnalyzer: ScannerMotionAnalyzer?
    private var scannerOutput: AVCaptureVideoDataOutput?
    private var scannerWriter: FrameTimestampWriter?
    private var scannerActive = false
    /// True between asking for a frame and that frame landing. Without it a
    /// scene that re-settles while a capture is still in flight fires a second
    /// shot of the same pose.
    private var scannerCapturePending = false
    /// The RAW format this run is capturing in, or nil when RAW wasn't asked
    /// for, or when it was and the honest check came back negative.
    private var scannerRawPixelFormat: OSType?
    /// Whether this run lit the torch, so the teardown only puts out a lamp it
    /// turned on itself.
    private var scannerTorchOn = false
    /// Whether RAW was *asked* for. Kept beside the format because the two
    /// nil cases are different things to say out loud: "JPEG, as you chose" and
    /// "no RAW on this device" are not the same sentence, and the HUD used to
    /// print the second one at anybody who picked the first.
    private var scannerWantedRAW = true
    /// The stock this run declared — what the rectangle detector's shape gate
    /// tests every candidate against, and (via `startScanner`) what chose the
    /// trigger in the first place.
    private var scannerPaperAspect: PerspectiveAspect = .auto
    /// Frames per pose — the BLEND dial, inside a Scanner run. 1 writes the
    /// camera's own file untouched; more builds a `ScannerPoseStack`.
    private var scannerPoseDepth = 1
    /// How many frames of the pose in flight are still to be requested. A pose
    /// deeper than one frame is captured **sequentially**, not as a burst: the
    /// run has all the time in the world (a human is holding a page still) and
    /// asking for ten 48-megapixel frames at once would put ten of them in
    /// memory at once. One in flight, one being folded into the average.
    private var scannerPoseFramesRemaining = 0
    /// The pose index the frames in flight belong to, frozen when the pose
    /// opened — `scannerFrames.count` moves when the pose lands, which is after.
    private var scannerPoseIndex = 0
    /// The corners in view when the pose was asked for, held for the whole pose
    /// so every frame of a stack is stamped with the geometry of the moment the
    /// shutter was pressed rather than of whichever frame landed last.
    private var scannerPoseQuad: NormalizedQuad?
    private var scannerPoseStack: ScannerPoseStack?
    /// Where the averaging runs. Off the session queue on purpose: a ten-frame
    /// stack is seconds of decode and GPU work, and the session queue is what
    /// keeps the preview, the tap and the shutter alive.
    private let scannerStackQueue = DispatchQueue(
        label: "letslapse.scanner.stack", qos: .userInitiated)
    /// True while a pose is being averaged and written. The HUD says so — the
    /// pose count cannot move until it finishes, and a count that sits still
    /// for three seconds after a shutter click reads as a shoot that has hung.
    private var scannerStacking = false
    /// The last sample said the detector is seeing flat things and refusing them
    /// all on shape. Carried in from the tap with the sample it describes (see
    /// `ScannerMotionAnalyzer.Sample`), never read across queues.
    private var scannerRefusingOnShape = false
    /// Preset and photo-aspect state to undo when the run ends.
    private var scannerPreviousPreset: AVCaptureSession.Preset?
    private var scannerArmedPhotoAspect = false
    /// Frames whose files have landed, newest last — what "Delete last"
    /// removes from. Each entry is one pose: the RAW and, when there is one,
    /// its processed sibling.
    private var scannerFrames: [ScannerFrame] = []
    /// Auto-stop after this many poses (36 = the canonical turntable set).
    private var scannerFrameCap: Int?
    /// Which pose each in-flight capture request belongs to, keyed by the
    /// settings' `uniqueID`. Assigned when the shutter is asked for, so the
    /// file index never depends on the order the parts come back in.
    private var scannerPoseIndexByRequest: [Int64: Int] = [:]
    /// Finds the flat object in the preview, when there is one. Lives for the
    /// length of a run beside the differencing analyzer, on the same tap.
    private var scannerRectangleDetector: RectangleDetector?
    /// The quad each in-flight request was fired against, keyed the same way as
    /// the pose index. Snapshotted at *request* time, not when the file lands:
    /// the sidecar's job is to record the geometry the shutter was taken on,
    /// and by the time a DNG has been written the page may already be gone.
    private var scannerQuadByRequest: [Int64: NormalizedQuad] = [:]
    /// The quad from the most recent sample — the truth the sidecar is stamped
    /// from, unthrottled.
    private var scannerLatestQuad: NormalizedQuad?
    /// The most recently *published* overlay quad and when it went out, so the
    /// viewfinder isn't asked to redraw for detector jitter.
    private var scannerPublishedQuad: NormalizedQuad?
    private var scannerQuadPublishedAt = Date.distantPast
    #if DEBUG
    /// Throttle for the magnitude log above.
    private var scannerLastMagnitudeLogAt = Date.distantPast
    #endif
    /// The scene re-settled but the device was moving, so the pose was held
    /// back. Drawn in the HUD so a shoot that has quietly stopped firing
    /// explains itself.
    private var scannerWaitingForSteady = false

    // Shape guide (#131) — a guided handheld interval. It rides the Scanner's
    // still path (`scannerActive` is true for the whole of a guided run) with
    // no engine of its own: the capture screen's `ShapeGuideSession` decides
    // when to fire. All sessionQueue-confined.
    private var guideRunActive = false
    private var guideLogWriter: ShapeGuideLogWriter?
    /// What the guide knew when each frame was asked for, by pose index, until
    /// the frame lands and is written into `frames.guide`.
    private var guideFrameByPose: [Int: GuideFrame] = [:]
    /// The tracker's preview tap. Unlike the other three taps it stays on the
    /// session through a run's start — the guide has to keep watching.
    private var guideOutput: AVCaptureVideoDataOutput?
    #endif
    private var videoStabilizationRequested = true
    /// When set, captured media is geotagged: stills with the latest location
    /// fix, recorded movies with the fix the take started from.
    /// Set from the capture screen; read on the session queue as each file lands.
    var gpsTaggingEnabled = false
    // 10/12/15 are acquisition rates for the blend pipeline: sparse temporal
    // sampling with up to a full-interval shutter, meant to be conformed or
    // blended rather than played as-is.
    // Not private: `DeviceCapabilityMatrix.probe` reads formats with exactly
    // these criteria, so the matrix and the live scan can never disagree.
    static let preferredFrameRates = [10, 12, 15, 24, 25, 30, 50, 60, 100, 120, 240]
    private static let frameRateTolerance = 0.2
    /// ProRes codec subtypes (FourCC): 'apcn' 422, 'apch' 422 HQ,
    /// 'apcs' 422 LT, 'apco' 422 Proxy, 'ap4h' 4444, 'ap4x' 4444 XQ.
    static let proResFourCCs: Set<FourCharCode> = [
        0x6170636e, 0x61706368, 0x61706373, 0x6170636f, 0x61703468, 0x61703478,
    ]

    /// Whether `format` can be the source of every output in `outputs`: by
    /// the format's own word first (`unsupportedCaptureOutputClasses` names
    /// the outputs it cannot feed; macOS keeps no such list), then by what
    /// the camera did — a format that left an output's connection inactive
    /// on this phone and OS is in `FormatOutputLedger`. On iOS 27 a photo
    /// request on an inactive connection aborts ("No active and enabled video
    /// connection"), and a movie started on one throws as well.
    static func format(
        _ format: AVCaptureDevice.Format, on device: AVCaptureDevice, feeds outputs: [AVCaptureOutput.Type]
    ) -> Bool {
        // Sensor data is not a picture: every output here wants one.
        guard !isSensorDataFormat(format) else { return false }
        #if os(iOS)
        let refused = format.unsupportedCaptureOutputClasses
        if outputs.contains(where: { output in refused.contains { output.isSubclass(of: $0) } }) { return false }
        #endif
        return !outputs.contains { FormatOutputLedger.refuses(format, on: device, output: $0) }
    }

    /// Whether `format` delivers sensor data rather than pictures — Bayer
    /// sensels, as a ProRes RAW format does — by its pixel type's own
    /// description (`kCVPixelFormatContainsSenselArray`), with the SDK's
    /// Bayer types for a pixel type CoreVideo does not describe. Such a
    /// format has no photo pipeline, no zoom and no Metal texture, and a movie
    /// of it may only go to external storage: the iPhone 18 Pro's lenses list
    /// one at 4224×3024, and a take on it aborted with "Capturing ProRes Raw
    /// codec is supported only on external storage device" (2026-09-27), the
    /// photo output's connection stayed inactive, and a blend on it saved
    /// nothing (-6684). Nothing here uses sensor data as pictures, so no menu
    /// offers such a format and no match picks one.
    static func isSensorDataFormat(_ format: AVCaptureDevice.Format) -> Bool {
        let pixelType = CMFormatDescriptionGetMediaSubType(format.formatDescription)
        if let description = CVPixelFormatDescriptionCreateWithPixelFormatType(kCFAllocatorDefault, pixelType)
            as? [String: Any],
           let sensels = description[kCVPixelFormatContainsSenselArray as String] as? Bool {
            return sensels
        }
        return sdkBayerPixelTypes.contains(pixelType)
    }

    private static let sdkBayerPixelTypes: Set<OSType> = [
        kCVPixelFormatType_14Bayer_GRBG, kCVPixelFormatType_14Bayer_RGGB,
        kCVPixelFormatType_14Bayer_BGGR, kCVPixelFormatType_14Bayer_GBRG,
        kCVPixelFormatType_16VersatileBayer, kCVPixelFormatType_96VersatileBayerPacked12,
        kCVPixelFormatType_64RGBA_DownscaledProResRAW,
    ]

    /// The outputs a mode's format must feed: a still is the photo output's
    /// and a blend is built from the video-data tap; a take is the movie
    /// file output's.
    static func outputsNeeded(stills: Bool) -> [AVCaptureOutput.Type] {
        stills ? [AVCapturePhotoOutput.self, AVCaptureVideoDataOutput.self] : [AVCaptureMovieFileOutput.self]
    }

    /// Whether `format` can zoom to `factor` (nil: no demand) — its own
    /// `videoMaxZoomFactor`, which differs between formats of one lens.
    static func format(_ format: AVCaptureDevice.Format, reaches factor: CGFloat?) -> Bool {
        #if os(iOS)
        guard let factor else { return true }
        return format.videoMaxZoomFactor + 0.01 >= factor
        #else
        return true
        #endif
    }
    private var activeSequence: LiveCaptureSequence?
    private var activeSequenceDirectory: URL?
    private var activeSequenceStartedAt: Date?
    private var activeSegmentStartedAt: Date?
    /// The connection angle the open segment was started at, checked against
    /// the finished file's header (#44). sessionQueue-confined.
    private var activeSegmentExpectedRotation: Int?
    /// When the segment's writer reported its first frame — the honest start
    /// stamp for the sidecar, where `activeSegmentStartedAt` is taken before
    /// `startRecording` and runs early by the writer's spin-up time.
    private var activeSegmentRecordedStartAt: Date?
    private var activeRecordingFrameRate: Int?
    /// The resolution the open segment is recording at — base for most of a
    /// run, the burst resolution inside a burst. Stamped onto the segment in
    /// `finishSegment` so `sequence.json` describes each file truthfully.
    private var activeRecordingResolution: CaptureResolution?
    /// The burst format's resolution for the whole run, snapshotted at start
    /// beside `activeSequenceOrientation`. Rate can move between bursts;
    /// resolution cannot, because the lens pin validated exactly two formats.
    private var activeSequenceBurstResolution: CaptureResolution?
    private var activeSegmentURL: URL?
    private var segmentURLs: [URL] = []
    private var pendingRampFrameRate: Int?
    /// The resolution the segment `pendingRampFrameRate` is opening will use.
    /// Set and cleared in lockstep with it; nil means "the run's base".
    private var pendingRampResolution: CaptureResolution?
    /// Both rates a running ramp sequence needs, empty outside one. While
    /// non-empty, `captureFormatMatch` prefers a format that carries every
    /// rate here, so the segment switch is a frame-duration change on one
    /// format instead of an `activeFormat` swap — no pipeline teardown, no
    /// auto-exposure reset, and a much smaller real-time hole at the cut.
    private var sequenceSharedRampRates: [Int] = []
    #if os(iOS)
    /// The AE/AWB values the sensor was using when a ramp segment switch
    /// began. Re-applied numerically after the reconfiguration so the next
    /// file starts photometrically identical instead of re-metered — the
    /// source-inherited one-frame luma blink at every cut. Confined to
    /// sessionQueue; nil when no switch hold is active.
    private struct SwitchExposureHold {
        var exposureDuration: CMTime
        var iso: Float
        var whiteBalanceGains: AVCaptureDevice.WhiteBalanceGains
    }
    private var switchExposureHold: SwitchExposureHold?
    #else
    /// macOS has no numeric exposure API — the hold is plain `.locked` modes.
    private var switchExposureHoldActive = false
    #endif
    /// Cancellation token for Watch-timed bursts: every manual toggle, new
    /// timed press, or sequence teardown bumps it, orphaning any auto-revert
    /// still scheduled. Confined to `sessionQueue`.
    private var timedBurstGeneration = 0
    private var isFinishingSequence = false
    private var isDiscardingSequence = false
    private var rampIntervalActive = false
    /// Whether a mark's IN has been placed and its OUT has not. Deliberately
    /// separate from `rampIntervalActive`: a mark and a burst are independent,
    /// and either may be open while the other is.
    private var markIntervalActive = false
    /// Supersedes a pending auto-OUT when the mark is closed by hand, or when
    /// a new one is opened.
    private var markGeneration = 0
    // Manual-exposure lock state, confined to sessionQueue. Source of truth for
    // re-asserting the lock after every activeFormat switch; the @Published
    // mirrors below are for UI/Watch only.
    private var exposureLocked = false
    /// sessionQueue-confined mirror of `isFocusLocked`.
    private var focusLocked = false
    private var lockedISOValue: Float = 0
    private var lockedShutterValue: Double = 0
    /// sessionQueue-confined. The lens position a hold was measured at, and the
    /// device it was measured on. A lens position means nothing on a camera
    /// other than the one it came from, so a foreign stamp is worse than no
    /// value at all — both it and nil read as "lock wherever you already are"
    /// (`heldLensPosition(for:)`). There is deliberately no default: a number
    /// nobody measured is exactly the arbitrary plane this pair exists to
    /// prevent writing.
    private var lockedLensValue: Float?
    private var lockedLensDevice: AVCaptureDevice?
    /// sessionQueue-confined. Focus pinned for the length of a capture run —
    /// taken at the shutter press, released when the run ends. Deliberately
    /// separate from `focusLocked` (the user's own lock button) so the release
    /// can only ever undo what the run itself took.
    private var runFocusLocked = false
    /// sessionQueue-confined. The reconfiguration this run opened with carried
    /// the user's focus plane across it (see `restoreFocusState`), so the lens
    /// is already exactly where the shot was framed and `lockFocusForRun` has
    /// nothing to settle, and nothing to re-aim.
    private var focusCarriedForRun = false
    /// sessionQueue-confined. Focus pinned by a tap on the preview while idle.
    /// Lasts until the shoot it was set up for ends, or until the lens changes:
    /// focus is a decision the user makes per shoot, and one that can always be
    /// made again (see `releaseRunFocusLock`).
    private var tapFocusLocked = false
    /// sessionQueue-confined. Where the last preview tap asked to focus, in the
    /// device's own normalized space.
    private var tapFocusPoint: CGPoint?
    /// Every reason the lens might be pinned right now. Anything that re-applies
    /// a held focus after a configuration change gates on this: a shoot's own
    /// hold counts exactly as much as the user's lock.
    ///
    /// `exposureLocked` is deliberately NOT one of them. It is latched by the
    /// brightness slider (`setISO`, `setExposureOffset`), which never touches
    /// the lens — so counting it here froze focus on any shoot where the user
    /// had merely adjusted brightness, and then made both `lockFocusForRun` and
    /// `releaseRunFocusLock` bail, leaving that freeze with no owner to undo it.
    /// The half of the exposure lock that really does hold focus has its own
    /// flag below.
    private var focusIsHeld: Bool {
        focusHeldByUser || runFocusLocked || tapFocusLocked
    }
    /// sessionQueue-confined. The combined AE/AF lock froze the lens along with
    /// the exposure, and still owns it. Separate from `exposureLocked` because
    /// that one means only "exposure is manual", which the brightness slider
    /// sets on its own.
    private var exposureLockHoldsFocus = false
    /// sessionQueue-confined. The user drove the lens by hand with the focus
    /// slider. That slider is offered whenever exposure is locked — including
    /// the brightness-slider latch — so without a hold of its own the position
    /// it set was dropped by the next format change.
    private var manualLensHeld = false
    /// Every reason focus is being held by a standing user choice rather than by
    /// the shoot in progress — the holds a run must not take over, and must not
    /// release when it ends.
    private var focusHeldByUser: Bool {
        focusLocked || exposureLockHoldsFocus || manualLensHeld
    }
    // The exposure the lock froze at — the zero point `setExposureOffset`
    // works either side of. Fixed at lock time (not updated as the offset is
    // dragged) so the brightness slider's centre keeps meaning "as locked".
    private var anchorISOValue: Float = 0
    private var anchorShutterValue: Double = 0

    @Published var isAuthorized: Bool?
    @Published var isRecording = false {
        didSet { publishCaptureBusy() }
    }
    @Published var recordingStartedAt: Date?
    /// Start of the capture run in progress (video, interval, or Live Blend) —
    /// the "Stop at" anchor: stop amounts measure the whole run from here.
    /// Meaningful only while a run flag is true; the next start overwrites it.
    private(set) var captureRunStartedAt: Date?
    @Published var isIntervalRunning = false {
        didSet { publishCaptureBusy() }
    }
    /// The newest still this run wrote, and when. Only the scheduled peek
    /// reads it (`ShootPeekCard`): a counter proves frames are landing, and
    /// this proves they are landing *right*, which is the one thing a number
    /// cannot say. Published rather than derived because the write path is the
    /// only place that knows the URL, and cleared when a run starts so a peek
    /// can never show the previous shoot's last frame.
    /// One banked output, as a value so `onChange` can compare it.
    struct BankedFrame: Equatable {
        var url: URL
        var at: Date
    }

    @Published private(set) var latestFrame: BankedFrame?

    /// The blend engine's newest output, mirrored off its diagnostics snapshot
    /// — the one struct that already crosses to the main actor once a window.
    /// Deliberately NOT cleared when a run starts: a stale frame is filtered
    /// by its stamp against `captureRunStartedAt` at the one place that reads
    /// it, which cannot drift the way five scattered resets would.
    private func noteBankedOutput(_ url: URL?) {
        guard let url, url != latestFrame?.url else { return }
        latestFrame = BankedFrame(url: url, at: Date())
    }

    @Published var photoCount = 0 {
        didSet { checkScheduledStopCount() }
    }
    @Published var activeFormatDescription = ""
    @Published var availableStops: [DerivedOpticsStop] = []
    @Published var selectedStop: DerivedOpticsStop?
    /// True while a DNG-world lens change (or arm/disarm) reconnects the
    /// physical camera — the one transition a zoom ramp cannot cover, since
    /// Bayer RAW only exists on direct physical-device connections. The
    /// capture screen dips the viewfinder while this is set, so the user
    /// never sees the old lens's live feed followed by a hard cut.
    @Published var isSwitchingLens = false
    @Published var availableResolutions: [CaptureResolution] = []
    @Published var selectedResolution = CaptureResolution(width: 1920, height: 1080)
    @Published var availableFrameRates: [Int] = [30]
    @Published var selectedFrameRate = 30
    /// Burst formats reachable from `selectedFrameRate` at `selectedResolution`
    /// that keep the framing and the colour identical, narrowed by the
    /// capability matrix. Not every faster format on the sensor qualifies: a
    /// different field of view or codec would reframe the clip halfway through.
    ///
    /// An option may carry a **higher resolution** than the base — that is the
    /// point. A burst is the segment a punch-in crops into, so it is where
    /// pixels are worth spending; 4K bursts off a 1080p base buy 2× of punch
    /// that costs no upscale at 1080p delivery.
    @Published var availableBurstOptions: [BurstOption] = []
    /// The rates of `availableBurstOptions` **at the selected burst
    /// resolution**, deduplicated. Kept as its own published value because the
    /// watch link and the remote-command guards speak in rates alone.
    ///
    /// The resolution filter is the load-bearing part. A bare rate list is a
    /// list a remote cannot sanity-check: the Watch has no burst-resolution
    /// key, so every rate it is handed reads as a rate the *current* burst can
    /// reach. Publishing the union across resolutions put 1080p-only rungs on
    /// the wrist next to a 4K selection — on the 5x tele that is a 120 rung
    /// over a burst whose ceiling is 60 (reported 2026-08-17). Anything that
    /// needs the rates of another resolution wants `availableBurstOptions`,
    /// which carries the pairing.
    @Published var availableBurstFrameRates: [Int] = []
    @Published var selectedRampFrameRate = 120 {
        didSet {
            guard selectedRampFrameRate != oldValue else { return }
            CaptureSessionLogger.shared.log("burst_set", ["fps": selectedRampFrameRate])
        }
    }
    /// The resolution a burst segment records at. Equal to `selectedResolution`
    /// unless the user picked an option that raises it, which is the whole of
    /// the opt-in — every existing shoot keeps one resolution throughout.
    @Published var selectedBurstResolution = CaptureResolution(width: 1920, height: 1080) {
        didSet {
            guard selectedBurstResolution != oldValue else { return }
            CaptureSessionLogger.shared.log(
                "burst_set", ["resolution": selectedBurstResolution.id])
        }
    }

    /// The resolution the segment being recorded right now landed on, so the
    /// format pill can tell the truth mid-burst. nil outside a run.
    @Published var activeSegmentResolution: CaptureResolution?

    /// Whether a burst will reconfigure more than the frame duration. Callers
    /// use this to decide what the run can promise: the shared-format fast
    /// path, the seam ease, and what the format pill has to say.
    var burstChangesResolution: Bool {
        selectedBurstResolution != selectedResolution
    }

    /// The burst the pickers are currently pointing at.
    var selectedBurstOption: BurstOption {
        BurstOption(
            pixelWidth: selectedBurstResolution.width,
            pixelHeight: selectedBurstResolution.height,
            fps: selectedRampFrameRate)
    }
    @Published var isVideoStabilizationEnabled = true
    /// Whether this camera can stabilize at all — the gate on showing the
    /// toggle and the format pill's "· Stab" token.
    ///
    /// Always false on macOS, and not as a simplification: `AVCaptureConnection
    /// .preferredVideoStabilizationMode` is `API_UNAVAILABLE(macos)`, so no Mac
    /// camera — built-in, USB or Continuity — can be stabilized by AVFoundation
    /// at all. The toggle used to show there regardless, save a preference, and
    /// change nothing about the recording.
    @Published private(set) var supportsVideoStabilization = false
    @Published var videoStabilizationStatus = "Stabilization Auto"
    @Published var activeSequenceMode: LiveCaptureSequence.Mode?
    @Published var markerCount = 0
    @Published var rampIntervalCount = 0
    @Published var segmentCount = 0
    @Published var isRampActive = false
    /// A mark's IN is placed and its OUT is not. Drives the remote's mark pad.
    @Published var isMarkActive = false
    @Published var markIntervalCount = 0
    @Published var isRampHighRate = false
    /// The running ramp sequence's locked base rate, nil when idle.
    /// `selectedFrameRate` tracks the ACTIVE segment (it reads the burst rate
    /// mid-burst), so anything that must keep naming the resting rate — the
    /// Watch's base chip — reads this instead.
    @Published private(set) var activeBaseFrameRate: Int?
    @Published var rampSpans: [RampSpan] = []
    @Published var isExposureLocked: Bool = false
    /// Focus (and white balance) held without touching exposure — the Holy
    /// Grail lock, where exposure belongs to the ramp.
    @Published var isFocusLocked: Bool = false
    /// True whenever the lens is pinned for any reason — a preview tap, either
    /// lock button, or the automatic hold every running shoot takes. This is
    /// not `isFocusLocked`, which stays the lock BUTTON's own state.
    @Published private(set) var isFocusHeld: Bool = false
    /// Set while a preview tap owns the focus, so the viewfinder can keep its
    /// reticle sitting on the subject the user picked.
    @Published private(set) var isFocusPinnedByTap: Bool = false
    #if os(iOS)
    /// The live preview's layer, handed over by `CameraPreview`. A tap arrives
    /// in layer coordinates and only the layer knows the letterboxing, the
    /// mirroring and the rotation between what is on screen and what the
    /// sensor sees — so it does the conversion (see `focusPreview`).
    /// Main-thread only. Also what the rotation coordinator measures the
    /// display against.
    weak var previewLayer: AVCaptureVideoPreviewLayer? {
        didSet {
            guard previewLayer !== oldValue else { return }
            rotation.attach(previewLayer: previewLayer)
        }
    }
    #endif
    @Published var lockedISO: Float = 0
    @Published var lockedShutterSeconds: Double = 0
    @Published var lockedLensPosition: Float = 0.5
    @Published var isoRange: ClosedRange<Float> = 25...3200
    /// Whether Photo's M is achievable at the current stop — not merely
    /// whether the CURRENT device reports `.custom` support, since the
    /// virtual multi-cam device refuses `.custom` outright on every iPhone
    /// tested (the same refusal `holyGrailDeviceFacts()` documents for the
    /// ramp) while its physical constituents accept it. Published (rather
    /// than a live computed property) because deciding this needs
    /// `currentStop`/`opticsDevice`, which are sessionQueue-confined —
    /// recomputed in `deriveStops()`, not safe to read fresh from the
    /// main-thread body that shows the M button.
    @Published private(set) var supportsManualExposure: Bool = false
    // Live Blend engine — Interval mode's blend/DNG pipeline.
    @Published var isLiveBlendRunning = false {
        didSet { publishCaptureBusy() }
    }
    @Published var liveBlendOutputCount = 0 {
        didSet { checkScheduledStopCount() }
    }

    /// What a second of recording will weigh, from the encoder rather than
    /// from a table — the number the capture screen's headroom chip is only as
    /// honest as.
    ///
    /// `AVCaptureMovieFileOutput` will state the settings it is actually about
    /// to write with, and for the compressed codecs that includes the average
    /// bitrate it has picked for this format, this rate and this device. A
    /// per-pixel constant cannot know that a 100 fps burst format is encoded
    /// far harder than a 30 fps one on the same sensor.
    ///
    /// nil when there is no connection yet, or when the codec has no bitrate
    /// to state — ProRes is intra-frame and sized by its own arithmetic, which
    /// `CaptureCostKey.modelledCost` does honestly.
    var movieBytesPerSecond: Double? {
        guard let connection = movieOutput.connection(with: .video) else { return nil }
        let settings = movieOutput.outputSettings(for: connection)
        guard let compression = settings[AVVideoCompressionPropertiesKey] as? [String: Any],
              let bitsPerSecond = compression[AVVideoAverageBitRateKey] as? NSNumber,
              bitsPerSecond.doubleValue > 0 else { return nil }
        return bitsPerSecond.doubleValue / 8
    }

    /// Mirrors "a shoot is running" onto the shared camera roster, so the Mac's
    /// Camera menu greys out instead of offering a switch the session would
    /// silently refuse. All three flags are written on the main thread.
    private func publishCaptureBusy() {
        #if os(macOS)
        CameraDevices.shared.setCaptureBusy(
            isRecording || isIntervalRunning || isLiveBlendRunning)
        #endif
    }
    @Published var liveBlendDiagnostics: LiveBlendDiagnosticsSnapshot?

    /// What a running Holy Grail ramp is doing, republished after every frame.
    /// Nil outside a ramp.
    struct HolyGrailState: Equatable {
        var shutterSeconds: Double
        var iso: Float
        /// The smoothed scene EV (at ISO 100) the ramp is tracking.
        var sceneEV: Double
        var frames: Int
        /// The shutter is at its ceiling and ISO is carrying the ramp — the
        /// point where the shoot starts paying in noise.
        var isISORamping: Bool
        /// The scene has moved past what the hardware can hold; frames keep
        /// coming but no longer track the light.
        var isClipped: Bool
        /// Whether each frame is also being kept as RAW.
        var isCapturingRAW: Bool
        /// The operator's over/under exposure, in stops.
        var bias: Double = 0
        /// Whether the ramp's last command reached the device. False is the
        /// 2026-09-04 case — every write refused, the sensor on AE — and the
        /// readout must then show `delivered…`, not the pair above, which is
        /// a number the camera is not on.
        var isDriving: Bool = true
        /// The pair the last window's frames were actually taken at.
        var deliveredShutterSeconds: Double? = nil
        var deliveredISO: Float? = nil
        /// Why the last write was refused, when it was.
        var notDrivingReason: String? = nil
    }

    @Published var holyGrailState: HolyGrailState?

    /// What a Ladder run is on — rung, pacing, the governor's note —
    /// republished every window. Nil outside a Ladder run.
    /// Declared in `LightLadderRun.swift`.
    @Published var ladderState: LadderState?
    /// The smoothed scene EV of the live preview while Ladder is armed and
    /// idle (`setLadderPreview(enabled:)`), for the light panel. Nil otherwise.
    @Published var previewSceneEV: Double?

    /// The exposure a plain (non-ramp) interval run is at — the pair its
    /// last frame was taken with and the scene EV they imply — for the run
    /// readout's amber line (design 2026-09-04, third pass). Dynamic and
    /// Ladder carry theirs in `holyGrailState`; this is the Basic run's
    /// answer, published per frame and per blend window, never per preview
    /// frame: the line changes when a frame does.
    struct LiveExposure: Equatable {
        var shutterSeconds: Double
        var iso: Float
        var sceneEV: Double?
    }
    @Published var liveExposure: LiveExposure?

    /// Reads the device's current pair and publishes it — safe from any
    /// queue (property reads, then a main-queue hop). No-op on the Mac, whose
    /// AVFoundation offers no exposure readings.
    func publishLiveExposure() {
        #if os(iOS)
        guard let device = videoDevice else { return }
        let seconds = device.exposureDuration.seconds
        let iso = device.iso
        guard seconds > 0, seconds.isFinite, iso > 0 else { return }
        let offset = Double(device.exposureTargetOffset)
        let sceneEV = HolyGrailMetering.sceneEV100(
            shutterSeconds: seconds, iso: iso, aperture: device.lensAperture,
            exposureTargetOffset: offset.isFinite ? offset : 0)
        let snapshot = LiveExposure(shutterSeconds: seconds, iso: iso, sceneEV: sceneEV)
        DispatchQueue.main.async {
            if self.liveExposure != snapshot { self.liveExposure = snapshot }
        }
        #endif
    }

    /// One captured pose: the file(s) a single Scanner fire produced. Kept as a
    /// pair rather than two flat lists so "Delete last" can take a whole pose
    /// away in one step and never leave an orphaned sibling behind.
    struct ScannerFrame: Equatable {
        var raw: URL
        /// The processed sibling (HEIC), when the device gave one. Nil on the
        /// fallback path, where the processed still *is* `raw`.
        var processed: URL?

        /// Every file this pose owns — what the delete removes and what the
        /// project is registered from.
        var urls: [URL] { [raw] + (processed.map { [$0] } ?? []) }
    }

    /// What a running Scanner shoot is doing, republished on every state
    /// change. Nil outside a Scanner run.
    struct ScannerState: Equatable {
        /// The engine's state, verbatim — the HUD's headline is a reading of
        /// this and nothing else.
        var phase: String
        /// Poses captured so far. The primary signal: the operator is looking
        /// at the object, not the screen, so this is what the HUD makes big.
        var frames: Int
        /// The exposure every frame of this run is locked to.
        var shutterSeconds: Double
        var iso: Float
        /// Whether frames are landing as RAW.
        var isCapturingRAW: Bool
        /// Whether RAW was asked for at all. With `isCapturingRAW` false this
        /// separates "no RAW on this device" from "JPEG, as the format dial
        /// says" — the HUD printed the first at everyone who chose the second.
        var wantedRAW: Bool = true
        /// How far through the settle window the scene is, 0…1. Nil unless
        /// something is settling.
        var settleProgress: Double?
        /// The device itself is moving too much to shoot, so a scene that has
        /// re-settled is being held back. Both signals must agree.
        var waitingForDeviceSteady: Bool
        /// Whether a flat object is in frame — i.e. whether the run is settling
        /// on four corners standing still (the strong signal) or on the frame
        /// difference (the fallback). Phase 2.
        var hasRectangle: Bool = false
        /// The rectangle trigger has nothing flat to photograph. A camera that
        /// is deliberately not firing must say why.
        var waitingForRectangle: Bool = false
        /// Which machine is deciding — `ScannerEngine.Trigger`'s raw value. The
        /// HUD's whole vocabulary changes with it: under the document trigger
        /// there is no "move something" to ask for.
        var trigger: String = ScannerEngine.Trigger.motion.rawValue
        /// The detector can see something flat and the named stock has refused
        /// it (see `RectangleDetector.isRefusingOnShape`). Told apart from
        /// "nothing in view" in the HUD because the fix is a different one:
        /// this is "you are pointed at the wrong thing, or the wrong stock is
        /// selected", not "put a page down".
        var refusingOnShape: Bool = false
        /// Frames averaged into each pose — the BLEND dial. 1 is a plain pose.
        var framesPerPose: Int = 1
        /// A pose's frames are all in and are being averaged and written. The
        /// pose count cannot move until this finishes, so the HUD says what the
        /// wait is rather than looking stalled.
        var isStacking: Bool = false
    }

    @Published var scannerState: ScannerState?

    /// Bumped each time a pose is actually asked for by hand (see
    /// `captureScannerPoseNow`). The capture screen's confirmation — the
    /// "✓ Captured" flash and the haptic — hangs off this rather than off the
    /// button's own action, so the feedback fires when a frame really went out
    /// and stays silent when the request was refused (a pose already in flight,
    /// or the run's frame cap reached).
    @Published private(set) var scannerManualCaptures = 0

    /// The flat object the Scanner can currently see, normalised bottom-left
    /// origin, or nil when there is none. Drawn as the viewfinder's quad
    /// overlay and stamped into the sidecar at capture.
    ///
    /// Separate from `scannerState` rather than a field on it, because the two
    /// change at different rates and for different reasons: the state changes
    /// when the shoot's phase does, the quad moves whenever the page or the
    /// camera does. Folding them together would redraw the whole HUD at the
    /// detector's rate.
    @Published var scannerRectangle: NormalizedQuad?

    /// Which way up the image `scannerRectangle` was measured in — the run's
    /// **capture** orientation, frozen at start with everything else about the
    /// run.
    ///
    /// It travels with the quad because a quad without it is ambiguous. The
    /// corners are in the pose the *still* is written at (so the sidecar and
    /// `PerspectiveCorrector` need no conversion), and the preview is drawn in
    /// the *interface* orientation. Those are the same thing right up until
    /// they are not — the rotation lock, and the flat-over-a-desk pose a copy
    /// stand puts the device in, where `UIDeviceOrientation` reads faceUp and
    /// the last known pose stands. The overlay converts by the difference; a
    /// quarter turn of error is the whole width of a page.
    @Published var scannerRectangleOrientation: QuadOrientation = .right

    /// The spacing the run in flight is really using, or nil when nothing is
    /// running or nothing is pacing itself.
    ///
    /// Exists because the dial's value stops being the truth the moment EVERY
    /// goes to Auto. A remote reading the dial then reports a number the camera
    /// is not using — observed on an iPad Air (2026-08-16): the wire said
    /// "every 5 s" for a Holy Grail run whose frames were landing 5.4 s apart
    /// off a 3 s Auto floor, so the one surface that exists to tell you what a
    /// camera across a field is doing was quoting a setting instead.
    @Published var activeIntervalSeconds: Double?

    /// Over/under exposure for the ramp, in stops — the Holy Grail answer to
    /// an exposure lock. The ramp keeps following the light; this decides how
    /// bright "following it" means, relative to what the camera metered when
    /// the shoot began. Live: turning it mid-run walks the exposure there at
    /// the ramp's own rate limit, so it can be dialled during a shoot without
    /// putting a step in the sequence.
    @Published var holyGrailBias: Double = 0 {
        didSet {
            let stops = min(max(holyGrailBias, -3), 3)
            sessionQueue.async {
                self.holyGrailBiasStops = stops
                self.applyExposureTargetBias(stops)
                #if os(iOS)
                self.publishHolyGrailState()
                #endif
            }
        }
    }

    /// Pushes the over/under exposure onto the device's own AE compensation.
    ///
    /// This is the whole control, and putting it *on the device* rather than
    /// inside the ramp is what makes it behave:
    ///
    /// - **Before a shoot** the preview moves with it. AE is live then, so the
    ///   viewfinder shows exactly what the run will open on. (A bias held only
    ///   inside the ramp engine changed nothing until the first frame — the
    ///   control looked dead.)
    /// - **At the start of a shoot** the seed is read off a camera that has
    ///   already settled at the biased exposure, so the run *begins* where it
    ///   was set rather than ramping into it a third of a stop at a time.
    /// - **During a shoot** it shifts the meter's target, so the ramp's own
    ///   measurement carries it and the exposure walks there smoothly.
    ///
    /// sessionQueue-confined.
    private func applyExposureTargetBias(_ stops: Double) {
        #if os(iOS)
        guard let device = videoDevice else { return }
        let clamped = min(max(Float(stops), device.minExposureTargetBias),
                          device.maxExposureTargetBias)
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            device.setExposureTargetBias(clamped, completionHandler: nil)
        } catch {
            LLog("exposure bias: lockForConfiguration failed — \(error.localizedDescription)")
        }
        #endif
    }

    /// Whether the active camera source can produce Live Blend DNG — i.e.
    /// offers Bayer RAW capture. Honest by construction: computed from the
    /// photo output's actual RAW formats, never assumed.
    struct LiveBlendDNGSupport: Equatable {
        var isSupported: Bool
        var reason: String?
        /// The sensor frame DNG captures deliver (the photo configuration's
        /// active format — full 4:3 on iPhones), so the UI can present the
        /// true resolution and aspect instead of the 16:9 video format.
        var sensorDimensions: CaptureResolution?
    }

    @Published var liveBlendDNGSupport = LiveBlendDNGSupport(
        isSupported: false, reason: "Checking camera…")

    /// Whether the photo output can deliver HEIC stills — its
    /// `availablePhotoCodecTypes` lists HEVC. Published after each camera
    /// set-up, like `liveBlendDNGSupport`; the format sheet offers HEIC only
    /// while it holds.
    @Published private(set) var stillsHEICSupported = false

    /// sessionQueue: whether this run's processed stills are HEIC — the
    /// stored Output choice, if the photo output can deliver it, else JPEG.
    /// Decided once when a stills run starts, so the settings, the file
    /// names and the capture log agree for the whole run.
    ///
    /// ⚠️ HEIC stills — and each blended window's HEIC — go through the
    /// hardware HEVC encoder, the one video recording and the clip exports
    /// (the `hevc10` blend profile, ProRes→HEVC conversion, Clone and
    /// compress's HEIC) use. A stills run never records video, but an export
    /// running at the same time shares that encoder; "Cannot Encode" is the
    /// symptom (`Errors.swift`). Not mitigated — flagged (2026-09-27).
    private(set) var runStillsHEIC = false

    /// sessionQueue: the stored Output choice, resolved against the device.
    private func resolveRunStillsHEIC() -> Bool {
        let stored = IntervalOutputFormat(
            rawValue: UserDefaults.standard.string(forKey: IntervalOutputFormat.defaultsKey) ?? "") ?? .jpeg
        return stored == .heic && photoOutput.availablePhotoCodecTypes.contains(.hevc)
    }

    /// The capture log's format word for a processed-stills run.
    private func processedStillsFormatName() -> String {
        (runStillsHEIC ? "heic" : "jpeg") + (FlatCapture.isEnabled(.stills) ? "-flat" : "")
    }

    /// Actual dimensions of the live feed the preview layer is showing
    /// (published from every (re)configuration), so the viewfinder
    /// letterboxes to what the sensor really delivers — the 4:3 photo feed
    /// while a DNG shoot is armed, the 16:9 video format otherwise.
    @Published var previewDimensions: CaptureResolution?

    /// "Capture Flat" for video: when true, video capture uses Apple Log on
    /// devices that support it (iPhone 15 Pro and later). Set from the capture
    /// screen (video mode + Capture Flat on). Stills ignore this — their flat
    /// pass is a post-capture Core Image grade (`FlatCapture`), not a sensor
    /// colour space. Toggling re-applies the colour space to the live session.
    @Published var appleLogEnabled = false {
        didSet {
            guard appleLogEnabled != oldValue else { return }
            applyVideoColorSpace()
            // The toggle changes two derived answers, so re-derive both: the
            // format sort prefers Log-capable formats while Log is on (the
            // active format may need to change for Log to engage at all), and
            // the burst list is asked with Log as a requirement (at 1080p a
            // 240 fps burst exists only without Log). Same busy guards as the
            // pickers — mid-run the sheet is unreachable anyway.
            sessionQueue.async {
                guard self.isConfigured, !self.movieOutput.isRecording,
                      self.intervalTimer == nil, !self.isLiveBlendActive else { return }
                self.refreshCaptureOptions()
                self.publishFormat()
            }
        }
    }

    /// True when the current camera device offers Apple Log on any of its
    /// formats — the gate for showing the Capture Flat toggle's Log wording in
    /// Video mode. Published from `publishFormat()` rather than computed on
    /// demand: the capture screen evaluates its Log gate on appear, which is
    /// before `configureIfNeeded` has assigned `videoDevice` — a computed
    /// property answered false there and the answer was never re-asked, so
    /// Capture Flat latched off for the whole session (found 2026-08-14).
    @Published private(set) var supportsAppleLog = false

    /// Whether the *selected* resolution + frame rate can shoot Apple Log —
    /// the capability matrix's answer, published by `refreshCaptureOptions`.
    /// `supportsAppleLog` is about the device; this is about the selection
    /// (a Log-capable phone still has no Log at 4032×3024), and it is what
    /// the format sheet's footer states.
    @Published private(set) var appleLogAvailableForSelection = false

    /// Applies the requested video colour space (Apple Log when enabled and the
    /// *active* format supports it, otherwise sRGB) to the live device. No-op
    /// while recording — the format/colour space must not change mid-take.
    /// Called on `appleLogEnabled` changes and re-asserted after every
    /// `activeFormat` switch (which resets the colour space to the default).
    private func applyVideoColorSpace() {
        #if os(iOS)
        guard #available(iOS 17.2, *) else { return }
        sessionQueue.async {
            guard let device = self.videoDevice, !self.movieOutput.isRecording else { return }
            self.assertColorSpace(on: device)
        }
        #endif
    }

    #if os(iOS)
    /// The one place the colour space is actually written, and the fix for
    /// Capture Flat recording Rec.709 no matter what (2026-08-14, verified
    /// against a real shoot's files): `AVCaptureSession
    /// .automaticallyConfiguresCaptureDeviceForWideColor` defaults to YES, and
    /// its header is explicit — *"If you wish to set AVCaptureDevice's
    /// activeColorSpace manually, and prevent the AVCaptureSession from undoing
    /// your work, you must set automaticallyConfiguresCaptureDeviceForWideColor
    /// to NO."* Every `.appleLog` write this app made without taking that
    /// ownership was silently reverted by the session.
    ///
    /// Ownership is taken only while Log is engaged and handed back when it
    /// isn't, so the still modes keep the session's own wide-colour behaviour
    /// (P3 photos when a photo output is present).
    ///
    /// sessionQueue-confined. `deviceIsLocked` says the caller already holds
    /// `lockForConfiguration` (the `applyCaptureFormat` re-assert does; nesting
    /// the lock is undefined, so it must not be taken twice).
    @available(iOS 17.2, *)
    private func assertColorSpace(on device: AVCaptureDevice, deviceIsLocked: Bool = false) {
        let wantLog = appleLogEnabled
            && device.activeFormat.supportedColorSpaces.contains(.appleLog)

        func write(_ space: AVCaptureColorSpace) {
            guard device.activeColorSpace != space else { return }
            if deviceIsLocked {
                device.activeColorSpace = space
            } else {
                do {
                    try device.lockForConfiguration()
                    device.activeColorSpace = space
                    device.unlockForConfiguration()
                } catch {
                    LLog("colour space: lockForConfiguration failed — \(error.localizedDescription)")
                    return
                }
            }
            LLog("colour space → \(space == .appleLog ? "Apple Log" : "sRGB")")
        }

        if wantLog {
            // Ownership BEFORE the write, or the session undoes it.
            if session.automaticallyConfiguresCaptureDeviceForWideColor {
                session.automaticallyConfiguresCaptureDeviceForWideColor = false
            }
            write(.appleLog)
        } else if !session.automaticallyConfiguresCaptureDeviceForWideColor {
            // Leave the device in the state the session expects before handing
            // the colour space back to it.
            write(.sRGB)
            session.automaticallyConfiguresCaptureDeviceForWideColor = true
        }
        // Ownership never taken and Log not wanted: the session already owns
        // the colour space and is keeping it sRGB/P3 itself — nothing to do,
        // and a manual write here would be undone anyway.
    }
    #endif

    /// A pending "stop at…" set from the Watch remote. Time-based stops hold
    /// a deadline; frame-based stops in Interval/Live Blend hold an absolute
    /// output-count target. Enforced here (not on the Watch) so the stop
    /// fires even when the Watch app is suspended.
    struct ScheduledStop: Equatable {
        var unit: ScheduledStopUnit
        var deadline: Date?
        var targetCount: Int?
    }

    @Published var scheduledStop: ScheduledStop?
    private var scheduledStopWorkItem: DispatchWorkItem?

    /// A ramp/marker interval relative to the recording start, for the
    /// on-screen segment strip. `end == nil` while the interval is open.
    struct RampSpan: Identifiable, Equatable {
        let id: Int
        var start: TimeInterval
        var end: TimeInterval?
    }

    /// All called on the main queue.
    var onFinishVideo: ((URL) -> Void)?
    var onFinishLiveCapture: ((LiveCaptureResult) -> Void)?
    var onFinishPhotos: (([URL]) -> Void)?
    var onFinishLiveBlend: ((LiveBlendCaptureResult) -> Void)?

    // sessionQueue-confined; the output is added lazily on the first Live
    // Blend run and stays attached (delegate cleared between runs).
    private var liveBlendOutput: AVCaptureVideoDataOutput?
    // sessionQueue-confined; the test-card rig's sparse preview tap. Unlike
    // the Live Blend output this one is REMOVED from the session when the rig
    // stops watching, so recordings never carry an extra output.
    private var testCardOutput: AVCaptureVideoDataOutput?
    /// The Watch framing preview's tap. A separate output from the test card's
    /// rather than a shared one with a swappable delegate: whichever attached
    /// second would silently steal the other's frames, and both are session
    /// surgery in the one area of this class where a mistake kills recordings
    /// outright. Two outputs that each own their lifetime cannot do that.
    private var framingOutput: AVCaptureVideoDataOutput?
    /// The Photo viewfinder's live shape pass (see LiveShapeFinder.swift). A
    /// third output for the reason the second is a second: each owns its
    /// lifetime, none can steal another's frames, and every capture start
    /// detaches all three inline.
    private var shapeOutput: AVCaptureVideoDataOutput?
    /// Log-only, while the shape tap is attached: the camera's own pressure
    /// reading is the one number that says whether the pass is costing the
    /// viewfinder its frame rate (the run-time guard only watches a shoot).
    private var shapePressureObservation: NSKeyValueObservation?
    private var liveBlendController: LiveBlendController?
    #if os(iOS)
    private var liveBlendRawController: LiveBlendRawController?
    #endif

    /// Auto blend's device ceiling for the run in flight, measured at start and
    /// re-measured when the thermal state moves. Held rather than passed by
    /// value because a re-profile has to reach a controller that is already
    /// running — the closure the controller was handed reads through this.
    private let capabilityProfileHolder = CapabilityProfileHolder()
    private var thermalObserver: NSObjectProtocol?
    #if os(iOS)
    /// Held for the probe's lifetime — it owns the capture delegate the photo
    /// output is talking to, and AVFoundation keeps only a weak reference.
    private var capabilityProfiler: DeviceCapabilityProfiler?
    #endif

    /// True while a Live Blend run is collecting or draining. Guards the
    /// format/lens setters the same way recording and interval capture do.
    private var isLiveBlendActive: Bool {
        #if os(iOS)
        if liveBlendRawController?.isActive == true { return true }
        #endif
        return liveBlendController?.isActive == true
    }

    override init() {
        super.init()
        restoreRememberedSettings()
        rotation.onChange = { [weak self] angles in
            guard let self else { return }
            #if os(iOS)
            // The cache the capture queue reads. Only the cache — output
            // connections are turned at each run's start (and re-asserted per
            // segment/tick with the run-locked value), never mid-run.
            self.latestCaptureAngle = angles.capture
            #endif
            // Deferred a turn: the tracker publishes from inside the preview's
            // `makeUIView`/`didMoveToWindow`, and an ObservableObject must not
            // change in the middle of a SwiftUI update.
            let coordinated = self.rotation.isCoordinated
            DispatchQueue.main.async {
                self.rotationAngles = angles
                self.rotationIsCoordinated = coordinated
            }
        }
    }

    /// Seed the capture settings from the previous shoot when "Remember
    /// recording settings" is on. Runs before the session is configured;
    /// values the current device can't provide fall back gracefully in
    /// `refreshCaptureOptions`.
    private func restoreRememberedSettings() {
        guard RecordingSettingsStore.isEnabled else { return }
        preferredStopFactor = RecordingSettingsStore.stopDisplayFactor
        if let resolution = RecordingSettingsStore.resolution {
            selectedResolution = resolution
        }
        // Seed the burst resolution from the base first, so a store that has
        // never held one (or a device that no longer offers it) lands on the
        // pre-feature behaviour of one resolution throughout.
        selectedBurstResolution = selectedResolution
        if let frameRate = RecordingSettingsStore.frameRate {
            selectedFrameRate = frameRate
        }
        if let rampFrameRate = RecordingSettingsStore.rampFrameRate {
            selectedRampFrameRate = rampFrameRate
        }
        if let rampResolution = RecordingSettingsStore.rampResolution {
            selectedBurstResolution = rampResolution
        }
        if let stabilization = RecordingSettingsStore.stabilization {
            isVideoStabilizationEnabled = stabilization
            videoStabilizationRequested = stabilization
        }
    }

    // True between start() and stop(): the capture screen is up and wants a
    // running session. Used to auto-resume after a background interruption
    // (screen lock, Control Center, a momentary background) without which the
    // camera stays dead until the view is dismissed and reopened.
    private var shouldBeRunning = false

    /// The capture screen's current mode, mirrored here purely so the session
    /// log can name it ("Photo", "Bulb", "Interval", "Video"). The camera
    /// itself is mode-agnostic — it is told which run to start — so this is a
    /// label, never a switch. Set by CaptureView.
    var loggedCaptureMode = CaptureMode.video.rawValue
    /// Photo mode's viewfinder runs at the format's own rate, up to 30 fps,
    /// instead of the per-lens rate Interval remembers. 10/12/15 are blend
    /// acquisition rates — a stills viewfinder has no blend stream to feed
    /// and no heat budget to hold, and at 10 fps the tele's preview stutters
    /// and the ISP is free to use 100 ms exposures that blur every edge
    /// (2026-09-11: the 5× viewfinder at a stored 10 fps). sessionQueue-
    /// confined; set through `setPhotoViewfinder`. The stored preference is
    /// untouched — this never persists anything.
    private var photoViewfinderActive = false
    /// Photo or Interval on screen: the modes whose stills come from the photo
    /// output, where video stabilization and the video frame rate are not the
    /// format's job — see `captureFormatMatch(stills:)`. sessionQueue-confined;
    /// set through `setStillsCapture`.
    private var stillsCaptureActive = false
    /// The stills size `refreshCaptureOptions` last put in effect, kept here
    /// on the session queue: `selectedResolution` is published to the main
    /// queue a beat later, so session-queue code reading it can see the size
    /// the previous mode had.
    private var stillsResolutionInEffect: CaptureResolution?
    /// What the run's stills are measured against (`checkDeliveredStill`), and
    /// how many came out short. sessionQueue-confined.
    private var intervalStillExpected: StillsSizing.Size?
    private var intervalStillsShort = 0
    private var intervalStillShortDetail: String?

    /// What the session log should report as this session's frame count: the
    /// stills or blended outputs a run produced, else the recorded segment
    /// count. Whatever is truthfully known at teardown.
    private var loggedFrameCount: Int? {
        if photoCount > 0 { return photoCount }
        if liveBlendOutputCount > 0 { return liveBlendOutputCount }
        if segmentCount > 0 { return segmentCount }
        return nil
    }

    /// The live capture setup, for `session_start` / `format_change`. Reads
    /// the requested values (not the device's active format) so it is safe to
    /// call before the session has finished configuring.
    private func logFormatSnapshot() -> CaptureSessionLogger.FormatSnapshot {
        CaptureSessionLogger.FormatSnapshot(
            width: Int(selectedResolution.width),
            height: Int(selectedResolution.height),
            fps: selectedFrameRate,
            codec: selectedResolution.isProRes ? "ProRes" : "H.264/HEVC",
            stabilization: videoStabilizationStatus,
            appleLog: appleLogEnabled,
            lens: selectedStop?.chipLabel,
            mode: loggedCaptureMode)
    }

    func start() {
        LLog("start() called")
        installSessionLogging()
        #if os(macOS)
        installCameraSelectionObserver()
        #endif
        CaptureSessionLogger.shared.beginSession(
            mode: loggedCaptureMode, format: logFormatSnapshot())
        shouldBeRunning = true
        AVCaptureDevice.requestAccess(for: .video) { granted in
            LLog("access granted=\(granted)")
            DispatchQueue.main.async { self.isAuthorized = granted }
            guard granted else { return }
            self.sessionQueue.async {
                self.configureIfNeeded()
                self.reconcileSettingsDrivenState()
                if !self.session.isRunning {
                    LLog("startRunning()")
                    self.session.startRunning()
                    LLog("after startRunning isRunning=\(self.session.isRunning)")
                }
            }
        }
    }

    /// Closes this session's log: it ends the way a session is supposed to,
    /// so the file is written off and removed. Only a session that never
    /// reaches here — a crash, a force-quit — leaves a log behind for
    /// Incomplete Captures. Idempotent, and called from both ends of the
    /// capture screen's teardown (`stop()` and its disappear clean-up), since
    /// not every way out of that screen stops the camera.
    func endSessionLog(reason: String = "normal") {
        CaptureSessionLogger.shared.endSession(reason: reason, frameCount: loggedFrameCount)
    }

    func stop() {
        LLog("stop() called")
        endSessionLog()
        shouldBeRunning = false
        cancelScheduledStop()
        sessionQueue.async {
            self.intervalTimer?.cancel()
            self.intervalTimer = nil
            self.removeRunThermalGuard()
            // Cancelling the timer is not finishing the run: `intervalActive`
            // and the published `isIntervalRunning` used to survive this, and a
            // stranded `isIntervalRunning` refuses every tap-to-focus for the
            // life of the controller (`focusPreview`) while leaving lens changes
            // working — which is what made pinching look like a focus fix.
            // Deliberately not `finishIntervalOnQueue()`: an abandoned run's
            // frames are Incomplete Captures' business, not a finished project.
            if self.intervalActive {
                self.intervalActive = false
                // Close, never delete: the frames and their sidecar are
                // Incomplete Captures' material now.
                self.intervalWriter?.close()
                self.intervalWriter = nil
                self.releaseRunFocusLock()
                DispatchQueue.main.async { self.isIntervalRunning = false; LLPerf.event("run flag off", "abandoned") }
            }
            if self.movieOutput.isRecording {
                self.isDiscardingSequence = true
                self.movieOutput.stopRecording()
            }
            // Discard-teardown for an abandoned Live Blend run (screen closed
            // mid-capture). A gracefully finished run is already inactive by
            // the time its finish handler calls stop(), so this leaves the
            // handed-over temp frames alone.
            #if os(iOS)
            if let rawController = self.liveBlendRawController, rawController.isActive {
                // Before the format restore below: a bracket already queued
                // behind this block must not see a ramp target once the run
                // is torn down — the settings themselves are range-proof
                // (`current` constants), but the honesty guard would compare
                // straggler frames against a dead target.
                self.holyGrailAppliedExposure.set(nil)
                rawController.requestStop(discard: true)
                self.restoreAfterDNGRun()
                DispatchQueue.main.async { self.isLiveBlendRunning = false }
            }
            #endif
            if let controller = self.liveBlendController, controller.isActive {
                self.liveBlendOutput?.setSampleBufferDelegate(nil, queue: nil)
                controller.requestStop(discard: true)
                self.restoreVideoFrameDuration()
                DispatchQueue.main.async { self.isLiveBlendRunning = false }
            }
            #if os(iOS)
            // Backstop for the abandoned-run path: closing the screen mid-scan
            // stops the session without going through `finishScannerOnQueue`
            // (an abandoned run's frames are Incomplete Captures' business),
            // and a torch left burning behind a closed camera screen is the
            // most conspicuous bug this feature could have. Idempotent.
            self.disableScannerTorch()
            #endif
            if self.session.isRunning {
                LLog("stopRunning()")
                self.session.stopRunning()
            }
        }
    }

    /// Takes a closing preview layer off the session on the session queue —
    /// behind any `stop()` already queued there — and keeps the layer alive
    /// until then, so its last release never touches the session. Detaching it
    /// on the main thread can deadlock on the Mac: a `stopRunning()` in flight
    /// holds the session's lock while the movie output waits on the main
    /// thread, and a preview layer freed on the main thread (inside the Core
    /// Animation commit that removes the capture screen) takes that same lock
    /// to leave the session. That is the hang of 2026-12-07, after Stop ended
    /// an Interval shoot and its finish closed the capture screen.
    func detachPreviewLayer(_ layer: AVCaptureVideoPreviewLayer) {
        sessionQueue.async {
            LLog("preview layer: detached from the session")
            // A layer change off the main thread needs its own transaction.
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.session = nil
            CATransaction.commit()
        }
    }

    /// Resume the session after an interruption ends or the app returns to the
    /// foreground, as long as the capture screen still wants it running.
    private func resumeIfNeeded(_ trigger: String) {
        sessionQueue.async {
            guard self.shouldBeRunning, self.isConfigured, !self.session.isRunning else { return }
            LLog("resume(\(trigger)): startRunning()")
            self.session.startRunning()
            LLog("resume(\(trigger)): isRunning=\(self.session.isRunning)")
        }
    }

    #if os(iOS)
    /// Temporary: log the session's own lifecycle so we can see interruptions
    /// and runtime errors (the source of the -17281/-12784 Fig asserts) with
    /// their reasons and timing. Registered once.
    private var sessionLoggingInstalled = false
    private func installSessionLogging() {
        guard !sessionLoggingInstalled else { return }
        sessionLoggingInstalled = true
        let nc = NotificationCenter.default
        nc.addObserver(forName: .AVCaptureSessionRuntimeError, object: session, queue: nil) { [weak self] note in
            let err = note.userInfo?[AVCaptureSessionErrorKey] as? NSError
            LLog("‼️ RuntimeError code=\(err?.code ?? 0) \(err?.localizedDescription ?? "")")
            // Media services reset etc. — try to bring the session back.
            self?.resumeIfNeeded("runtimeError")
        }
        nc.addObserver(forName: .AVCaptureSessionWasInterrupted, object: session, queue: nil) { note in
            let raw = (note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? NSNumber)?.intValue ?? -1
            LLog("⏸️ Interrupted reason=\(raw) (\(Self.interruptionReasonName(raw)))")
        }
        nc.addObserver(forName: .AVCaptureSessionInterruptionEnded, object: session, queue: nil) { [weak self] _ in
            LLog("▶️ InterruptionEnded")
            self?.resumeIfNeeded("interruptionEnded")
        }
        nc.addObserver(forName: .AVCaptureSessionDidStartRunning, object: session, queue: nil) { _ in
            LLog("✅ DidStartRunning")
        }
        nc.addObserver(forName: .AVCaptureSessionDidStopRunning, object: session, queue: nil) { _ in
            LLog("🛑 DidStopRunning")
        }
        // Belt and suspenders: some background interruptions don't post
        // InterruptionEnded, so also resume when the app becomes active.
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in
            LLog("app didBecomeActive")
            self?.resumeIfNeeded("didBecomeActive")
        }
    }

    private static func interruptionReasonName(_ raw: Int) -> String {
        switch AVCaptureSession.InterruptionReason(rawValue: raw) {
        case .videoDeviceNotAvailableInBackground: return "notAvailableInBackground"
        case .audioDeviceInUseByAnotherClient: return "audioInUse"
        case .videoDeviceInUseByAnotherClient: return "videoInUse"
        case .videoDeviceNotAvailableWithMultipleForegroundApps: return "multipleForegroundApps"
        case .videoDeviceNotAvailableDueToSystemPressure: return "systemPressure"
        default: return "other"
        }
    }
    #else
    private func installSessionLogging() {}
    #endif

    private var isConfigured = false

    private func configureIfNeeded() {
        guard !isConfigured else { return }
        LLog("configureIfNeeded: begin")
        isConfigured = true
        let optics = Self.captureOpticsDevice()
        opticsDevice = optics
        #if os(iOS)
        // Bayer RAW is a physical-device capability (the virtual camera
        // reports none — probe 2026-08-04), and the list only populates in a
        // photo configuration, so the DNG gate is probed on the physical
        // wide before the optics input goes in. All pre-startRunning, so the
        // extra configuration passes never show on screen.
        let probeDevice = (optics?.isVirtualDevice == true)
            ? optics.flatMap(Self.physicalWide(of:))
            : optics
        if let probeDevice, let probeInput = try? AVCaptureDeviceInput(device: probeDevice) {
            session.beginConfiguration()
            session.sessionPreset = .photo
            if session.canAddInput(probeInput) { session.addInput(probeInput) }
            if session.canAddOutput(photoOutput) { session.addOutput(photoOutput) }
            session.commitConfiguration()
            let rawFormats = availableBayerRawFormats()
            let dims = CMVideoFormatDescriptionGetDimensions(probeDevice.activeFormat.formatDescription)
            wideRAWProbe = (
                !rawFormats.isEmpty,
                rawFormats.isEmpty ? nil : CaptureResolution(width: dims.width, height: dims.height))
            bayerRAWProbeByDevice[probeDevice.uniqueID] = wideRAWProbe
            LLog("liveblend-dng: configure probe \(probeDevice.localizedName) bayerRAW=\(wideRAWProbe.supported) sensor=\(dims.width)x\(dims.height)")
            session.beginConfiguration()
            session.removeInput(probeInput)
            session.commitConfiguration()
        }
        #endif
        session.beginConfiguration()
        session.sessionPreset = .high
        if let optics, let input = try? AVCaptureDeviceInput(device: optics),
           session.canAddInput(input) {
            session.addInput(input)
            videoInput = input
            videoDevice = optics
        }
        if session.canAddOutput(movieOutput) { session.addOutput(movieOutput) }
        if !session.outputs.contains(photoOutput), session.canAddOutput(photoOutput) {
            session.addOutput(photoOutput)
        }
        #if os(iOS)
        // The ceiling every `AVCapturePhotoSettings` this app makes is measured
        // against — raised here, inside the configuration block and before the
        // session ever runs, which is the only place raising it is free.
        //
        // It defaults to `.balanced`, and `capturePhoto(with:)` raises
        // `NSInvalidArgumentException` — not an error, a **crash** — for any
        // settings asking for more than the output allows. Scanner asks for
        // `.quality` on its processed path, because a pose is a measurement and
        // nothing is waiting on the next frame but a human moving an object.
        // That path was unreachable on any device with Bayer RAW until the
        // format dial started being honoured (2026-08-17), so the mismatch had
        // never been executed; the first JPEG Scanner shoot on an iPhone 16 Pro
        // died on it.
        if photoOutput.maxPhotoQualityPrioritization.rawValue
            < AVCapturePhotoOutput.QualityPrioritization.quality.rawValue {
            photoOutput.maxPhotoQualityPrioritization = .quality
        }
        #endif
        session.commitConfiguration()
        // An `AVCaptureDevice` is process-global: its focus mode outlives this
        // session, this controller and the capture screen, while every flag that
        // tracks a hold is fresh here. A device left `.locked` by an earlier
        // screen would therefore come back locked with nothing knowing to
        // release it — no hold to re-assert, no owner to hand it back — and only
        // a lens change (which rewrites `activeFormat`) or a relaunch would free
        // it. This is the one write that makes a new capture screen mean a
        // camera that focuses for itself.
        resumeContinuousAutoFocus()
        // Format introspection only — no session work, no sensor swap — so it
        // is safe here on the session queue before the session starts running.
        // Everything downstream (`refreshCaptureOptions`) reads its answers.
        capabilityMatrix = DeviceCapabilityMatrix.loadOrProbe(devices: allCaptureDevices())
        LLog("capability matrix: \(capabilityMatrix?.validBurstOptions.count ?? 0) configurations"
             + " from \(allCaptureDevices().count) devices")
        #if os(iOS)
        if let optics { installConstituentLogging(on: optics) }
        #endif
        deriveStops()
        refreshCaptureOptions()
        if let device = videoDevice { runStillsSelfTest(on: device) }
        applyVideoStabilization()
        publishFormat()
        publishLiveBlendDNGSupport()
        LLog("configureIfNeeded: done, inputs=\(session.inputs.count) outputs=\(session.outputs.count)")
    }

    /// Every camera the app can record through: the optics device, plus its
    /// physical constituents when it is a virtual multi-cam. The matrix needs
    /// all of them because a run can be pinned to a constituent, and the
    /// pickers must then describe that constituent's own formats.
    private func allCaptureDevices() -> [AVCaptureDevice] {
        #if os(macOS)
        // Every attached camera, not just the one in the session: one probe
        // then covers whatever the Camera menu switches to, so picking a
        // different camera doesn't invalidate the cache and re-probe. Reading
        // format lists opens no session, so the extra cameras cost nothing.
        return CameraDevices.connectedDevices()
        #else
        guard let optics = opticsDevice else { return [] }
        var devices = [optics]
        func append(_ device: AVCaptureDevice) {
            guard !devices.contains(where: { $0.uniqueID == device.uniqueID }) else { return }
            devices.append(device)
        }
        if optics.isVirtualDevice { optics.constituentDevices.forEach(append) }
        if let wide = Self.physicalWide(of: optics) { append(wide) }
        return devices
        #endif
    }

    /// Bayer RAW formats offered by the photo output *in its current
    /// configuration*, queried live on iOS. macOS has no RAW photo capture
    /// API at all (AVCapturePhotoSettings(rawPixelFormatType:) is marked
    /// unavailable), so the Mac is always empty by construction.
    private func availableBayerRawFormats() -> [OSType] {
        #if os(iOS)
        return photoOutput.availableRawPhotoPixelFormatTypes
            .filter { AVCapturePhotoOutput.isBayerRAWPixelFormat($0) }
        #else
        return []
        #endif
    }

    #if os(iOS)
    /// Per-device probe results, sessionQueue-confined: RAW support plus the
    /// photo configuration's sensor frame (what a DNG capture delivers).
    private var bayerRAWProbeByDevice: [String: (supported: Bool, sensor: CaptureResolution?)] = [:]
    #endif

    private func deviceSupportsBayerRAW() -> Bool {
        probeBayerRAW().supported
    }

    /// Whether the current camera can capture Bayer RAW at all, and at what
    /// sensor frame. The video-recording formats LetsLapse pins for fps
    /// control never offer RAW — the list is only populated in a photo
    /// configuration — so this probes `.photo` once per device and restores
    /// the pinned format. (Reading the list in the video configuration was
    /// the bug that made an iPhone 16 Pro report "no RAW" and silently fall
    /// back to JPEG.)
    private func probeBayerRAW() -> (supported: Bool, sensor: CaptureResolution?) {
        #if os(iOS)
        guard let device = videoDevice else { return (false, nil) }
        // Virtual devices never offer Bayer RAW (probe 2026-08-04) — the
        // standard world answers from the physical wide's configure-time
        // probe instead of flipping presets to learn nothing.
        if device.isVirtualDevice { return wideRAWProbe }
        if let cached = bayerRAWProbeByDevice[device.uniqueID] { return cached }
        let previousPreset = session.sessionPreset
        session.beginConfiguration()
        session.sessionPreset = .photo
        session.commitConfiguration()
        let supported = !availableBayerRawFormats().isEmpty
        let dims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        let sensor = supported ? CaptureResolution(width: dims.width, height: dims.height) : nil
        // Cache before restoring: the restore re-pins the format, which
        // republishes support and would otherwise probe again forever.
        bayerRAWProbeByDevice[device.uniqueID] = (supported, sensor)
        session.beginConfiguration()
        session.sessionPreset = previousPreset
        session.commitConfiguration()
        // While the photo-aspect preview is armed, the session must stay in
        // the photo configuration — re-pinning the video format here would
        // snap the viewfinder back to 16:9.
        if photoAspectPreviousPreset == nil {
            applyCaptureFormat(resolution: selectedResolution, fps: selectedFrameRate)
        }
        LLog("liveblend-dng: probe \(device.localizedName) bayerRAW=\(supported) sensor=\(dims.width)x\(dims.height)")
        return (supported, sensor)
        #else
        return (false, nil)
        #endif
    }

    private func publishLiveBlendDNGSupport() {
        let probe = probeBayerRAW()
        let support: LiveBlendDNGSupport
        if probe.supported {
            support = LiveBlendDNGSupport(
                isSupported: true, reason: nil, sensorDimensions: probe.sensor)
        } else {
            #if os(macOS)
            support = LiveBlendDNGSupport(
                isSupported: false,
                reason: "Webcams deliver processed video, not RAW sensor data.")
            #else
            support = LiveBlendDNGSupport(
                isSupported: false,
                reason: "This camera does not provide RAW sensor data.")
            #endif
        }
        let heic = photoOutput.availablePhotoCodecTypes.contains(.hevc)
        DispatchQueue.main.async {
            if self.liveBlendDNGSupport != support {
                self.liveBlendDNGSupport = support
            }
            if self.stillsHEICSupported != heic {
                self.stillsHEICSupported = heic
            }
        }
    }

    // MARK: - Photo-aspect preview (armed DNG framing)

    /// The preset to restore when the photo-aspect framing preview disarms.
    /// Non-nil exactly while the preview is armed. sessionQueue-confined.
    private var photoAspectPreviousPreset: AVCaptureSession.Preset?

    /// Presents the sensor's true capture frame while a DNG interval shoot
    /// is armed: DNG captures the full 4:3 sensor, so framing switches the
    /// session to the photo configuration (and back on disarm) rather than
    /// letting a 16:9 video letterbox promise framing the file won't have.
    /// No-op while any capture is running — the DNG run flips the preset
    /// itself, and its restore leaves the armed configuration in place.
    /// The horizontal field of view of what the viewfinder shows right now,
    /// in degrees: the active constituent's own format, narrowed by whatever
    /// digital crop the current zoom applies on top of that constituent's
    /// native factor (a 16 Pro at 3× is the wide at a 1.5× crop, at 5× the
    /// tele at 1×). Main-thread read of KVO-able device state, for the shape
    /// register: a rectangle's true proportions are only recoverable from the
    /// angle it was seen at when the lens is known, and zoom is part of the
    /// lens. nil without a device.
    var currentHorizontalFieldOfView: Double? {
        guard let device = videoDevice else { return nil }
        #if os(iOS)
        let zoom = Double(device.videoZoomFactor)
        var format = device.activeFormat
        var base = 1.0
        if device.isVirtualDevice, let primary = device.activePrimaryConstituent {
            format = primary.activeFormat
            let constituents = device.constituentDevices
            let switchOvers = device.virtualDeviceSwitchOverVideoZoomFactors.map { $0.doubleValue }
            if let i = constituents.firstIndex(of: primary), i > 0, i - 1 < switchOvers.count {
                base = switchOvers[i - 1]
            }
        }
        let native = Double(format.videoFieldOfView)
        guard native > 0 else { return nil }
        let crop = max(1, zoom / base)
        return 2 * atan(tan(native * .pi / 360) / crop) * 180 / .pi
        #else
        // AVFoundation on the Mac does not report a format's field of view;
        // the register then carries no lens and rectangles are matched as
        // they appear on screen (the footer says so).
        return nil
        #endif
    }

    /// sessionQueue-confined. The camera and the phone as they stand at a
    /// shutter, for `capture_log.json` — see `CaptureExposureLog.Conditions`.
    /// `format` is what the run writes: "jpeg", "jpeg-flat" or "dng".
    func captureConditions(format: String, shapeSearch: String?) -> CaptureExposureLog.Conditions {
        var c = CaptureExposureLog.Conditions()
        c.stop = selectedStop?.chipLabel
        c.stopKind = selectedStop?.kind.rawValue
        c.format = format
        c.thermalState = LiveBlendController.thermalStateName()
        c.appVersion = LiveBlendController.appVersion()
        c.osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        c.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        c.stabilization = videoStabilizationStatus
        c.exposureLocked = exposureLocked
        c.shapeSearch = shapeSearch
        #if os(iOS)
        switch latestCaptureOrientation {
        case .portrait: c.orientation = "portrait"
        case .portraitUpsideDown: c.orientation = "portraitUpsideDown"
        case .landscapeLeft: c.orientation = "landscapeLeft"
        case .landscapeRight: c.orientation = "landscapeRight"
        @unknown default: break
        }
        #endif
        guard let device = videoDevice else { return c }
        var physical = device
        #if os(iOS)
        var base = 1.0
        if device.isVirtualDevice, let primary = device.activePrimaryConstituent {
            physical = primary
            let constituents = device.constituentDevices
            let switchOvers = device.virtualDeviceSwitchOverVideoZoomFactors.map { $0.doubleValue }
            if let i = constituents.firstIndex(of: primary), i > 0, i - 1 < switchOvers.count {
                base = switchOvers[i - 1]
            }
        }
        let zoom = Double(device.videoZoomFactor)
        c.zoomFactor = zoom
        c.lensCrop = max(1, zoom / base)
        c.horizontalFieldOfView = currentHorizontalFieldOfView
        if let fov = c.horizontalFieldOfView, fov > 0 {
            c.focalLength35mm = 18 / tan(fov * .pi / 360)
        }
        c.lensPosition = Double(device.lensPosition)
        c.focusPinnedByTap = isFocusPinnedByTap
        c.systemPressure = Self.systemPressureName(device.systemPressureState)
        UIDevice.current.isBatteryMonitoringEnabled = true
        let battery = UIDevice.current.batteryLevel
        if battery >= 0 { c.batteryLevel = Double(battery) }
        #endif
        c.lens = physical.localizedName
        c.lensType = physical.deviceType.rawValue
        switch device.focusMode {
        case .locked: c.focusMode = "locked"
        case .autoFocus: c.focusMode = "autoFocus"
        case .continuousAutoFocus: c.focusMode = "continuousAutoFocus"
        @unknown default: break
        }
        switch device.exposureMode {
        case .locked: c.exposureMode = "locked"
        case .autoExpose: c.exposureMode = "autoExpose"
        case .continuousAutoExposure: c.exposureMode = "continuousAutoExposure"
        case .custom: c.exposureMode = "custom"
        @unknown default: break
        }
        return c
    }

    /// Photo mode on or off — see `photoViewfinderActive`. Re-applies the
    /// format while idle so the rate takes effect at once; a run in flight
    /// keeps its rate and picks the new one up at its next format apply.
    func setPhotoViewfinder(_ active: Bool) {
        sessionQueue.async {
            guard self.photoViewfinderActive != active else { return }
            self.photoViewfinderActive = active
            guard !self.movieOutput.isRecording, self.intervalTimer == nil, !self.isLiveBlendActive,
                  self.photoAspectPreviousPreset == nil else { return }
            _ = self.applyCaptureFormat(resolution: self.selectedResolution, fps: self.selectedFrameRate)
        }
    }

    /// Photo or Interval on or off — see `stillsCaptureActive`. Stills and
    /// Video read different menus (`refreshCaptureOptions`), so the menu is
    /// rebuilt for the mode now showing and its size applied while idle — the
    /// viewfinder and the stills are on it before the shutter. Back to Video,
    /// the stored choice is asked for again: a stills substitution never
    /// overwrote it.
    func setStillsCapture(_ active: Bool) {
        sessionQueue.async {
            guard self.stillsCaptureActive != active else { return }
            self.stillsCaptureActive = active
            guard self.videoDevice != nil, !self.movieOutput.isRecording, self.intervalTimer == nil,
                  !self.isLiveBlendActive, self.photoAspectPreviousPreset == nil else { return }
            self.refreshCaptureOptions(preferredResolution: active ? nil : RecordingSettingsStore.resolution)
        }
    }

    func setPhotoAspectPreview(_ active: Bool) {
        sessionQueue.async {
            guard !self.movieOutput.isRecording, self.intervalTimer == nil, !self.isLiveBlendActive else { return }
            if active {
                self.armPhotoAspectPreview()
            } else {
                self.disarmPhotoAspectPreview()
            }
        }
    }

    /// sessionQueue-confined. DNG frames come from a physical camera (the
    /// virtual device offers no Bayer RAW — probe 2026-08-04), so arming
    /// swaps the session input to the nearest optical stop's constituent,
    /// verifies RAW honestly on that device, and only then flips to the
    /// photo configuration. Stops republish as optical-only.
    private func armPhotoAspectPreview() {
        guard photoAspectPreviousPreset == nil else { return }
        let previousPreset = session.sessionPreset
        guard let target = nearestOpticalStop(to: currentStop) else { return }
        beginLensCover()
        #if os(iOS)
        if !physicalWorldActive, let optics = opticsDevice, optics.isVirtualDevice {
            guard let device = physicalDevice(for: target),
                  let input = try? AVCaptureDeviceInput(device: device) else {
                endLensCoverAfterSettle(0)
                return
            }
            session.beginConfiguration()
            if let videoInput { session.removeInput(videoInput) }
            if session.canAddInput(input) {
                session.addInput(input)
                videoInput = input
                videoDevice = device
            }
            session.commitConfiguration()
        }
        #endif
        guard deviceSupportsBayerRAW() else {
            // Honest refusal: this camera cannot deliver DNG — undo the swap.
            restoreStandardCaptureFormat()
            deriveStops()
            publishFormat()
            endLensCoverAfterSettle()
            return
        }
        photoAspectPreviousPreset = previousPreset
        currentStop = target
        applyPhotoAspectConfiguration()
        deriveStops()
        endLensCoverAfterSettle()
    }

    /// sessionQueue-confined: restore the optics input and the pinned video
    /// configuration, republishing the full stop set.
    private func disarmPhotoAspectPreview() {
        guard let previous = photoAspectPreviousPreset else { return }
        beginLensCover()
        photoAspectPreviousPreset = nil
        session.beginConfiguration()
        session.sessionPreset = previous
        session.commitConfiguration()
        restoreStandardCaptureFormat()
        deriveStops()
        publishFormat()
        endLensCoverAfterSettle()
    }

    /// sessionQueue-confined: put the optics device back as the session's
    /// video input after DNG work ran on a physical constituent — unless
    /// Photo's M still needs the physical device, which the virtual one
    /// refuses outright; disarming DNG must not silently break a manual
    /// exposure the user is actively dialling in.
    private func restoreOpticsInputIfNeeded() {
        guard !manualExposureWantsPhysicalDevice else { return }
        guard let optics = opticsDevice, videoDevice !== optics,
              let input = try? AVCaptureDeviceInput(device: optics) else { return }
        session.beginConfiguration()
        if let videoInput { session.removeInput(videoInput) }
        if session.canAddInput(input) {
            session.addInput(input)
            videoInput = input
            videoDevice = optics
        }
        session.commitConfiguration()
    }

    /// sessionQueue-confined: leave the DNG world — optics input back, then
    /// the pinned video format re-asserted on it (adding an input re-applies
    /// the session preset, so the pin never survives a swap on its own).
    private func restoreStandardCaptureFormat() {
        restoreOpticsInputIfNeeded()
        _ = applyCaptureFormat(resolution: selectedResolution, fps: selectedFrameRate)
    }

    /// sessionQueue-confined: flips the session to the photo configuration
    /// and re-asserts any manual exposure lock (a preset change resets the
    /// device to auto, like any format switch).
    private func applyPhotoAspectConfiguration() {
        session.beginConfiguration()
        session.sessionPreset = .photo
        session.commitConfiguration()
        if let device = videoDevice, (try? device.lockForConfiguration()) != nil {
            reassertExposureLock(on: device)
            device.unlockForConfiguration()
        }
        publishFormat()
    }

    /// Stop (and resolution) changes in the DNG world re-pin the 16:9 video
    /// format as a side effect; when the photo-aspect preview is armed it
    /// must win again afterwards — or disarm honestly if the new device
    /// cannot do RAW.
    private func reassertPhotoAspectPreviewIfArmed() {
        guard photoAspectPreviousPreset != nil else { return }
        if deviceSupportsBayerRAW() {
            applyPhotoAspectConfiguration()
        } else {
            photoAspectPreviousPreset = nil
            restoreStandardCaptureFormat()
            deriveStops()
            publishFormat()
        }
    }

    /// Custom rate last folded into the rate menus, so a Settings change made
    /// while the capture screen was away is picked up on the next start().
    private var lastAppliedCustomFrameRate = RecordingSettingsStore.customFrameRate
    private var lastAppliedBurstResolutionEnabled = BurstResolutionSetting.isEnabled

    /// Settings owns Record audio and the custom frame rate; the capture
    /// screen re-checks both on every start() since they can change while it
    /// is away. Runs on the sessionQueue.
    private func reconcileSettingsDrivenState() {
        reconcileAudioInput()
        let enhanced = CaptureOpticsStore.enhancedLensesEnabled
        if enhanced != lastEnhancedLensesEnabled {
            lastEnhancedLensesEnabled = enhanced
            deriveStops()
        }
        // Both of these change what the pickers may offer, so both re-derive
        // on the way back from Settings. The burst-resolution switch matters
        // most when it is turned OFF: the burst options must drop back to the
        // base resolution before the next run, or a shoot would still be armed
        // for a format the user has just said they don't want.
        let custom = RecordingSettingsStore.customFrameRate
        let burstResolutionEnabled = BurstResolutionSetting.isEnabled
        guard custom != lastAppliedCustomFrameRate
            || burstResolutionEnabled != lastAppliedBurstResolutionEnabled else { return }
        lastAppliedCustomFrameRate = custom
        lastAppliedBurstResolutionEnabled = burstResolutionEnabled
        guard !movieOutput.isRecording, intervalTimer == nil else { return }
        refreshCaptureOptions(preferredFrameRate: selectedFrameRate)
        publishFormat()
    }

    /// Add or remove the microphone to match the Record audio setting. The
    /// permission prompt happens when the toggle is turned on in Settings;
    /// here the mic is only attached when access is already granted, so in
    /// every other case shoots stay silent and playing music uninterrupted.
    private func reconcileAudioInput() {
        guard !movieOutput.isRecording else { return }
        let wantsAudio = RecordingSettingsStore.isAudioEnabled
            && AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        if wantsAudio, audioInput == nil {
            guard let device = AVCaptureDevice.default(for: .audio),
                  let input = try? AVCaptureDeviceInput(device: device) else { return }
            session.beginConfiguration()
            if session.canAddInput(input) {
                session.addInput(input)
                audioInput = input
            }
            session.commitConfiguration()
        } else if !wantsAudio, let input = audioInput {
            session.beginConfiguration()
            session.removeInput(input)
            session.commitConfiguration()
            audioInput = nil
        }
    }

    // MARK: - Capture optics (derived lens stops)

    /// The device lens stops derive from and the standard world captures
    /// through: the virtual multi-cam when the hardware has one (system-
    /// managed constituent switching, zoom-ramp lens changes, cross-lens
    /// AE handoff), else the plain wide/default device.
    private static func captureOpticsDevice() -> AVCaptureDevice? {
        #if os(iOS)
        let preference: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInWideAngleCamera,
        ]
        return preference.lazy
            .compactMap { AVCaptureDevice.default($0, for: .video, position: .back) }
            .first
        #else
        // The Mac has a bag of unrelated cameras rather than one stack, so the
        // choice is the human's — see CameraDevices and the Camera menu.
        // Thread-safe by design: this runs on `sessionQueue`.
        return CameraDevices.resolvedDevice()
        #endif
    }

    #if os(iOS)
    /// Console-visible constituent handoffs (🎥LL): a finger-over-the-lens
    /// test reads straight from the log. Also logs the switching-policy
    /// defaults once — the prime suspect in the Photo-JPEG tele report
    /// (2026-08-04): the wide was observed serving the 5×/10× stops.
    private var constituentObservation: NSKeyValueObservation?
    /// The ramp's start and end with the factor at each — the timing that
    /// `selectStop` used to guess (2026-09-18: 0.5–0.6 s for 1×↔5× on a 16 Pro).
    private var zoomRampObservation: NSKeyValueObservation?

    private func installConstituentLogging(on device: AVCaptureDevice) {
        constituentObservation = nil
        zoomRampObservation = device.observe(\.isRampingVideoZoom, options: [.new]) { device, _ in
            LLog(String(format: "optics: ramp %@ at zoom %.2f",
                        device.isRampingVideoZoom ? "started" : "ended", device.videoZoomFactor))
        }
        guard device.isVirtualDevice else { return }
        LLog("optics: switching policy=\(device.primaryConstituentDeviceSwitchingBehavior.rawValue)"
            + " active=\(device.activePrimaryConstituentDeviceSwitchingBehavior.rawValue)"
            + " conditions=\(device.primaryConstituentDeviceRestrictedSwitchingBehaviorConditions.rawValue)")
        constituentObservation = device.observe(
            \.activePrimaryConstituent, options: [.initial, .new]
        ) { [weak self] device, _ in
            let name = device.activePrimaryConstituent?.deviceType.rawValue
                .replacingOccurrences(of: "AVCaptureDeviceTypeBuiltIn", with: "") ?? "none"
            let zoom = String(format: "%.2f", device.videoZoomFactor)
            LLog("optics: constituent → \(name) (zoom \(zoom))")
            // A hand-off during a stacked run is a framing hazard — put it in
            // the shoot's own issue trail, not just the console. (KVO arrives
            // on an arbitrary queue; sessionQueue owns the controller ref.)
            guard let self else { return }
            self.sessionQueue.async {
                self.liveBlendController?.noteExternalIssue(
                    kind: "constituentSwitch", severity: "warning",
                    detail: "\(name) at zoom \(zoom)")
            }
        }
    }

    /// The virtual device's switching behaviour before a stacked run locked
    /// it, for restore at run end. sessionQueue-confined.
    private var constituentSwitchRestore: (
        behavior: AVCaptureDevice.PrimaryConstituentDeviceSwitchingBehavior,
        conditions: AVCaptureDevice.PrimaryConstituentDeviceRestrictedSwitchingBehaviorConditions)?

    /// Pins the virtual device to its current physical constituent for the
    /// duration of a stacked run. Blend runs sit exactly on the ultra-wide↔
    /// wide switchover factor (display 1× = raw 2.0) with switching on the
    /// system default, so a silent mid-run hand-off is a standing framing
    /// hazard for a pipeline that averages frames. Ruled out as the Praha
    /// 2026-08-23 cause (the shifted frames kept the wide's aperture), but
    /// the same class of artifact. sessionQueue-confined.
    private func lockConstituentSwitchingForRun() {
        guard let device = videoDevice, device.isVirtualDevice,
              device.primaryConstituentDeviceSwitchingBehavior != .unsupported,
              constituentSwitchRestore == nil else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            constituentSwitchRestore = (
                device.primaryConstituentDeviceSwitchingBehavior,
                device.primaryConstituentDeviceRestrictedSwitchingBehaviorConditions)
            device.setPrimaryConstituentDeviceSwitchingBehavior(
                .locked, restrictedSwitchingBehaviorConditions: [])
            let active = device.activePrimaryConstituent?.deviceType.rawValue
                .replacingOccurrences(of: "AVCaptureDeviceTypeBuiltIn", with: "") ?? "none"
            LLog("optics: constituent switching locked to \(active) for the run")
        } catch {
            constituentSwitchRestore = nil
            LLog("optics: could not lock constituent switching — \(error.localizedDescription)")
        }
    }

    /// Undoes `lockConstituentSwitchingForRun`. sessionQueue-confined.
    private func restoreConstituentSwitchingAfterRun() {
        guard let restore = constituentSwitchRestore else { return }
        constituentSwitchRestore = nil
        guard let device = videoDevice, device.isVirtualDevice,
              restore.behavior != .unsupported else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            device.setPrimaryConstituentDeviceSwitchingBehavior(
                restore.behavior, restrictedSwitchingBehaviorConditions: restore.conditions)
            LLog("optics: constituent switching restored after the run")
        } catch {
            LLog("optics: could not restore constituent switching — \(error.localizedDescription)")
        }
    }
    #endif

    /// The physical wide-angle constituent of a virtual device.
    private static func physicalWide(of device: AVCaptureDevice) -> AVCaptureDevice? {
        #if os(iOS)
        return device.constituentDevices.first { $0.deviceType == .builtInWideAngleCamera }
            ?? device.constituentDevices.first
        #else
        return device
        #endif
    }

    /// True while the session runs on a physical constituent for DNG work
    /// rather than the optics device. sessionQueue-confined.
    private var physicalWorldActive: Bool {
        guard let optics = opticsDevice else { return false }
        return videoDevice !== optics
    }

    /// True while DNG work owns the session configuration (armed framing
    /// preview or a running DNG blend) — the state that restricts stops to
    /// optical. On single-camera hardware the input never swaps, so this is
    /// deliberately preset-based, not input-based. sessionQueue-confined.
    private var dngWorldActive: Bool {
        #if os(iOS)
        return photoAspectPreviousPreset != nil || dngRunPreviousPreset != nil
        #else
        return false
        #endif
    }

    /// Derive the stop list from the optics device and publish the filtered
    /// set: Settings can hide the enhanced (non-optical) stops, and DNG
    /// work offers optical stops only — a zoom crop never applies to a
    /// Bayer mosaic, so a computational chip would promise framing the file
    /// won't have. sessionQueue-confined.
    private func deriveStops() {
        guard let optics = opticsDevice else {
            fullStops = []
            currentStop = nil
            DispatchQueue.main.async {
                self.availableStops = []
                self.selectedStop = nil
            }
            publishManualExposureSupport()
            return
        }
        #if os(iOS)
        let constituents = optics.isVirtualDevice
            ? optics.constituentDevices
                .sorted { $0.activeFormat.videoFieldOfView > $1.activeFormat.videoFieldOfView }
                .map { $0.deviceType.rawValue }
            : [optics.deviceType.rawValue]
        var cropFactors = Set<Double>()
        for format in optics.formats {
            format.secondaryNativeResolutionZoomFactors.forEach { cropFactors.insert(Double($0)) }
        }
        fullStops = CaptureOpticsDerivation.derive(.init(
            constituents: constituents,
            switchOverFactors: optics.virtualDeviceSwitchOverVideoZoomFactors.map(\.doubleValue),
            sensorCropFactors: cropFactors.sorted(),
            maxZoomFactor: Double(optics.activeFormat.videoMaxZoomFactor)))
        #else
        // The Mac's webcam is one lens; digital zoom support is spotty and
        // the chips hide for a single stop anyway.
        fullStops = [DerivedOpticsStop(
            displayFactor: 1, rawFactor: 1, kind: .optical,
            expectedBacking: optics.deviceType.rawValue)]
        #endif

        var stops = fullStops
        // Manual exposure joins DNG here for the same reason: once a
        // physical device is in the session, `selectPhysicalStop` refuses
        // any non-optical stop outright (a digital crop lives on
        // `videoZoomFactor` within one physical device, not on switching
        // devices), so the picker must not offer one it would silently
        // refuse while M has the physical device pinned.
        if !CaptureOpticsStore.enhancedLensesEnabled || dngWorldActive || manualExposureWantsPhysicalDevice {
            stops = stops.filter { $0.kind == .optical }
        }
        let target = preferredStopFactor ?? currentStop?.displayFactor ?? 1.0
        preferredStopFactor = nil
        let selected = stops.min {
            abs(log($0.displayFactor) - log(target)) < abs(log($1.displayFactor) - log(target))
        }
        currentStop = selected
        DispatchQueue.main.async {
            self.availableStops = stops
            self.selectedStop = selected
        }
        if let selected, !physicalWorldActive {
            applyZoom(selected, animated: false)
        }
        publishManualExposureSupport()
    }

    /// The physical constituent backing a stop — the DNG world's discrete-
    /// device sessions capture through this.
    private func physicalDevice(for stop: DerivedOpticsStop) -> AVCaptureDevice? {
        guard let optics = opticsDevice else { return nil }
        #if os(iOS)
        guard optics.isVirtualDevice else { return optics }
        let sorted = optics.constituentDevices
            .sorted { $0.activeFormat.videoFieldOfView > $1.activeFormat.videoFieldOfView }
        var index = 0
        for (i, factor) in optics.virtualDeviceSwitchOverVideoZoomFactors.enumerated()
        where stop.rawFactor >= factor.doubleValue {
            index = i + 1
        }
        return sorted[safe: index] ?? optics.constituentDevices.first
        #else
        return optics
        #endif
    }

    /// The optical stop nearest (in log space) to `stop` — what a
    /// computational selection collapses to when DNG work needs a physical
    /// lens. sessionQueue-confined.
    private func nearestOpticalStop(to stop: DerivedOpticsStop?) -> DerivedOpticsStop? {
        let optical = fullStops.filter { $0.kind == .optical }
        guard let stop else { return optical.first { $0.displayFactor == 1 } ?? optical.first }
        return optical.min {
            abs(log($0.displayFactor) - log(stop.displayFactor))
                < abs(log($1.displayFactor) - log(stop.displayFactor))
        }
    }

    /// Select a lens stop. Standard world: a zoom ramp on the one optics
    /// input — no session transaction, continuous imagery, exposure carried
    /// across the switchover by the system. DNG world: a discrete input swap
    /// to the stop's physical camera (Bayer RAW requires it).
    func selectStop(_ stop: DerivedOpticsStop) {
        sessionQueue.async {
            guard !self.captureIsRunning else { return }
            #if os(iOS)
            // A Shape guide run reads the subject's size as distance, so its
            // zoom is locked from the first frame to the last — here, at the
            // one door every zoom change comes through (the pinch, the lens
            // chips, the Watch and the Mac remote), not only on the screen.
            if self.guideRunActive {
                LLog("optics: zoom change refused — a Shape guide run holds its zoom")
                return
            }
            #endif
            RecordingSettingsStore.save(stopFactor: stop.displayFactor)
            if self.physicalWorldActive {
                self.selectPhysicalStop(stop)
                self.releaseFocusForLensChange()
            } else {
                self.applyZoom(stop, animated: true)
                // The burst menu is read from the lens this stop would pin to,
                // so changing stops can change the answer (4K120 exists on the
                // wide and not on the tele). Deferred past the ramp — the
                // whole ramp, not a guessed 0.35 s: `refreshCaptureOptions`
                // re-applies the format and re-asserts the zoom, and doing
                // that under a ramp still in flight cut every lens change
                // short and left the device's zoom record stale (2026-09-18,
                // see `reassertStopZoom`).
                self.stopSelectionGeneration += 1
                self.afterZoomRamp(generation: self.stopSelectionGeneration) {
                    guard !self.captureIsRunning, self.activeSequence == nil else { return }
                    self.refreshCaptureOptions()
                    // A new lens is a new shot: hand focus back for it rather
                    // than carry the last one's plane across a re-crop, or a
                    // hand-over to a constituent the tapped point was never set
                    // on. Runs after `refreshCaptureOptions`, whose format write
                    // re-asserts any standing hold.
                    self.releaseFocusForLensChange()
                }
            }
        }
    }

    /// The zoom factor `device` must reach to frame the selected stop: the
    /// pin's own factor while a run holds it, the stop's crop of its own lens
    /// (the lens a still run pins), or the stop's factor on the combined
    /// camera. nil when the device does not serve the stop, and on the Mac.
    private func stopZoomNeeded(on device: AVCaptureDevice) -> CGFloat? {
        #if os(iOS)
        if let pin = sequenceLensPin, pin.device === device { return pin.zoomFactor }
        guard let stop = currentStop else { return nil }
        if device === opticsDevice { return CGFloat(stop.rawFactor) }
        if let lens = physicalLens(for: stop), lens.device === device { return lens.zoomFactor }
        #endif
        return nil
    }

    #if os(iOS)
    /// The physical constituent `stop` natively sits on, paired with the zoom
    /// factor that reproduces the stop's framing there.
    ///
    /// Every stop is a crop of some optical stop: 5× is the tele at 1.0, the
    /// 2× sensor crop is the wide at 2.0 (which is where the quad-Bayer
    /// readout lives on the wide too), a digital 10× is the tele at 2.0. So
    /// the answer is the nearest optical stop at or below this one, and the
    /// ratio between them.
    private func physicalLens(
        for stop: DerivedOpticsStop
    ) -> (device: AVCaptureDevice, zoomFactor: CGFloat)? {
        guard let optics = opticsDevice, optics.isVirtualDevice else { return nil }
        let optical = fullStops
            .filter { $0.kind == .optical }
            .sorted { $0.displayFactor < $1.displayFactor }
        // 5% of slack, matching the derivation's own duplicate tolerance, so a
        // stop that IS an optical stop can't fall to the one below it.
        guard let native = optical.last(where: { $0.displayFactor <= stop.displayFactor * 1.05 })
                ?? optical.first,
              native.displayFactor > 0,
              let device = optics.constituentDevices
                .first(where: { $0.deviceType.rawValue == native.expectedBacking })
        else { return nil }
        return (device, CGFloat(max(stop.displayFactor / native.displayFactor, 1)))
    }

    /// The stop's own physical lens, when it can shoot a size the combined
    /// camera (`device`) cannot — the case the run's pin exists for. nil
    /// everywhere else: a physical session, single-camera hardware, a size no
    /// lens at this stop has. Derived from the live formats, never a model.
    private func runLensOwning(
        resolution: CaptureResolution, fps: Int, stills: Bool, notOn device: AVCaptureDevice
    ) -> AVCaptureDevice? {
        guard let optics = opticsDevice, optics.isVirtualDevice, device === optics,
              let stop = currentStop, let lens = physicalLens(for: stop),
              captureFormatMatch(for: lens.device, resolution: resolution, fps: fps, stills: stills) != nil
        else { return nil }
        return lens.device
    }

    /// sessionQueue-confined. Decides the run's lens once, before the first
    /// segment, and puts the session on it for the whole shoot.
    ///
    /// Segments re-set `activeFormat` between them, and on a virtual device
    /// that resets `videoZoomFactor` to 1 — the widest constituent. Getting
    /// back to the stop is a constituent hand-off, and `startNextSegment`
    /// starts the movie output straight into it. When the hand-off loses that
    /// race the whole segment records as a digital crop of the wrong lens:
    /// the 2026-08-06 report is one 5× take that shot segment 000 on the
    /// tele, 001 as a 5× crop of the wide (the physical-only burst rate), and
    /// 002 as a ~9× crop of the ultra-wide for its full 39 s — three lenses,
    /// two visible reframes, and a collapse in detail.
    ///
    /// Pinning the stop's own physical constituent removes the race and the
    /// stand-in swap together: no segment boundary can change the optical
    /// axis, because there is only ever one lens in the session. The stop is
    /// served as a crop of that lens, which is what it already was.
    ///
    /// Declines — loudly — when the lens can't shoot every *format* the run
    /// needs. A run that would have to drop the burst rate or the resolution is
    /// worse than one that keeps the old behaviour.
    ///
    /// `configurations` is one entry per format the run will switch between:
    /// the base pair, plus the burst pair when they differ. Checking both here
    /// is what makes "resolve it before recording starts" true — the
    /// alternative is discovering it at the moment the burst fires, with a
    /// segment already open.
    ///
    /// `stills`: the run shoots stills (Photo, Interval, a blend), so the
    /// lens is asked by the stills rules — video stabilization and the exact
    /// rate never veto it (see `captureFormatMatch(stills:)`).
    private func pinLensForSequence(
        configurations: [(resolution: CaptureResolution, fps: Int)], stills: Bool = false
    ) {
        // DNG owns the input while it is armed or running; the pin never
        // takes it from another world.
        guard sequenceLensPin == nil,
              !dngWorldActive,
              !physicalWorldActive,
              let stop = currentStop,
              let lens = physicalLens(for: stop)
        else { return }
        guard lens.device !== videoDevice else {
            sequenceLensPin = lens
            LLog("optics: run already on \(lens.device.localizedName) — pinned there")
            return
        }

        let name = lens.device.localizedName
        for configuration in configurations
        where captureFormatMatch(
            for: lens.device,
            resolution: configuration.resolution,
            fps: configuration.fps,
            stills: stills) == nil {
            LLog("optics: \(name) cannot shoot"
                 + " \(configuration.resolution.label)@\(configuration.fps)"
                 + (stills ? " — the run stays on the optics device, its lens locked for the run"
                           : " — run stays on the optics device, lens may change mid-shoot"))
            return
        }
        guard let input = try? AVCaptureDeviceInput(device: lens.device) else {
            LLog("optics: could not open \(name) for the run — it stays on the optics device")
            return
        }

        // Where the lens is right now, before the swap takes the device that
        // knows it out of the session. The constituent arriving in its place is
        // the same glass — it is the one already driving this preview — but it
        // arrives in continuous auto-focus and hunts as it joins.
        let focusBeforeSwap = captureFocusState()
        let pinSignpost = LLPerf.begin("lens pin")
        defer { LLPerf.end("lens pin", pinSignpost) }
        session.beginConfiguration()
        let previousInput = videoInput
        if let previousInput { session.removeInput(previousInput) }
        if session.canAddInput(input) {
            session.addInput(input)
            videoInput = input
            videoDevice = lens.device
            sequenceLensPin = lens
        } else if let previousInput {
            session.addInput(previousInput)
        }
        session.commitConfiguration()

        guard sequenceLensPin != nil else { return }
        // Immediately after the commit and before anything can be recorded: put
        // the lens back on the plane the shot was framed on, so the swap is
        // invisible. Declines by itself if the new device is not the constituent
        // that measured the position.
        restoreFocusState(focusBeforeSwap, reason: "lens pin")
        let formats = configurations
            .map { "\($0.resolution.label)@\($0.fps)" }
            .joined(separator: ", ")
        LLog("optics: run pinned to \(name) at zoom "
             + "\(String(format: "%.2f", lens.zoomFactor)) for \(formats)")
    }

    /// sessionQueue-confined. Hands the optics device back once the run that
    /// pinned a lens is over, and re-pins the resting format on it.
    private func releaseSequenceLensPin() {
        guard sequenceLensPin != nil else { return }
        sequenceLensPin = nil
        let releaseSignpost = LLPerf.begin("lens pin release")
        defer { LLPerf.end("lens pin release", releaseSignpost) }
        restoreOpticsInputIfNeeded()
        _ = applyCaptureFormat(resolution: selectedResolution, fps: selectedFrameRate)
        LLog("optics: run lens pin released")
    }

    /// sessionQueue-confined. Whether a Photo run can shoot from the combined
    /// camera it is previewing on: the session is on the optics device, that
    /// device lists the chosen size for stills at the stop's zoom (the stills
    /// rules of `captureFormatMatch(stills:)`), and no other world — DNG, a
    /// manual exposure — holds a physical lens. Otherwise the run pins the
    /// stop's own lens as every other stills run does.
    private func photoRunStaysOnOptics(resolution: CaptureResolution) -> Bool {
        guard let device = videoDevice, let optics = opticsDevice, device === optics, optics.isVirtualDevice,
              !dngWorldActive, !physicalWorldActive else { return false }
        return captureFormatMatch(for: device, resolution: resolution, fps: selectedFrameRate, stills: true) != nil
    }

    /// sessionQueue-confined. Bounded wait for a virtual device to finish
    /// handing the framing to the constituent the stop belongs on.
    ///
    /// Only reachable when a run declined to pin a lens (single-camera
    /// hardware, or a lens that can't shoot the run's rates). There the
    /// hand-off race is still live, so a segment waits for it rather than
    /// recording minutes of upscaled ultra-wide. Half a second is longer than
    /// any hand-off observed and short against a segment; past it the segment
    /// starts anyway and says what it started on.
    private func awaitConstituentSettle() {
        guard sequenceLensPin == nil,
              let device = videoDevice, device.isVirtualDevice,
              let stop = currentStop,
              let expected = physicalDevice(for: stop),
              device.activePrimaryConstituent !== expected
        else { return }
        let deadline = Date().addingTimeInterval(0.5)
        while device.activePrimaryConstituent !== expected, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        let landed = device.activePrimaryConstituent
        if landed !== expected {
            LLog("optics: segment starts on \(landed?.deviceType.rawValue ?? "none"),"
                 + " not \(expected.deviceType.rawValue) — hand-off did not settle")
        }
    }
    #endif

    /// sessionQueue-confined. Rate 8 (powers of two per second) is the
    /// nominal speed; the device smooths it with its own acceleration limit,
    /// so on an iPhone 16 Pro the 1×↔5× walk takes 0.5–0.6 s end to end
    /// (the ramp KVO's own stamps, 2026-09-18 — not the 0.29 s the
    /// arithmetic promises). Whatever runs next must let it finish: an
    /// assignment to `videoZoomFactor` under a ramp is what left the device's
    /// zoom record out of step with the picture (see `reassertStopZoom`).
    private func applyZoom(_ stop: DerivedOpticsStop, animated: Bool) {
        guard let device = videoDevice else { return }
        #if os(iOS)
        let raw = min(CGFloat(stop.rawFactor), device.activeFormat.videoMaxZoomFactor)
        do {
            try device.lockForConfiguration()
            if (animated && session.isRunning) || device.isRampingVideoZoom {
                // A ramp already in flight is retargeted, never overwritten.
                device.ramp(toVideoZoomFactor: raw, withRate: 8)
            } else {
                device.videoZoomFactor = raw
            }
            device.unlockForConfiguration()
        } catch {
            LLog("optics: zoom to \(stop.chipLabel) failed: \(error.localizedDescription)")
            return
        }
        #endif
        currentStop = stop
        DispatchQueue.main.async {
            if self.selectedStop != stop { self.selectedStop = stop }
        }
    }

    /// sessionQueue-confined. Puts `videoZoomFactor` back on the selected
    /// stop — the run's lens pin when one holds, else `currentStop` in the
    /// optics device's own factor space — after anything that can have
    /// disturbed it: an `activeFormat` write, a device-input swap, and a
    /// session transaction that adds or removes a preview tap. Never writes
    /// `activeFormat`. Returns the factor written, nil when it declined.
    ///
    /// Declines while a ramp is in flight unless the caller has just written
    /// the format. The ramp is already heading for `currentStop`, and an
    /// assignment under it "cancels the ramp and snaps" — which on an iPhone
    /// 16 Pro left the device's zoom record at the ramp's value (raw 5.0 of
    /// a 10→2 walk) while the picture showed 1×; the next
    /// `commitConfiguration` (the Find Shapes tap joining or leaving the
    /// session) re-sent that record and the viewfinder punched in 2.5×
    /// (2026-09-18, measured from a screen recording with
    /// tools/zoom_curve.py). A format write kills the ramp itself, so there
    /// the assignment is mandatory — it is what brings a viewfinder back
    /// from a ramp run at 0.5× (2026-08-11).
    @discardableResult
    private func reassertStopZoom(
        on device: AVCaptureDevice, deviceIsLocked: Bool, formatChanged: Bool, reason: String
    ) -> CGFloat? {
        #if os(iOS)
        let ceiling = device.activeFormat.videoMaxZoomFactor
        let target: CGFloat
        if let pin = sequenceLensPin, device === pin.device {
            // Pinned run: the stop is a crop of this one lens, and the
            // factor was worked out in that lens's own space at pin time.
            target = min(pin.zoomFactor, ceiling)
        } else if !physicalWorldActive, let stop = currentStop {
            target = min(CGFloat(stop.rawFactor), ceiling)
        } else {
            return nil
        }
        let before = device.videoZoomFactor
        if !formatChanged, device.isRampingVideoZoom {
            LLog(String(format: "optics: zoom re-assert (%@) deferred — ramp in flight at %.2f, target %.2f",
                        reason, before, target))
            return nil
        }
        if deviceIsLocked {
            device.videoZoomFactor = target
        } else {
            do {
                try device.lockForConfiguration()
                device.videoZoomFactor = target
                device.unlockForConfiguration()
            } catch {
                LLog("optics: zoom re-assert (\(reason)) could not lock — \(error.localizedDescription)")
                return nil
            }
        }
        LLog(String(format: "optics: zoom re-assert (%@) %.2f → %.2f · %@",
                    reason, before, device.videoZoomFactor, opticsStateLine(device)))
        return target
        #else
        return nil
        #endif
    }

    #if os(iOS)
    /// One line of the optics device's state for the console — what the
    /// zoom re-assert and the tap transactions log around themselves.
    private func opticsStateLine(_ device: AVCaptureDevice) -> String {
        let dims = device.activeFormat.formatDescription.dimensions
        let stabilization = movieOutput.connection(with: .video)?.activeVideoStabilizationMode.rawValue ?? -1
        return String(format: "zoom %.2f · ramping %@ · fmt %d×%d · stab %d",
                      device.videoZoomFactor, device.isRampingVideoZoom ? "yes" : "no",
                      Int(dims.width), Int(dims.height), stabilization)
    }
    #endif

    // MARK: - DNG-world lens transitions

    /// Cover token: every covered transition bumps the generation so an
    /// overlapping switch keeps the dip up until the last one settles.
    /// sessionQueue-confined.
    private var lensCoverGeneration = 0

    /// Stop-selection token: a chip tapped while an earlier tap's ramp is
    /// still settling replaces that tap's deferred refresh with its own.
    /// sessionQueue-confined.
    private var stopSelectionGeneration = 0

    /// Runs `body` on the session queue once the optics device's zoom ramp
    /// has finished — no sooner than `floor` (the 0.35 s the refresh always
    /// waited, kept so a device that never reports a ramp behaves exactly as
    /// before), polled every 50 ms while `isRampingVideoZoom` holds, and by
    /// `deadline` at the latest. Dropped if a newer stop selection has
    /// bumped the generation. sessionQueue-confined.
    private func afterZoomRamp(
        generation: Int, floor: TimeInterval = 0.35, deadline: TimeInterval = 1.5,
        _ body: @escaping () -> Void
    ) {
        let started = Date()
        func poll(after delay: TimeInterval) {
            sessionQueue.asyncAfter(deadline: .now() + delay) {
                guard generation == self.stopSelectionGeneration else { return }
                #if os(iOS)
                if let device = self.videoDevice, device.isRampingVideoZoom {
                    if Date().timeIntervalSince(started) < deadline {
                        poll(after: 0.05)
                        return
                    }
                    LLog(String(format: "optics: ramp still in flight after %.1f s — refreshing anyway", deadline))
                }
                #endif
                body()
            }
        }
        poll(after: floor)
    }

    private func beginLensCover() {
        lensCoverGeneration += 1
        DispatchQueue.main.async {
            if !self.isSwitchingLens { self.isSwitchingLens = true }
        }
    }

    /// Drop the cover once the new device has had a beat to deliver and
    /// meter — the dip hides the reconnection AND the first dark frames of
    /// the fresh AE.
    private func endLensCoverAfterSettle(_ delay: TimeInterval = 0.35) {
        let generation = lensCoverGeneration
        sessionQueue.asyncAfter(deadline: .now() + delay) {
            guard generation == self.lensCoverGeneration else { return }
            DispatchQueue.main.async { self.isSwitchingLens = false }
        }
    }

    /// sessionQueue-confined DNG-world stop change: ONE session transaction
    /// swapping the input to the stop's physical camera, under the dip. In
    /// the armed world the session already runs (and stays in) the photo
    /// configuration — no video-format pin, no preset flip; the old
    /// three-transaction sequence was the "horrible" DNG switch.
    private func selectPhysicalStop(_ stop: DerivedOpticsStop) {
        guard stop.kind == .optical,
              let device = physicalDevice(for: stop) else { return }
        guard device !== videoDevice else {
            // Already on this camera — just confirm the selection.
            currentStop = stop
            DispatchQueue.main.async {
                if self.selectedStop != stop { self.selectedStop = stop }
            }
            return
        }
        guard let input = try? AVCaptureDeviceInput(device: device) else { return }
        beginLensCover()
        session.beginConfiguration()
        if let videoInput { session.removeInput(videoInput) }
        if session.canAddInput(input) {
            session.addInput(input)
            videoInput = input
            videoDevice = device
        }
        session.commitConfiguration()
        currentStop = stop
        DispatchQueue.main.async {
            if self.selectedStop != stop { self.selectedStop = stop }
        }
        if photoAspectPreviousPreset != nil {
            // Armed world: verify RAW on the new constituent (cached after
            // the first visit), re-assert any exposure lock, republish. A
            // constituent that can't deliver DNG disarms honestly.
            if deviceSupportsBayerRAW() {
                if (try? device.lockForConfiguration()) != nil {
                    reassertExposureLock(on: device)
                    device.unlockForConfiguration()
                }
                publishLiveBlendDNGSupport()
                publishFormat()
            } else {
                photoAspectPreviousPreset = nil
                restoreStandardCaptureFormat()
                deriveStops()
                publishFormat()
            }
        } else {
            // DNG run without armed framing (edge): the old full path.
            refreshCaptureOptions()
            applyVideoStabilization()
            publishFormat()
            reassertPhotoAspectPreviewIfArmed()
        }
        endLensCoverAfterSettle()
    }

    func selectResolution(_ resolution: CaptureResolution) {
        sessionQueue.async {
            guard !self.movieOutput.isRecording, self.intervalTimer == nil, !self.isLiveBlendActive else { return }
            self.refreshCaptureOptions(preferredResolution: resolution)
            self.publishFormat()
            self.reassertPhotoAspectPreviewIfArmed()
        }
    }

    #if os(macOS)
    private var cameraSelectionObserver: NSObjectProtocol?

    /// Follow the Camera menu. Also fires when the roster itself changes, which
    /// is what recovers the session when the camera being used is unplugged:
    /// `resolvedDevice()` then falls back and the session moves rather than
    /// freezing on a dead input.
    private func installCameraSelectionObserver() {
        guard cameraSelectionObserver == nil else { return }
        cameraSelectionObserver = NotificationCenter.default.addObserver(
            forName: CameraDevices.selectionDidChange, object: nil, queue: nil
        ) { [weak self] _ in
            self?.syncSelectedCaptureDevice()
        }
    }

    /// Point the running session at whichever camera the Camera menu (or the
    /// format sheet's picker) now names.
    ///
    /// Everything downstream has to be rebuilt, not just the input: a webcam
    /// and an iPhone over Continuity share no resolutions, no frame rates and
    /// no RAW answer. Re-probing the capability matrix here is the whole point
    /// of the exercise — the format sheet must describe *this* camera.
    func syncSelectedCaptureDevice() {
        sessionQueue.async {
            guard self.isConfigured else { return }
            // Mid-capture the camera is locked (the menu greys out to match),
            // and every reconfiguration below is refused anyway.
            guard !self.movieOutput.isRecording, self.intervalTimer == nil,
                  !self.isLiveBlendActive else { return }
            guard let device = Self.captureOpticsDevice() else { return }
            guard device.uniqueID != self.videoDevice?.uniqueID else { return }
            guard let input = try? AVCaptureDeviceInput(device: device) else {
                LLog("camera: \(device.localizedName) refused an input — staying put")
                return
            }

            self.session.beginConfiguration()
            let previousInput = self.videoInput
            if let previousInput { self.session.removeInput(previousInput) }
            if self.session.canAddInput(input) {
                self.session.addInput(input)
                self.videoInput = input
                self.videoDevice = device
                self.opticsDevice = device
            } else if let previousInput {
                // Nothing has changed if this fails, so the session keeps
                // running on the camera it already had rather than going dark.
                self.session.addInput(previousInput)
                self.session.commitConfiguration()
                LLog("camera: session refused \(device.localizedName) — kept "
                     + "\(self.videoDevice?.localizedName ?? "none")")
                return
            }
            self.session.commitConfiguration()

            // The cached matrix is per-camera (see DeviceCapabilityMatrix's
            // device key), so this reads the new camera's own formats rather
            // than the previous one's.
            self.capabilityMatrix = DeviceCapabilityMatrix.loadOrProbe(devices: self.allCaptureDevices())
            self.deriveStops()
            self.refreshCaptureOptions()
            self.applyVideoStabilization()
            self.publishFormat()
            self.publishLiveBlendDNGSupport()
            LLog("camera: now on \(device.localizedName)"
                 + " (\(CameraDevices.connectionLabel(for: device)))")
        }
    }
    #endif

    func setVideoStabilizationEnabled(_ isEnabled: Bool) {
        DispatchQueue.main.async {
            self.isVideoStabilizationEnabled = isEnabled
        }
        sessionQueue.async {
            guard !self.movieOutput.isRecording, self.intervalTimer == nil, !self.isLiveBlendActive else { return }
            self.videoStabilizationRequested = isEnabled
            RecordingSettingsStore.save(stabilization: isEnabled)
            self.refreshCaptureOptions()
            self.applyVideoStabilization()
            self.publishFormat()
        }
    }

    func selectFrameRate(_ fps: Int) {
        sessionQueue.async {
            guard !self.movieOutput.isRecording, self.intervalTimer == nil, !self.isLiveBlendActive else { return }
            self.refreshCaptureOptions(preferredFrameRate: fps)
            self.publishFormat()
        }
    }

    /// The device a run started right now would actually shoot on — which is
    /// what the burst menu has to describe.
    ///
    /// `pinLensForSequence` puts every standard-world run on the stop's own
    /// physical constituent, so the rates that matter are that lens's, not the
    /// virtual device's. Apple publishes no 4K120 format on
    /// `builtInTripleCamera` at all, so reading the burst list off the optics
    /// device hid the wide's 4K120 from the picker on every iPhone that has it.
    /// The DNG and physical worlds own the input themselves (and the pin
    /// declines there), so they keep reading whatever is genuinely in the
    /// session.
    private func effectiveRecordingDevice(for stop: DerivedOpticsStop?) -> AVCaptureDevice? {
        #if os(iOS)
        if let optics = opticsDevice, optics.isVirtualDevice,
           !dngWorldActive, !physicalWorldActive,
           let stop, let lens = physicalLens(for: stop) {
            return lens.device
        }
        #endif
        return videoDevice
    }

    private func refreshCaptureOptions(
        preferredResolution: CaptureResolution? = nil,
        preferredFrameRate: Int? = nil
    ) {
        guard let device = videoDevice else { return }
        // The resolution and base-rate menus describe the lens the run would
        // actually pin to — `effectiveRecordingDevice`, the same answer the
        // burst menu below is built from. Reading them off the optics device
        // instead is what hid every rate above 60 fps from this app between
        // 63c1c23 (2026-08-10) and 2026-08-22: AVFoundation publishes no
        // format faster than 60 on `builtInTripleCamera` at all, so a phone
        // whose wide shoots 1080p240 and 4K120 offered neither. Probed on
        // iPhone17,1 / iOS 26.6, every physical lens reaches 1080p240 and only
        // the wide reaches 4K above 60 — so the pinned lens is both the honest
        // list and the full one, at every stop.
        //
        // A pinned run reads the pin's own lens (it IS the recording device),
        // which widens the menus rather than narrowing them.
        let listDevice = effectiveRecordingDevice(for: currentStop) ?? device
        // Stills menus describe the lens every stills run shoots on — the
        // stop's own physical lens (`startInterval` and the blend runs pin it)
        // — exactly as the video menus do: a lens's capabilities are offered
        // on that lens and on no other (Steven, 2026-09-27). Asked by the
        // stills rules (no video-stabilization demand, no ProRes). Photo once
        // shot a lens-only 4224×3024 through the combined camera, which has
        // no such format, and came out 1920×1080 for a week; runs now pin.
        let stills = photoViewfinderActive || stillsCaptureActive
        let supportedRates = stills
            ? stillsFrameRatesByResolution(for: listDevice)
            : supportedFrameRatesByResolution(for: listDevice)
        guard !supportedRates.isEmpty else {
            DispatchQueue.main.async {
                self.availableResolutions = []
                self.availableFrameRates = []
                self.availableBurstOptions = []
                self.availableBurstFrameRates = []
            }
            return
        }

        let resolutions = supportedRates.keys.sorted {
            if $0.pixelCount == $1.pixelCount {
                return $0.width > $1.width
            }
            return $0.pixelCount > $1.pixelCount
        }
        // Stills start from the stored choice: a size one lens has and the
        // next does not is substituted on that lens only (never saved over,
        // below), so coming back to the first lens brings the choice back.
        let desiredResolution = preferredResolution
            ?? (stills ? RecordingSettingsStore.resolution ?? selectedResolution : selectedResolution)
        // A stills choice the camera cannot deliver falls to the nearest
        // smaller size of its own shape (4224×3024 → 4032×3024) — never to
        // the 1080p default below, which is exactly how the 18 Pro's week went.
        let stillsSubstitute = stills
            ? StillsSizing.substitute(for: Self.stillsSize(desiredResolution),
                                      among: resolutions.map(Self.stillsSize))
                .flatMap { size in resolutions.first { Self.stillsSize($0) == size } }
            : nil
        let resolution = resolutions.first { $0 == desiredResolution }
            // The stills list carries no ProRes: Video's ProRes choice of a
            // size is the same size here.
            ?? (stills ? resolutions.first {
                $0.width == desiredResolution.width && $0.height == desiredResolution.height
            } : nil)
            ?? stillsSubstitute
            ?? resolutions.first { $0.width == 1920 && $0.height == 1080 }
            ?? resolutions[0]
        // A substitution is what the camera can do, not what was chosen: it
        // is shown and shot, never saved over the stored choice, which both
        // modes share and ask for again (`setStillsCapture`). That holds for
        // Video too: once a stored size leaves Video's menu (a sensor-data
        // format, a refusal `FormatOutputLedger` learned), Video falls to
        // 1080p here, and saving that would put Photo on 1080p — the 18 Pro's
        // week, by another road.
        // Judged against the stored choice itself, not the size in effect:
        // from the second refresh on, `selectedResolution` already holds the
        // substitute, and saving then is how a test session overwrote a
        // stored 4224×3024 (2026-09-27). Only an ask for a different size (a
        // pick from the menu) saves.
        let stillsSubstituted = stills
            && (resolution.width != desiredResolution.width || resolution.height != desiredResolution.height)
        let stored = RecordingSettingsStore.resolution
        let asksForANewSize = preferredResolution.map { ask in stored.map { $0 != ask } ?? true } ?? false
        let keepsStoredChoice = !asksForANewSize
            && (stored.map {
                $0.width != resolution.width || $0.height != resolution.height
                    || (!stills && $0.isProRes != resolution.isProRes)
            } ?? false)
        if stills { stillsResolutionInEffect = resolution }
        if stillsSubstituted {
            LLog("stills: \(desiredResolution.width)×\(desiredResolution.height) is not a size \(listDevice.localizedName)"
                 + " can deliver — the menu offers \(resolution.width)×\(resolution.height) in its place")
        }
        let rateSet = supportedRates[resolution] ?? [30]
        let frameRates = Array(rateSet).sorted()
        // The base rate is remembered PER LENS, keyed on the lens a run would
        // actually shoot on — the same `listDevice` the menus above describe.
        // An explicit ask (a menu pick, a Watch or remote command) still wins:
        // the store is what to fall back to, not an override.
        let lensScope = RecordingSettingsStore.lensScope(
            deviceKey: DeviceCapabilityMatrix.deviceKey(for: listDevice),
            stop: currentStop)
        let desiredFrameRate = preferredFrameRate
            ?? RecordingSettingsStore.frameRate(forLens: lensScope)
            ?? selectedFrameRate
        let frameRate = frameRates.contains(desiredFrameRate)
            ? desiredFrameRate
            : nearestFrameRate(to: desiredFrameRate, in: frameRates)
        // Did the hardware take the ask as given, or did the clamp lower it?
        // Only an honoured rate is a preference worth storing. A clamped one is
        // this lens's ceiling talking, and writing it back is what let a 60 fps
        // telephoto reach across and overwrite the wide's 120 — the stored 120
        // now survives the visit and comes back when the wide does.
        let frameRateWasHonoured = frameRate == desiredFrameRate
        // The burst menu is the matrix's answer, not "everything faster":
        // a faster format on a different optic (or codec) would reframe the
        // clip at the segment boundary. Asked of `listDevice` — the same lens
        // the base menus above describe, so a run can never be offered a base
        // pair and a burst pair that live on two different cameras.
        let burstOptions = self.burstOptions(
            for: listDevice,
            resolution: resolution,
            baseFrameRate: frameRate,
            allRates: rateSet)
        // Hold the whole pair where it is still offered, so changing the base
        // rate doesn't silently drop a chosen 4K burst back to the base
        // resolution. Falling back rate-first (any resolution at the wanted
        // rate) before giving up keeps the burst as close to the ask as the
        // hardware allows.
        let burst = burstOptions.first { $0 == selectedBurstOption }
            ?? burstOptions.first { $0.fps == selectedRampFrameRate }
            ?? burstOptions.first
        let rampFrameRate = burst?.fps ?? selectedRampFrameRate
        let burstResolution = burst.map {
            CaptureResolution(
                width: $0.pixelWidth, height: $0.pixelHeight, isProRes: resolution.isProRes)
        } ?? resolution

        _ = applyCaptureFormat(resolution: resolution, fps: frameRate)
        RecordingSettingsStore.save(
            resolution: keepsStoredChoice ? nil : resolution,
            frameRate: frameRateWasHonoured ? frameRate : nil,
            rampFrameRate: keepsStoredChoice ? nil : rampFrameRate,
            rampResolution: keepsStoredChoice ? nil : burstResolution
        )
        if frameRateWasHonoured {
            RecordingSettingsStore.save(frameRate: frameRate, forLens: lensScope)
        }
        // Can THIS selection shoot Apple Log? The matrix's Log-required pass
        // answers per resolution + rate, which is the honest footer: a
        // Log-capable phone still has no Log at, say, 4032×3024 — and there
        // Capture Flat falls back to the save-time grade instead.
        #if os(iOS)
        let logAvailable = capabilityMatrix.map { matrix in
            matrix.supportedFrameRatesByResolution(
                forDeviceKey: DeviceCapabilityMatrix.deviceKey(for: listDevice),
                stabilizationEnabled: videoStabilizationRequested,
                appleLogEnabled: true)[resolution]?.contains(frameRate) ?? false
        } ?? false
        #else
        let logAvailable = false
        #endif
        DispatchQueue.main.async {
            self.availableResolutions = resolutions
            self.selectedResolution = resolution
            self.availableFrameRates = frameRates
            self.selectedFrameRate = frameRate
            self.availableBurstOptions = burstOptions
            self.availableBurstFrameRates =
                Self.burstFrameRates(from: burstOptions, at: burstResolution)
            self.selectedRampFrameRate = rampFrameRate
            self.selectedBurstResolution = burstResolution
            if self.appleLogAvailableForSelection != logAvailable {
                self.appleLogAvailableForSelection = logAvailable
            }
        }
    }

    /// The bare rate ladder for the remote: the rates `options` offers at ONE
    /// resolution, in picker order, deduplicated.
    ///
    /// Every publisher of `availableBurstFrameRates` goes through here, so the
    /// list can never be built from a resolution other than the one selected.
    /// Order matters — the options arrive in picker order, so a rate's first
    /// appearance is the order the wrist's ladder wants, and `Set` would
    /// scramble it.
    private static func burstFrameRates(
        from options: [BurstOption],
        at resolution: CaptureResolution
    ) -> [Int] {
        var seenRates = Set<Int>()
        return options
            .filter {
                $0.pixelWidth == resolution.width && $0.pixelHeight == resolution.height
            }
            .map(\.fps)
            .filter { seenRates.insert($0).inserted }
    }

    /// The resolution → base-frame-rate map the pickers list, from the
    /// capability matrix when it has been probed (the stabilization filter
    /// this used to apply per format is one of the matrix's key fields now).
    /// The live format scan stays as the fallback for a controller whose
    /// `configure()` hasn't run.
    private func supportedFrameRatesByResolution(
        for device: AVCaptureDevice
    ) -> [CaptureResolution: Set<Int>] {
        if let matrix = capabilityMatrix {
            let rates = matrix.supportedFrameRatesByResolution(
                forDeviceKey: DeviceCapabilityMatrix.deviceKey(for: device),
                stabilizationEnabled: videoStabilizationRequested,
                // The base-rate menu has never been filtered by Capture Flat:
                // `applyCaptureFormat` falls back to sRGB on a format without
                // Apple Log rather than refusing it. Only the burst lookup
                // demands Apple Log, where losing it mid-clip would be a
                // colour shift partway through one finished clip.
                appleLogEnabled: false)
            if !rates.isEmpty { return rates }
        }
        var supportedRates: [CaptureResolution: Set<Int>] = [:]
        var candidateFrameRates = Self.preferredFrameRates
        if let custom = RecordingSettingsStore.customFrameRate,
           !candidateFrameRates.contains(custom) {
            candidateFrameRates.append(custom)
        }
        accumulateFrameRates(from: device, candidates: candidateFrameRates, into: &supportedRates)
        return supportedRates
    }

    /// Burst formats reachable from `baseFrameRate` at `resolution` without the
    /// framing or the colour changing — the matrix's whole reason to exist.
    /// Falls back to "everything faster at this resolution" (the pre-matrix
    /// behaviour) when the probe hasn't run.
    ///
    /// The fallback deliberately stays at the base resolution. Without a probe
    /// there is nothing that knows which higher resolution frames the scene
    /// identically, and guessing one is exactly the reframe this feature exists
    /// to avoid.
    private func burstOptions(
        for device: AVCaptureDevice,
        resolution: CaptureResolution,
        baseFrameRate: Int,
        allRates: Set<Int>
    ) -> [BurstOption] {
        #if os(iOS)
        let logRequested = appleLogEnabled
        #else
        let logRequested = false
        #endif
        if let matrix = capabilityMatrix,
           let options = matrix.validBurstOptions(
                for: device,
                resolution: resolution,
                stabilizationEnabled: videoStabilizationRequested,
                appleLogEnabled: logRequested,
                baseFPS: baseFrameRate) {
            // The setting decides RESOLUTION, never RATE. With it off a burst
            // stays at the base resolution wherever that resolution can shoot
            // the rate — the picker lists plain rates, `selectedBurstResolution`
            // re-pins to the base, `burstChangesResolution` is false, and every
            // path downstream is the one that shipped before the feature.
            //
            // What it must NOT do is shorten the rate ladder: a blanket filter
            // on pixel dimensions dropped any rate the base resolution cannot
            // reach (on iPhone17,1: 100/120/240 from a 960×540 base), which
            // turned a resolution preference into a frame-rate ceiling. A rate
            // reachable only at a larger resolution keeps its option, and the
            // composition is identical either way — that is what the matrix's
            // FOV-and-aspect fingerprint guarantees, and the reason the two
            // choices are separable at all.
            guard BurstResolutionSetting.isEnabled else {
                var byRate: [Int: BurstOption] = [:]
                for option in options {
                    let atBase = option.pixelWidth == resolution.width
                        && option.pixelHeight == resolution.height
                    // First option wins per rate unless a base-resolution one
                    // turns up: `pickerOrder` sorts rate-then-pixels, so the
                    // fallback is the smallest resolution that offers the rate.
                    if byRate[option.fps] == nil || atBase {
                        byRate[option.fps] = option
                    }
                }
                return byRate.values.sorted(by: BurstOption.pickerOrder)
            }
            return options
        }
        return allRates
            .filter { $0 > baseFrameRate }
            .sorted()
            .map {
                BurstOption(
                    pixelWidth: resolution.width, pixelHeight: resolution.height, fps: $0)
            }
    }

    /// Folds one device's formats into the resolution → frame-rate map.
    /// Keying by pixel dimensions (and the ProRes flag, which a physical
    /// camera only sets when it has ProRes formats of its own) is what unions
    /// a constituent's rates into the virtual device's buckets rather than
    /// spawning duplicate rows in the picker.
    /// The stills menu: what `device` — the lens a still run shoots on — can
    /// deliver by the stills rules: formats that feed the photo output and
    /// the blend tap, reach the selected stop's zoom on that lens, and are
    /// not ProRes; no video-stabilization demand.
    private func stillsFrameRatesByResolution(for device: AVCaptureDevice) -> [CaptureResolution: Set<Int>] {
        var rates: [CaptureResolution: Set<Int>] = [:]
        accumulateFrameRates(from: device, candidates: Self.preferredFrameRates, into: &rates,
                             stills: true, zoomNeeded: stopZoomNeeded(on: device))
        return rates.filter { !$0.key.isProRes }
    }

    static func stillsSize(_ resolution: CaptureResolution) -> StillsSizing.Size {
        StillsSizing.Size(width: Int(resolution.width), height: Int(resolution.height))
    }

    /// sessionQueue-confined, from `configureIfNeeded`. What this camera can
    /// really shoot as stills, written down every time it is set up, per
    /// camera — the combined one and each physical lens, because capabilities
    /// belong to lenses and a stills run shoots on the stop's own lens: every
    /// size, its pixel types (sensor data — ProRes RAW — is never offered),
    /// the outputs its formats cannot feed by their own word
    /// (`unsupportedCaptureOutputClasses`) or by `FormatOutputLedger`, and for
    /// the sizes stills can use, the photo sizes they deliver
    /// (`supportedMaxPhotoDimensions`) and how far they zoom
    /// (`videoMaxZoomFactor`, which decides the stops a size can frame). A new
    /// lens, a firmware or an iOS release
    /// is exactly what this code has not been tested on; the report says what
    /// it found before the first shot (Logs/stills-selftest-<model>.json), and
    /// raises an ALARM when a size cannot make a photo of its own size or a
    /// camera offers no stills size at all. Reads formats only: no session
    /// change, no capture, nothing per model.
    private func runStillsSelfTest(on device: AVCaptureDevice) {
        struct Row {
            let size: StillsSizing.Size
            /// From the formats at this size that feed the stills outputs —
            /// the only ones a still is ever shot on.
            var photos: Set<StillsSizing.Size> = []
            var zoomCeiling: CGFloat = 0
            var stillsFormats = 0
            /// Outputs some format at this size says it cannot feed.
            var refused: Set<String> = []
            /// Its formats' pixel types, and whether one is sensor data.
            var pixelTypes: Set<String> = []
            var sensorData = false
        }
        func fourCC(_ code: OSType) -> String {
            String(bytes: [24, 16, 8, 0].map { UInt8((code >> $0) & 0xFF) }, encoding: .macOSRoman) ?? "\(code)"
        }
        let stillsOutputs = Self.outputsNeeded(stills: true)
        func rows(of camera: AVCaptureDevice) -> [Row] {
            var bySize: [StillsSizing.Size: Row] = [:]
            for format in camera.formats {
                guard !Self.proResFourCCs.contains(CMFormatDescriptionGetMediaSubType(format.formatDescription))
                else { continue }
                let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                // The menus' own floor (`accumulateFrameRates`).
                guard dims.width >= 640, dims.height >= 480 else { continue }
                let size = StillsSizing.Size(width: Int(dims.width), height: Int(dims.height))
                var row = bySize[size] ?? Row(size: size)
                row.pixelTypes.insert(fourCC(CMFormatDescriptionGetMediaSubType(format.formatDescription)))
                if Self.isSensorDataFormat(format) { row.sensorData = true }
                #if os(iOS)
                row.refused.formUnion(format.unsupportedCaptureOutputClasses.map { NSStringFromClass($0) })
                #endif
                for output in Self.outputsNeeded(stills: true) + Self.outputsNeeded(stills: false)
                where FormatOutputLedger.refuses(format, on: camera, output: output) {
                    row.refused.insert("\(NSStringFromClass(output)) (learned)")
                }
                if Self.format(format, on: camera, feeds: stillsOutputs) {
                    row.stillsFormats += 1
                    row.photos.formUnion(format.supportedMaxPhotoDimensions.map(PhotoRequestPreflight.size))
                    #if os(iOS)
                    row.zoomCeiling = max(row.zoomCeiling, format.videoMaxZoomFactor)
                    #endif
                }
                bySize[size] = row
            }
            return bySize.values.sorted { $0.size.pixels > $1.size.pixels }
        }
        var cameras: [AVCaptureDevice] = [device]
        #if os(iOS)
        if device.isVirtualDevice { cameras += device.constituentDevices }
        #endif
        var perCamera: [String: Any] = [:]
        var shortSizes: [String] = []
        var empty: [String] = []
        var summary: [String] = []
        for camera in cameras {
            let list = rows(of: camera)
            let stills = list.filter { $0.stillsFormats > 0 }
            let notForStills = list.filter { $0.stillsFormats == 0 }
            perCamera[camera.localizedName] = [
                "sizes": list.map { $0.size.description },
                "stillsSizes": stills.map { $0.size.description },
                "photoSizes": Dictionary(uniqueKeysWithValues: stills.map {
                    ($0.size.description, $0.photos.sorted { $0.pixels > $1.pixels }.map(\.description))
                }),
                "zoomCeilings": Dictionary(uniqueKeysWithValues: stills.map {
                    ($0.size.description, (Double($0.zoomCeiling) * 100).rounded() / 100)
                }),
                "refusedOutputs": Dictionary(uniqueKeysWithValues: list.filter { !$0.refused.isEmpty }.map {
                    ($0.size.description, $0.refused.sorted())
                }),
                "pixelTypes": Dictionary(uniqueKeysWithValues: list.map {
                    ($0.size.description, $0.pixelTypes.sorted())
                }),
                "sensorDataSizes": list.filter(\.sensorData).map { $0.size.description },
            ]
            if stills.isEmpty { empty.append(camera.localizedName) }
            for row in stills where !row.photos.contains(where: {
                !StillsSizing.isShort(delivered: $0, expected: row.size)
            }) {
                shortSizes.append("\(camera.localizedName) \(row.size): photos of at most"
                                  + " \(row.photos.max { $0.pixels < $1.pixels }?.description ?? "nothing")")
            }
            let largestPhoto = stills.flatMap(\.photos).max { $0.pixels < $1.pixels }
            summary.append("\(camera.localizedName) \(stills.count) stills size(s) to"
                           + " \(stills.first?.size.description ?? "none"),"
                           + " photos to \(largestPhoto?.description ?? "none")"
                           + (notForStills.isEmpty ? ""
                              : ", not for stills: " + notForStills.map {
                                  $0.size.description + ($0.sensorData ? " (sensor data)" : "")
                              }.joined(separator: ", ")))
        }
        let model = LiveBlendController.deviceModelIdentifier()
        let info = Bundle.main.infoDictionary ?? [:]
        let report: [String: Any] = [
            "date": ISO8601DateFormatter().string(from: Date()),
            "model": model,
            "os": ProcessInfo.processInfo.operatingSystemVersionString,
            "app": "\(info["CFBundleShortVersionString"] ?? "?") (\(info["CFBundleVersion"] ?? "?"))",
            "sessionCamera": device.localizedName,
            "cameras": perCamera,
            "shortSizes": shortSizes,
            "learnedRefusals": FormatOutputLedger.entries(),
        ]
        let url = StorageRoot.logsURL.appendingPathComponent("stills-selftest-\(model).json")
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? FileManager.default.createDirectory(at: StorageRoot.logsURL, withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
        LLog("stills self-test: " + summary.joined(separator: "; ") + " — \(url.lastPathComponent)")
        if !empty.isEmpty {
            captureAlarm("selftest", "no stills size at all on " + empty.joined(separator: ", "))
        }
        if !shortSizes.isEmpty {
            captureAlarm("selftest", "sizes that cannot make a photo of their own size: "
                         + shortSizes.joined(separator: "; "))
        }
    }

    private func accumulateFrameRates(
        from device: AVCaptureDevice,
        candidates candidateFrameRates: [Int],
        into supportedRates: inout [CaptureResolution: Set<Int>],
        stills: Bool = false,
        zoomNeeded: CGFloat? = nil
    ) {
        let outputs = Self.outputsNeeded(stills: stills)
        for format in device.formats {
            // What the mode's outputs cannot take, or the stop's zoom cannot
            // frame, is never offered — the same two rules `captureFormatMatch`
            // applies, so the menu and the run read one truth.
            guard Self.format(format, on: device, feeds: outputs), Self.format(format, reaches: zoomNeeded) else { continue }
            #if os(iOS)
            guard stills || !videoStabilizationRequested || stabilizationMode(for: format) != nil else {
                continue
            }
            #endif
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            guard dims.width >= 640, dims.height >= 480 else { continue }
            let subType = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            let resolution = CaptureResolution(
                width: dims.width,
                height: dims.height,
                isProRes: Self.proResFourCCs.contains(subType)
            )
            let rates = Self.supportedFrameRates(for: format, candidates: candidateFrameRates)
            guard !rates.isEmpty else { continue }
            supportedRates[resolution, default: []].formUnion(rates)
        }
    }

    static func supportedFrameRates(
        for format: AVCaptureDevice.Format,
        candidates: [Int]
    ) -> Set<Int> {
        var rates = Set<Int>()
        for range in format.videoSupportedFrameRateRanges {
            for fps in candidates
                where supportsFrameRate(Double(fps), in: range) {
                rates.insert(fps)
            }
            let maxFPS = Int(range.maxFrameRate.rounded())
            if maxFPS > 0, maxFPS <= 240,
               supportsFrameRate(Double(maxFPS), in: range) {
                rates.insert(maxFPS)
            }
        }
        return rates
    }

    private static func supportsFrameRate(_ fps: Double, in range: AVFrameRateRange) -> Bool {
        fps >= range.minFrameRate - frameRateTolerance
            && fps <= range.maxFrameRate + frameRateTolerance
    }

    /// The frame duration to actually write on the device for a nominal rate.
    ///
    /// The menus match rates with `frameRateTolerance` of slack, deliberately:
    /// a webcam that runs at 30.00003 fps should read "30 fps" to a human. The
    /// DEVICE has no such slack. `activeVideoMinFrameDuration` outside the
    /// active format's advertised range raises an `NSInvalidArgumentException`
    /// — an Objective-C exception Swift cannot catch, so it aborts the process.
    ///
    /// That is exactly what selecting a DJI Osmo Action 4 did (crash report
    /// 2026-08-14, `-[AVCaptureDALDevice setActiveVideoMinFrameDuration:]`):
    /// its only range is 30.00003…30.00003 fps, and the nominal 1/30 sits a
    /// hair outside it. UVC cameras are full of these off-clock rates; iPhone
    /// formats are exact, which is why this never bit before the Mac could
    /// choose its camera.
    ///
    /// So: the nominal rate picks the range, and the range decides the
    /// duration. Clamping is safe in both directions because durations sort
    /// inversely to rates — `minFrameDuration` is the FASTEST rate.
    private static func frameDuration(
        forNominal fps: Int,
        in format: AVCaptureDevice.Format
    ) -> CMTime {
        let ideal = CMTime(value: 1, timescale: CMTimeScale(fps))
        let ranges = format.videoSupportedFrameRateRanges
        // The range the picker's own tolerance says this rate belongs to;
        // failing that the nearest one, so a format match never writes a
        // duration the format cannot take.
        let range = ranges.first { supportsFrameRate(Double(fps), in: $0) }
            ?? ranges.min {
                abs($0.maxFrameRate - Double(fps)) < abs($1.maxFrameRate - Double(fps))
            }
        guard let range else { return ideal }
        if CMTimeCompare(ideal, range.minFrameDuration) < 0 { return range.minFrameDuration }
        if CMTimeCompare(ideal, range.maxFrameDuration) > 0 { return range.maxFrameDuration }
        return ideal
    }

    private func nearestFrameRate(to preferred: Int, in frameRates: [Int]) -> Int {
        frameRates.min { first, second in
            abs(first - preferred) < abs(second - preferred)
        } ?? frameRates[0]
    }

    /// Choose the rate a burst switches to.
    ///
    /// **Allowed while a run is in progress**, which is the whole point: the
    /// burst rate is a decision you make between bursts, and a remote that
    /// cannot change it mid-shoot can only ever repeat the rate you picked
    /// before you started. Selecting a rate does not touch the session — the
    /// format switch happens when a burst actually opens — so there is nothing
    /// here that a live writer could trip over.
    ///
    /// The one moment it is refused is while a burst is open or its switch is
    /// in flight: re-rating a segment that is already recording is meaningless,
    /// and `pendingRampFrameRate` is mid-handshake with the writer.
    func selectRampFrameRate(_ fps: Int) {
        sessionQueue.async {
            guard self.pendingRampFrameRate == nil, !self.rampIntervalActive else {
                LLog("burst rate: refused — a burst is open")
                return
            }
            // Only a composition-safe rate can be selected: anything else
            // would swap the optic (or the codec) mid-clip.
            //
            // This changes the RATE ONLY. Resolution is a heavier
            // reconfiguration, is idle-only, and belongs to `selectBurstOption`
            // — so a rate this burst resolution cannot reach is refused rather
            // than served by quietly moving to a resolution that can.
            //
            // The old fallback chain did move: asking for a rate that only
            // existed at 1080p rewrote a 4K burst to 1080p without saying so,
            // and mid-run — where the candidates were pre-filtered to the
            // current resolution — an unreachable rate fell through to
            // `candidates.first`, the LOWEST rung, so a request for 120
            // silently set 30 and was still reported accepted. Both were
            // reachable from the wrist, whose ladder was built from the union
            // of rates across resolutions (fixed at `burstFrameRates(from:at:)`).
            let current = self.selectedBurstResolution
            guard let option = self.availableBurstOptions.first(where: {
                $0.fps == fps
                    && $0.pixelWidth == current.width
                    && $0.pixelHeight == current.height
            }) else {
                LLog("burst rate: refused \(fps) — not reachable at \(current.label)")
                return
            }
            let frameRate = option.fps
            let resolution = current
            RecordingSettingsStore.save(rampFrameRate: frameRate, rampResolution: resolution)
            // A run bakes its ramp rate into the sequence at start, and the
            // burst switch reads it from there — so without this the selection
            // would change everywhere except where it matters. Segments still
            // record their own real `frameRate`, so the sidecar stays truthful
            // about what each file actually shot at; this only updates the
            // run's stated intent for the bursts still to come.
            self.activeSequence?.rampFrameRate = frameRate
            DispatchQueue.main.async {
                self.selectedRampFrameRate = frameRate
                self.selectedBurstResolution = resolution
            }
        }
    }

    /// Choose the whole burst format — rate *and* resolution — as one act.
    ///
    /// The format sheet offers pairs rather than two independent menus so that
    /// an illegal combination cannot be expressed: the hardware does not
    /// generally offer its top rate at its top resolution, and a user who picks
    /// them separately would find out at the moment the burst fires. A pair
    /// list resolves it before recording starts, by construction.
    ///
    /// Idle-only where it changes resolution. Unlike a rate change — which is
    /// a frame-duration write the run can absorb between bursts — landing on a
    /// different resolution is a full `activeFormat` swap, and the run has
    /// already pinned a lens and validated both of its formats.
    func selectBurstOption(_ option: BurstOption) {
        sessionQueue.async {
            guard self.pendingRampFrameRate == nil, !self.rampIntervalActive else {
                LLog("burst format: refused — a burst is open")
                return
            }
            guard self.availableBurstOptions.contains(option) else {
                LLog("burst format: refused \(option.pixelWidth)x\(option.pixelHeight)"
                     + "@\(option.fps) — not composition-safe from this base")
                return
            }
            let resolution = CaptureResolution(
                width: option.pixelWidth,
                height: option.pixelHeight,
                isProRes: self.selectedResolution.isProRes)
            if self.isRecording, resolution != self.selectedBurstResolution {
                LLog("burst format: refused a resolution change mid-run")
                return
            }
            RecordingSettingsStore.save(rampFrameRate: option.fps, rampResolution: resolution)
            self.activeSequence?.rampFrameRate = option.fps
            DispatchQueue.main.async {
                self.selectedRampFrameRate = option.fps
                self.selectedBurstResolution = resolution
                // The remote's ladder is the rates of THIS resolution, so it
                // has to be rebuilt whenever the resolution moves — this is the
                // one path that changes it without going through
                // `refreshCaptureOptions`, and leaving it alone would strand
                // the wrist on the previous resolution's rungs.
                self.availableBurstFrameRates = Self.burstFrameRates(
                    from: self.availableBurstOptions, at: resolution)
            }
        }
    }

    /// Whether a burst-rate change would land right now. The remote asks before
    /// reporting a command accepted — a false accept leaves the wrist showing a
    /// rate the next burst will not use.
    var canSelectRampFrameRate: Bool {
        !isRampActive
    }

    @discardableResult
    private func applyCaptureFormat(resolution: CaptureResolution, fps: Int) -> Bool {
        guard let device = videoDevice else { return false }
        let formatSignpost = LLPerf.begin("applyCaptureFormat")
        defer { LLPerf.end("applyCaptureFormat", formatSignpost) }
        let stills = photoViewfinderActive || stillsCaptureActive
        guard let match = captureFormatMatch(for: device, resolution: resolution, fps: fps, stills: stills) else {
            #if os(iOS)
            // Not a miss: the size is the stop's own lens's (4K120 on a 16
            // Pro's wide, which the combined camera does not list), and every
            // run shoots there — the pin. Meanwhile the viewfinder stays on the
            // combined camera: stills on its nearest size, video on the format
            // it has.
            if let owner = runLensOwning(resolution: resolution, fps: fps, stills: stills, notOn: device) {
                LLog("applyCaptureFormat: \(resolution.width)×\(resolution.height)@\(fps) is"
                     + " \(owner.localizedName)'s own — runs shoot it there; the viewfinder stays on"
                     + " \(device.localizedName)")
                if stills, let nearest = stillsFallback(on: device, for: resolution) {
                    return applyCaptureFormat(resolution: nearest, fps: fps)
                }
                return false
            }
            #endif
            // Never silent. This miss returned without a word for a week on
            // the 18 Pro: the menu offered 4224×3024, the Triple Camera took
            // none of it, and Photo shot 351 projects at the 1920×1080 the
            // session configures with (docs/fieldtests/2026-09-26-18pro-crash-triage.md).
            LLog("applyCaptureFormat: no \(resolution.width)×\(resolution.height)@\(fps)"
                 + "\(stills ? " for stills" : "") on \(device.localizedName) — "
                 + formatMissReason(on: device, resolution: resolution, fps: fps, stills: stills))
            if stills, let fallback = stillsFallback(on: device, for: resolution) {
                LLog("applyCaptureFormat: stills fall back to \(fallback.width)×\(fallback.height)")
                return applyCaptureFormat(resolution: fallback, fps: fps)
            }
            return false
        }
        #if os(iOS)
        LLog("applyCaptureFormat: enter · \(opticsStateLine(device)) → \(resolution.width)×\(resolution.height)@\(fps)")
        #endif

        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            // A rate change that lands on the format already active (a ramp
            // segment switch under `sequenceSharedRampRates`) is a frame-
            // duration change only: re-assigning `activeFormat` would tear
            // the pipeline down and reset AE/zoom/colour space for nothing.
            let formatChanged = device.activeFormat != match.format
            if formatChanged {
                device.activeFormat = match.format
            }
            // Asked of the format being landed on, not the one still active.
            // Photo's viewfinder asks for the format's own rate (up to 60 —
            // the system camera's viewfinder rate on a ProMotion display; the
            // format clamps it) and keeps the format the stored rate chose,
            // so the stills path sees the same format either way.
            let nominal = photoViewfinderActive ? max(fps, 60) : fps
            let duration = Self.frameDuration(forNominal: nominal, in: match.format)
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            if photoViewfinderActive {
                LLog(String(format: "photo viewfinder: %.1f fps (stored %d)", 1 / duration.seconds, fps))
            }
            selectedPhotoDimensions = match.photoDimensions
            if let photoDimensions = match.photoDimensions,
               !sameDimensions(photoOutput.maxPhotoDimensions, photoDimensions) {
                photoOutput.maxPhotoDimensions = photoDimensions
            }
            // Before the shot: a stills format whose own photo sizes fall short
            // of its size can only deliver short stills — say so now, not after
            // a week of them. A canary for a format or firmware this code has
            // not met; the honest menu means it should never ring.
            if stills {
                let asked = Self.stillsSize(resolution)
                let listed = match.format.supportedMaxPhotoDimensions
                    .map { "\($0.width)×\($0.height)" }.joined(separator: ", ")
                if let photo = match.photoDimensions {
                    let deliverable = PhotoRequestPreflight.size(photo)
                    if StillsSizing.isShort(delivered: deliverable, expected: asked) {
                        captureAlarm("format", "\(asked) on \(device.localizedName) can deliver stills of at most"
                                     + " \(deliverable) (its photo sizes: \(listed))")
                    }
                } else {
                    captureAlarm("format", "\(asked) on \(device.localizedName) lists no photo size at all")
                }
            }
            // Both re-asserts run even on the fast path: a new frame interval
            // can force a shorter shutter than the held/locked one, and both
            // helpers clamp against it.
            reassertExposureLock(on: device)
            // Ungated by design — a shoot holds focus whether or not the user
            // locked exposure, and this call is the only thing standing between
            // an `activeFormat` write and a hunt at the head of the new file.
            // `formatChanged` must be passed: it is what tells the re-assert
            // that the device's own report of its focus is stale, and so that
            // the write is mandatory rather than skippable.
            reassertFocusLock(on: device, formatChanged: formatChanged)
            #if os(iOS)
            if let hold = switchExposureHold, !exposureLocked {
                applySwitchExposureHold(hold, on: device)
            }
            // Setting `activeFormat` resets `videoZoomFactor` to 1 — and so
            // does re-adding a device input (the pin release swaps the
            // virtual camera back in at 1.0 = ultra-wide framing). Re-assert
            // the selected stop on every path: gating it on `formatChanged`
            // shipped a viewfinder that came back from every ramp run at
            // 0.5× (2026-08-11). Only the `activeFormat` skip is the fast
            // path — and there the helper declines while a zoom ramp is in
            // flight, because the write is NOT a no-op under a ramp: it cut
            // every lens change short and left the device's zoom record
            // stale (2026-09-18, see `reassertStopZoom`).
            reassertStopZoom(on: device, deviceIsLocked: true, formatChanged: formatChanged, reason: "format")
            // Same rule for the colour space: re-assert Apple Log if Capture
            // Flat is on and the format supports it (otherwise sRGB). Goes
            // through `assertColorSpace` so the session's wide-colour
            // ownership is taken first — without that the session reverts
            // the write (see that function).
            if #available(iOS 17.2, *) {
                assertColorSpace(on: device, deviceIsLocked: true)
            }
            #else
            if switchExposureHoldActive, !exposureLocked {
                if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
                if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
            }
            #endif
            if !sequenceSharedRampRates.isEmpty {
                LLog("applyCaptureFormat fps=\(fps) \(formatChanged ? "format switch" : "duration-only (shared format)")")
            }
            publishLiveBlendDNGSupport()
            return true
        } catch {
            LLog("applyCaptureFormat: could not lock \(device.localizedName) for"
                 + " \(resolution.width)×\(resolution.height)@\(fps) — \(error.localizedDescription)")
            return false
        }
    }

    /// Write a ramp switch's new frame duration EARLY — while the old segment
    /// is still recording — so the sensor has re-timed by the time the next
    /// file opens.
    ///
    /// A step up costs the ISP a few frames to re-time, and without this they
    /// land at the head of the NEW file: the 2026-08-13 shoot's "100 fps"
    /// burst opened with four frames still at the base 25 fps cadence (40,
    /// 40, 80, 40 ms — one frame dropped outright as the change landed), so
    /// its 820 frames over 8.355 s averaged 98.14. That average is what
    /// QuickTime shows and what `sourceSegmentFPS` probes, even though the
    /// file is a dead-steady 100.06 from frame 4 on. Held here, those frames
    /// stay in the old segment's tail instead, where a 12-minute base
    /// segment absorbs them invisibly.
    ///
    /// Only safe on the shared-format fast path, and gated on it: assigning
    /// `activeFormat` tears the pipeline down, which under a live movie
    /// writer kills the recording. When the target rate needs a different
    /// format this returns false and the caller keeps today's ordering
    /// exactly. On the fast path it is a frame-duration write only and
    /// delivery does NOT stop — which is precisely why those four
    /// transitional frames existed to be measured.
    ///
    /// A burst that also changes **resolution** can never take this path: the
    /// target is a different format by definition, so this returns false and
    /// every such boundary pays the full switch. That is the known price of
    /// per-segment burst resolution, and `Segment.settleSeconds` measures it.
    ///
    /// sessionQueue-confined, like every other device configuration here.
    private func prepareRampRateChange(to resolution: CaptureResolution, fps: Int) -> Bool {
        guard let device = videoDevice,
              let match = captureFormatMatch(
                for: device, resolution: resolution, fps: fps),
              device.activeFormat == match.format
        else { return false }

        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            let duration = Self.frameDuration(forNominal: fps, in: match.format)
            device.activeVideoMinFrameDuration = duration
            device.activeVideoMaxFrameDuration = duration
            // The new interval can force a shorter shutter than the held or
            // locked one — same clamp-and-trade-ISO the format path runs.
            reassertExposureLock(on: device)
            reassertFocusLock(on: device)
            #if os(iOS)
            if let hold = switchExposureHold, !exposureLocked {
                applySwitchExposureHold(hold, on: device)
            }
            #else
            if switchExposureHoldActive, !exposureLocked {
                if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
                if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
            }
            #endif
            return true
        } catch {
            LLog("ramp: could not lock \(device.localizedName) for the \(fps) fps change — \(error.localizedDescription)")
            return false
        }
    }

    /// How long to hold after a step-up's early frame-duration write before
    /// stopping the old segment. The transient is made of OLD-rate frames
    /// (four of them, spanning 0.20 s, on the 2026-08-13 25→100 shoot), so it
    /// scales with the rate being left, not the one being entered. Clamped so
    /// a very slow base can't stall the switch — `beginTimedBurst` gives up
    /// on a switch after 3 s — and a fast one still waits long enough to
    /// matter. `Segment.settleSeconds` is the feedback loop for this number.
    private static func rampSettleSeconds(leaving fps: Int) -> TimeInterval {
        min(0.6, max(0.2, 6 / Double(max(1, fps))))
    }

    /// Setting `activeFormat` resets the device to auto exposure/focus, so any
    /// manual lock must be re-applied immediately — otherwise every burst/ramp
    /// segment would flicker back to auto. Runs inside the caller's
    /// `lockForConfiguration` block on the sessionQueue.
    private func reassertExposureLock(on device: AVCaptureDevice) {
        guard exposureLocked else { return }
        #if os(iOS)
        let format = device.activeFormat
        let iso = min(max(lockedISOValue, format.minISO), format.maxISO)
        // Also clamp to the frame interval: a shutter longer than the frame
        // duration drags the delivered rate below the requested fps (e.g. a
        // 1/10 s lock from a 10 fps shoot carried into a 30 fps format).
        var maxExposureSeconds = format.maxExposureDuration.seconds
        let frameDuration = device.activeVideoMaxFrameDuration
        if frameDuration.isValid, frameDuration.seconds > 0 {
            maxExposureSeconds = min(maxExposureSeconds, frameDuration.seconds)
        }
        let seconds = min(
            max(lockedShutterValue, format.minExposureDuration.seconds),
            maxExposureSeconds
        )
        let duration = CMTimeMakeWithSeconds(seconds, preferredTimescale: 1_000_000)
        if let refusal = writeCustomExposure(on: device, duration: duration, iso: iso).refusal {
            // The values cannot be re-asserted on this lens (a virtual device
            // on iOS 27 refuses a locked custom exposure) — hold what AE has
            // rather than letting the segment flicker back to auto.
            LLog("exposure lock: re-assert refused — \(refusal) — holding AE's value instead")
            if device.isExposureModeSupported(.locked) {
                device.exposureMode = .locked
            }
        }
        #else
        if device.isExposureModeSupported(.locked) {
            device.exposureMode = .locked
        }
        #endif
        if device.isWhiteBalanceModeSupported(.locked) {
            device.whiteBalanceMode = .locked
        }
    }

    /// Re-apply the held focus after a configuration change, whatever is
    /// holding it.
    ///
    /// Assigning `activeFormat` hands the lens back to continuous auto-focus,
    /// and so does adding a device input. Until 2026-08-16 the only re-assert
    /// lived inside `reassertExposureLock`, which returns early unless the user
    /// has manually locked *exposure* — so on an ordinary shoot the shutter
    /// press (which does both) and every burst segment switch (which does the
    /// first) re-opened the hunt the shoot had already settled. Focus is now
    /// its own concern, gated on `focusIsHeld`, and called unconditionally from
    /// both format paths.
    ///
    /// `formatChanged` says the caller has just written `activeFormat`. It is
    /// the difference between a device that can be trusted to describe itself
    /// and one that cannot — see the shortcut below, which is only sound on
    /// the shared-format fast path it was written for.
    ///
    /// Runs inside the caller's `lockForConfiguration` block on the sessionQueue.
    private func reassertFocusLock(on device: AVCaptureDevice, formatChanged: Bool = false) {
        guard focusIsHeld, device.isFocusModeSupported(.locked) else { return }
        #if os(iOS)
        // `.locked` being supported does NOT imply the device can lock at an
        // arbitrary lens position — the ultra-wide reports the former and not
        // the latter, and passing a custom value there raises
        // NSInvalidArgumentException. `currentLensPosition` is the sentinel
        // for "lock wherever you already are", which every device accepts.
        let custom = device.isLockingFocusWithCustomLensPositionSupported
        // A position measured on another constituent is not a position on this
        // one; nil means put the lens back where it is rather than somewhere a
        // different camera once was.
        let held = heldLensPosition(for: device)
        // Nothing is asked of a lens that is already where it should be: a
        // burst boundary on the shared-format fast path never reset focus in
        // the first place, and a redundant write there is a chance for the
        // motor to twitch inside the one transition that must not move.
        //
        // That reasoning holds ONLY while nothing has just reconfigured the
        // device. An `activeFormat` write hands focus back to continuous auto
        // as the configuration commits, and until it does the device still
        // reports the mode and lens position the run pinned — so the shortcut
        // reads "already correct" and skips the one write that matters. The
        // whole segment then records through the hunt that follows. Project
        // B6D1F167 (2026-08-16) lost its entire 4K60 burst to exactly this:
        // soft from frame 0, every depth in the frame 8-17x down, and restored
        // at the *next* boundary only because that one read
        // `.continuousAutoFocus` and therefore took the write. A burst that
        // changes resolution can never take the fast path, so with per-segment
        // burst resolution on, every boundary is this case.
        let alreadyHeld = !formatChanged
            && device.focusMode == .locked
            && (!custom || held.map { abs(device.lensPosition - $0) < 0.001 } ?? true)
        guard !alreadyHeld else { return }
        device.setFocusModeLocked(
            lensPosition: (custom ? held : nil) ?? AVCaptureDevice.currentLensPosition,
            completionHandler: nil)
        #else
        guard formatChanged || device.focusMode != .locked else { return }
        device.focusMode = .locked
        #endif
    }

    /// sessionQueue-confined. Confirm the lens is still where the run pinned it
    /// once a configuration change has COMMITTED, and put it back if it moved.
    ///
    /// `reassertFocusLock` writes from inside `lockForConfiguration`, which is
    /// the right place to write — the lens must not be handed to auto even
    /// briefly — but the wrong place to verify, because the device still
    /// reports its pre-commit state there. This is the only check that can see
    /// the focus the next segment will actually record through, and it runs
    /// before that segment's first frame.
    ///
    /// Read-only on every healthy switch. When it does find a drift it says so
    /// in the session log, so a shoot that loses focus again leaves evidence
    /// instead of just a soft file.
    private func verifyFocusHold(on device: AVCaptureDevice?) {
        #if os(iOS)
        guard let device, focusIsHeld, device.isFocusModeSupported(.locked) else { return }
        let custom = device.isLockingFocusWithCustomLensPositionSupported
        let held = custom ? heldLensPosition(for: device) : nil
        let lensDrifted = held.map { abs(device.lensPosition - $0) >= 0.001 } ?? false
        let modeLost = device.focusMode != .locked
        guard modeLost || lensDrifted else { return }
        LLog(String(
            format: "focus: hold did not survive the switch (mode=%@ lens=%.3f want=%.3f) — re-pinning",
            modeLost ? "auto" : "locked", device.lensPosition, held ?? -1))
        CaptureSessionLogger.shared.log("focus_switch_repair", [
            "modeLost": modeLost,
            "lensPosition": device.lensPosition,
            "wanted": held ?? -1,
        ])
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            // Same expression `reassertFocusLock` uses, so a repair can never
            // land somewhere the ordinary path wouldn't have.
            device.setFocusModeLocked(
                lensPosition: (custom ? held : nil) ?? AVCaptureDevice.currentLensPosition,
                completionHandler: nil)
        } catch {
            LLog("focus: switch repair could not lock — \(error.localizedDescription)")
        }
        #else
        _ = device
        #endif
    }

    // MARK: - Segment-switch exposure hold

    /// Freeze AE/AWB at their current values before a ramp segment switch
    /// tears the pipeline down. The values are what the loop is outputting
    /// right now, so nothing visible changes — but the next file can start
    /// on them instead of re-metering, which is where the one-frame luma
    /// step at every cut came from. No-op under the user's manual lock
    /// (`reassertExposureLock` already carries that across formats).
    ///
    /// `completion` fires on the sessionQueue once the custom exposure has
    /// actually LATCHED (or after a timeout) — the auto→custom transition
    /// takes the ISP a few frames, and stopping the old segment before it
    /// lands puts those frames at the head of the next file instead (a
    /// 2-hot-2-low ~4-frame flicker, measured on the 2026-08-11 iPhone
    /// shoot). Callers gate the switch's `stopRecording` on it; the latch
    /// frames then stay in the old segment's tail, at values identical to
    /// what AE was already outputting.
    private func beginSwitchExposureHold(completion: @escaping () -> Void) {
        guard !exposureLocked, let device = videoDevice else { completion(); return }
        #if os(iOS)
        guard switchExposureHold == nil else { completion(); return }
        let hold = SwitchExposureHold(
            exposureDuration: device.exposureDuration,
            iso: device.iso,
            whiteBalanceGains: device.deviceWhiteBalanceGains
        )
        switchExposureHold = hold
        // Once, whichever comes first: the device's latch callback or the
        // fallback (a device that never calls back must not wedge the
        // switch). Mutation confined to sessionQueue.
        var completed = false
        let finish = {
            guard !completed else { return }
            completed = true
            completion()
        }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            applySwitchExposureHold(hold, on: device) { [weak self] in
                guard let self else { return }
                self.sessionQueue.async(execute: finish)
            }
        } catch { LLog("camera: \(#function) could not lock the device — \(error.localizedDescription)") }
        sessionQueue.asyncAfter(deadline: .now() + 0.6, execute: finish)
        LLog(String(format: "switch exposure hold: 1/%.0fs ISO %.0f",
                    1 / max(hold.exposureDuration.seconds, 0.0001), hold.iso))
        #else
        defer { completion() }
        guard !switchExposureHoldActive else { return }
        switchExposureHoldActive = true
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if device.isExposureModeSupported(.locked) { device.exposureMode = .locked }
            if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
        } catch { LLog("camera: \(#function) could not lock the device — \(error.localizedDescription)") }
        LLog("switch exposure hold (locked modes)")
        #endif
    }

    #if os(iOS)
    /// Re-assert the held values on the (possibly new) format. Runs inside
    /// the caller's `lockForConfiguration`. A burst rate's frame interval can
    /// force a shorter shutter than the held one — trade the lost light back
    /// in ISO so the two files still match in luma, not just in mode.
    /// `latched` (arbitrary queue) reports when the exposure has taken
    /// effect; it may never fire if custom exposure is unsupported.
    private func applySwitchExposureHold(
        _ hold: SwitchExposureHold,
        on device: AVCaptureDevice,
        latched: (() -> Void)? = nil
    ) {
        let format = device.activeFormat
        var seconds = hold.exposureDuration.seconds
        var iso = hold.iso
        var ceiling = format.maxExposureDuration.seconds
        let frameDuration = device.activeVideoMaxFrameDuration
        if frameDuration.isValid, frameDuration.seconds > 0 {
            ceiling = min(ceiling, frameDuration.seconds)
        }
        if seconds > ceiling, ceiling > 0 {
            iso *= Float(seconds / ceiling)
            seconds = ceiling
        }
        seconds = max(seconds, format.minExposureDuration.seconds)
        iso = min(max(iso, format.minISO), format.maxISO)
        let outcome = writeCustomExposure(
            on: device,
            duration: CMTimeMakeWithSeconds(seconds, preferredTimescale: 1_000_000),
            iso: iso,
            completionHandler: latched.map { callback in { _ in callback() } })
        if let refusal = outcome.refusal {
            // No custom pair on this lens: hold whatever AE has at the cut so
            // the two files at least share a mode. `latched` never fires here,
            // as documented above.
            LLog("switch hold: custom exposure refused — \(refusal) — locking AE instead")
            if device.isExposureModeSupported(.locked) {
                device.exposureMode = .locked
            }
        }
        if device.isWhiteBalanceModeSupported(.locked) {
            var gains = hold.whiteBalanceGains
            let maxGain = device.maxWhiteBalanceGain
            gains.redGain = min(max(gains.redGain, 1), maxGain)
            gains.greenGain = min(max(gains.greenGain, 1), maxGain)
            gains.blueGain = min(max(gains.blueGain, 1), maxGain)
            device.setWhiteBalanceModeLocked(with: gains, completionHandler: nil)
        }
    }
    #endif

    /// Let AE/AWB go again once it can't read as a step at a cut. Called a
    /// beat into a base-rate segment (burst segments stay held whole — both
    /// of their cuts must match, and they're short); the loop resumes from
    /// the held values, so any adaptation is ordinary in-scene drift.
    private func endSwitchExposureHold() {
        #if os(iOS)
        guard switchExposureHold != nil else { return }
        switchExposureHold = nil
        #else
        guard switchExposureHoldActive else { return }
        switchExposureHoldActive = false
        #endif
        guard !exposureLocked, let device = videoDevice else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }
        } catch { LLog("camera: \(#function) could not lock the device — \(error.localizedDescription)") }
        LLog("switch exposure hold released")
    }

    /// The release path from a segment's first written frame: base-rate
    /// segments release after a settling beat, anything else keeps holding.
    /// Guarded against the segment having already switched again — the next
    /// first-frame callback reschedules.
    private func scheduleSwitchExposureHoldRelease() {
        #if os(iOS)
        guard switchExposureHold != nil else { return }
        #else
        guard switchExposureHoldActive else { return }
        #endif
        guard let sequence = activeSequence,
              activeRecordingFrameRate == sequence.baseFrameRate else { return }
        let url = activeSegmentURL
        sessionQueue.asyncAfter(deadline: .now() + 1.0) {
            // A switch requested inside the settling beat still needs the
            // hold — keep it; the switch's own first frame reschedules.
            guard self.activeSegmentURL == url,
                  self.movieOutput.isRecording,
                  self.pendingRampFrameRate == nil else { return }
            self.endSwitchExposureHold()
        }
    }

    /// `stills`: the format is for Photo or Interval stills, so video
    /// stabilization and the frame rate rank formats instead of ruling them
    /// out — a still never passes through either, and ruling on them is what
    /// kept the 18 Pro's Photo mode off 4224×3024 (see `applyCaptureFormat`).
    /// `frameDuration(forNominal:in:)` clamps the rate to what the pick takes.
    private func captureFormatMatch(
        for device: AVCaptureDevice,
        resolution: CaptureResolution,
        fps: Int,
        stills: Bool = false
    ) -> (format: AVCaptureDevice.Format, photoDimensions: CMVideoDimensions?)? {
        let targetFPS = Double(fps)
        func takesRate(_ format: AVCaptureDevice.Format) -> Bool {
            format.videoSupportedFrameRateRanges.contains { range in
                Self.supportsFrameRate(targetFPS, in: range)
            }
        }
        let outputs = Self.outputsNeeded(stills: stills)
        // A still is framed by zoom on the lens that takes it: a format that
        // cannot reach the stop's factor there would shoot a wider picture
        // than the stop shows (on the bench, the 18 Pro's 2× and 8× came out
        // at 1× and 4× on a format whose zoom ceiling is 1).
        let zoomNeeded = stills ? stopZoomNeeded(on: device) : nil
        return device.formats
            .filter { format in
                guard Self.format(format, on: device, feeds: outputs),
                      Self.format(format, reaches: zoomNeeded) else { return false }
                let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                #if os(iOS)
                let stabilizationMatches = stills || !videoStabilizationRequested
                    || stabilizationMode(for: format) != nil
                #else
                let stabilizationMatches = true
                #endif
                // The codec is part of the resolution's identity, not a
                // preference: ProRes and HEVC entries share pixel dimensions
                // and appear as separate rows, `CaptureResolution.id` and
                // `CaptureCapabilityKey` both key on the flag, and a segment
                // boundary that changed codec would not stitch. Without this
                // test a ProRes row could resolve to a same-dimension HEVC
                // format — and picking base and burst formats on two axes gives
                // that far more chances to happen.
                let subType = CMFormatDescriptionGetMediaSubType(format.formatDescription)
                let codecMatches = Self.proResFourCCs.contains(subType) == resolution.isProRes
                return dims.width == resolution.width
                    && dims.height == resolution.height
                    && codecMatches
                    && stabilizationMatches
                    && (stills || takesRate(format))
            }
            .map { format in
                (format: format, photoDimensions: bestPhotoDimensions(for: format, preferred: resolution))
            }
            .sorted { first, second in
                // Stills take any rate, but one that runs the asked rate
                // still wins — the viewfinder is what the rate is for.
                if stills {
                    let firstTakes = takesRate(first.format)
                    let secondTakes = takesRate(second.format)
                    if firstTakes != secondTakes {
                        return firstTakes
                    }
                }
                // Ramp runs first prefer a format that carries BOTH of the
                // run's rates: base and burst queries then resolve to the
                // same format, the segment switch collapses to a frame-
                // duration change, and every segment shares one
                // stabilization mode and one pipeline. Ranked above the
                // stabilization score — one consistent format beats a
                // fancier mode on only some segments. Outside a ramp run
                // the list is empty and this key is inert.
                if !sequenceSharedRampRates.isEmpty {
                    let firstShared = formatSupportsRates(first.format, sequenceSharedRampRates)
                    let secondShared = formatSupportsRates(second.format, sequenceSharedRampRates)
                    if firstShared != secondShared {
                        return firstShared
                    }
                }
                #if os(iOS)
                // With Capture Flat on, a Log-capable format outranks
                // everything below: several formats can share one
                // resolution + rate and differ only in offering Apple Log,
                // and nothing else in this sort knows Log exists — so the
                // pick could land on a Log-less sibling and the colour
                // space would silently stay sRGB (which it did: 2026-08-14,
                // a 4K·10 Capture Flat shoot came out bt709). An explicit
                // user intent, so ranked above the stabilization tiebreak.
                if #available(iOS 17.2, *), appleLogEnabled {
                    let firstLog = first.format.supportedColorSpaces.contains(.appleLog)
                    let secondLog = second.format.supportedColorSpaces.contains(.appleLog)
                    if firstLog != secondLog {
                        return firstLog
                    }
                }
                let firstStabilization = stabilizationSortScore(for: first.format)
                let secondStabilization = stabilizationSortScore(for: second.format)
                if firstStabilization != secondStabilization {
                    return firstStabilization > secondStabilization
                }
                #endif
                let firstPixels = first.photoDimensions.map(photoPixelCount) ?? 0
                let secondPixels = second.photoDimensions.map(photoPixelCount) ?? 0
                return firstPixels > secondPixels
            }
            .first
    }

    /// Why `captureFormatMatch` found nothing, rule by rule — the line a
    /// silent miss never had.
    private func formatMissReason(
        on device: AVCaptureDevice, resolution: CaptureResolution, fps: Int, stills: Bool
    ) -> String {
        let sized = device.formats.filter { format in
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return dims.width == resolution.width && dims.height == resolution.height
        }
        guard !sized.isEmpty else { return "no format at that size" }
        let fed = sized.filter { Self.format($0, on: device, feeds: Self.outputsNeeded(stills: stills)) }
        let zoomNeeded = stills ? stopZoomNeeded(on: device) : nil
        let zooming = fed.filter { Self.format($0, reaches: zoomNeeded) }
        let coded = zooming.filter {
            Self.proResFourCCs.contains(CMFormatDescriptionGetMediaSubType($0.formatDescription)) == resolution.isProRes
        }
        let rated = coded.filter { format in
            format.videoSupportedFrameRateRanges.contains { Self.supportsFrameRate(Double(fps), in: $0) }
        }
        let reason = "\(sized.count) at that size, \(fed.count) feed the \(stills ? "photo output and blend tap" : "movie output")"
            + (zoomNeeded.map { ", \(zooming.count) zoom to \(String(format: "%.2f", $0))" } ?? "")
            + ", \(coded.count) in its codec, \(rated.count) take \(fps) fps"
        #if os(iOS)
        let stabilized = coded.filter { stabilizationMode(for: $0) != nil }
        return reason + ", \(stabilized.count) stabilize (stabilization \(videoStabilizationRequested ? "asked" : "off"))"
        #else
        return reason
        #endif
    }

    /// The stills size to fall back to when the chosen one is not on the
    /// session's camera: the largest smaller size of about the same shape
    /// (4224×3024 → 4032×3024), else the largest smaller size of any shape.
    /// Never the chosen size itself, so `applyCaptureFormat` cannot recurse
    /// on it; nil when nothing smaller exists.
    private func stillsFallback(on device: AVCaptureDevice, for resolution: CaptureResolution) -> CaptureResolution? {
        let outputs = Self.outputsNeeded(stills: true)
        let offered = Set(device.formats.compactMap { format -> StillsSizing.Size? in
            guard !Self.proResFourCCs.contains(CMFormatDescriptionGetMediaSubType(format.formatDescription)),
                  Self.format(format, on: device, feeds: outputs)
            else { return nil }
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            return StillsSizing.Size(width: Int(dims.width), height: Int(dims.height))
        })
        // The rule is the Kit's, tested there (StillsSizingTests).
        return StillsSizing.substitute(for: Self.stillsSize(resolution), among: Array(offered))
            .map { CaptureResolution(width: Int32($0.width), height: Int32($0.height)) }
    }

    private func formatSupportsRates(_ format: AVCaptureDevice.Format, _ rates: [Int]) -> Bool {
        rates.allSatisfy { fps in
            format.videoSupportedFrameRateRanges.contains { range in
                Self.supportsFrameRate(Double(fps), in: range)
            }
        }
    }

    private func bestPhotoDimensions(
        for format: AVCaptureDevice.Format,
        preferred resolution: CaptureResolution
    ) -> CMVideoDimensions? {
        let dimensions = format.supportedMaxPhotoDimensions
        if let exact = dimensions.first(where: {
            $0.width == resolution.width && $0.height == resolution.height
        }) {
            return exact
        }
        return dimensions
            .filter { photoPixelCount($0) <= resolution.pixelCount }
            .sorted { photoPixelCount($0) > photoPixelCount($1) }
            .first ?? dimensions.sorted { photoPixelCount($0) < photoPixelCount($1) }.first
    }

    private func photoPixelCount(_ dimensions: CMVideoDimensions) -> Int64 {
        Int64(dimensions.width) * Int64(dimensions.height)
    }

    private func sameDimensions(_ lhs: CMVideoDimensions, _ rhs: CMVideoDimensions) -> Bool {
        lhs.width == rhs.width && lhs.height == rhs.height
    }

    private func currentFPS(for device: AVCaptureDevice) -> Int {
        let frameDuration = device.activeVideoMinFrameDuration
        if frameDuration.seconds > 0 {
            return Int((1.0 / frameDuration.seconds).rounded())
        }
        return selectedFrameRate
    }

    private func publishFormat() {
        guard let device = videoDevice else { return }
        let dims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        let fps = currentFPS(for: device)
        let stabilizationStatus: String
        if let connection = movieOutput.connection(with: .video) {
            #if os(iOS)
            stabilizationStatus = videoStabilizationStatusDescription(
                preferred: connection.preferredVideoStabilizationMode,
                active: connection.activeVideoStabilizationMode
            )
            #else
            _ = connection
            stabilizationStatus = "Stabilization Off"
            #endif
        } else {
            stabilizationStatus = videoStabilizationRequested ? "Stabilization Auto" : "Stabilization Off"
        }
        let line = "Capture \(dims.width)×\(dims.height) @ \(fps) fps · \(stabilizationStatus)"
        let preview = CaptureResolution(width: dims.width, height: dims.height)
        // Every reconfiguration lands here, so this is the one honest place to
        // log what the camera is actually set to — from the device's active
        // format, not from what was requested. The logger drops repeats (a
        // burst re-publishes the same format on every segment switch).
        let subType = CMFormatDescriptionGetMediaSubType(device.activeFormat.formatDescription)
        CaptureSessionLogger.shared.logFormatChange(CaptureSessionLogger.FormatSnapshot(
            width: Int(dims.width),
            height: Int(dims.height),
            fps: fps,
            codec: Self.proResFourCCs.contains(subType) ? "ProRes" : "H.264/HEVC",
            stabilization: stabilizationStatus,
            appleLog: activeColorSpaceIsAppleLog(device),
            lens: selectedStop?.chipLabel,
            mode: loggedCaptureMode))
        // Device-wide Log capability, computed here because every
        // reconfiguration funnels through publishFormat — including the first
        // one, which is what makes the answer available to a capture screen
        // that asked too early on appear (the launch race this replaces a
        // computed property to fix).
        var supportsLog = false
        #if os(iOS)
        if #available(iOS 17.2, *) {
            supportsLog = device.formats.contains {
                $0.supportedColorSpaces.contains(.appleLog)
            }
        }
        #endif
        DispatchQueue.main.async {
            self.videoStabilizationStatus = stabilizationStatus
            self.activeFormatDescription = line
            if self.previewDimensions != preview {
                self.previewDimensions = preview
            }
            if self.supportsAppleLog != supportsLog {
                self.supportsAppleLog = supportsLog
            }
        }
    }

    /// Whether the camera is actually shooting Apple Log right now. Asked of
    /// the device rather than of `appleLogEnabled`: a format without Log
    /// support silently stays sRGB, and the log should record what happened.
    private func activeColorSpaceIsAppleLog(_ device: AVCaptureDevice) -> Bool {
        #if os(iOS)
        if #available(iOS 17.2, *) {
            return device.activeColorSpace == .appleLog
        }
        #endif
        return false
    }

    /// Turn the movie and photo output connections to the rotation
    /// coordinator's capture angle so recordings and stills are written the
    /// right way up, and set stabilization. Called once when the capture
    /// screen appears — the connection + stabilization pass is safe before
    /// capture starts, but stalled the live source when driven per rotation
    /// (a7bab45). Mid-session rotations only move the cached angle (see
    /// `rotation.onChange`); each capture run re-asserts its output
    /// connection from the cache at start.
    func prepareOutputRotation() {
        #if os(iOS)
        rotation.refresh()
        let angle = rotation.angles.capture
        latestCaptureAngle = angle
        LLog("prepareOutputRotation(\(Int(angle))°) [outputs+stabilization]")
        #endif
        sessionQueue.async {
            #if os(iOS)
            CaptureRotation.apply(angle, to: self.movieOutput.connection(with: .video))
            CaptureRotation.apply(angle, to: self.photoOutput.connection(with: .video))
            #endif
            self.applyVideoStabilization()
        }
    }

    #if os(iOS)
    /// The orientation to bake into recordings/stills right now. Returns the
    /// cached capture angle as a pose (moved on the main thread whenever the
    /// rotation coordinator's capture angle changes) rather than reading the
    /// tracker or UIKit — this is called from `sessionQueue`, where both are
    /// off limits.
    private func captureOrientation() -> AVCaptureVideoOrientation {
        latestCaptureOrientation
    }

    /// The pose a frame captured right now would be tagged with.
    ///
    /// A preview pixel buffer always arrives in the sensor's own landscape
    /// regardless of how the phone is held, so anything that shows one — the
    /// Watch framing preview — has to rotate it by this or it will show a
    /// portrait shot lying on its side.
    var currentCaptureOrientation: AVCaptureVideoOrientation {
        latestCaptureOrientation
    }
    #endif

    #if os(iOS)
    private func stabilizationMode(for format: AVCaptureDevice.Format) -> AVCaptureVideoStabilizationMode? {
        if format.isVideoStabilizationModeSupported(.cinematic) {
            return .cinematic
        }
        if format.isVideoStabilizationModeSupported(.standard) {
            return .standard
        }
        return nil
    }

    private func stabilizationSortScore(for format: AVCaptureDevice.Format) -> Int {
        switch stabilizationMode(for: format) {
        case .cinematic:
            return 2
        case .standard:
            return 1
        default:
            return 0
        }
    }
    #endif

    /// Whether the camera in the session offers stabilization on *any* of its
    /// formats. Asked of the whole format list rather than the active one:
    /// the toggle's job is to steer which format gets picked, so a camera that
    /// can stabilize at 1080p but not 4K still has a live toggle.
    /// sessionQueue-confined.
    private func publishStabilizationSupport() {
        #if os(iOS)
        let supported = videoDevice.map { device in
            device.formats.contains { stabilizationMode(for: $0) != nil }
        } ?? false
        #else
        let supported = false
        #endif
        DispatchQueue.main.async {
            if self.supportsVideoStabilization != supported {
                self.supportsVideoStabilization = supported
            }
        }
    }

    private func applyVideoStabilization() {
        publishStabilizationSupport()
        #if os(iOS)
        guard let connection = movieOutput.connection(with: .video) else { return }

        let activeFormat = videoDevice?.activeFormat
        let activeFormatSupportsStabilization = activeFormat.flatMap { stabilizationMode(for: $0) } != nil
        if videoStabilizationRequested,
           connection.isVideoStabilizationSupported,
           activeFormatSupportsStabilization {
            connection.preferredVideoStabilizationMode = .auto
        } else {
            connection.preferredVideoStabilizationMode = .off
        }

        let status = videoStabilizationStatusDescription(
            preferred: connection.preferredVideoStabilizationMode,
            active: connection.activeVideoStabilizationMode
        )
        DispatchQueue.main.async {
            self.videoStabilizationStatus = status
        }
        #else
        DispatchQueue.main.async {
            self.videoStabilizationStatus = "Stabilization Off"
        }
        #endif
    }

    #if os(iOS)
    private func videoStabilizationStatusDescription(
        preferred: AVCaptureVideoStabilizationMode,
        active: AVCaptureVideoStabilizationMode
    ) -> String {
        guard preferred != .off else { return "Stabilization Off" }

        switch active {
        case .cinematic:
            return "Stabilization Cinematic"
        case .standard:
            return "Stabilization Standard"
        default:
            return "Stabilization Auto"
        }
    }
    #endif

    // MARK: - Manual exposure & focus

    /// Freeze exposure, focus and white balance at their current auto values.
    /// Focus only — the Holy Grail lock. Locking exposure is what a ramping
    /// shoot must never do (the ramp *is* the exposure), but focus hunting
    /// mid-shoot is exactly as ruinous here as anywhere else, so the lock
    /// button keeps its job and drops the half that doesn't apply. White
    /// balance is locked with it: a ramp that walks into dusk under auto WB
    /// writes its own colour flicker.
    func toggleFocusLock() {
        sessionQueue.async {
            guard let device = self.videoDevice else { return }
            let wantsLock = !self.focusLocked
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                if wantsLock {
                    if device.isFocusModeSupported(.locked) { device.focusMode = .locked }
                    if device.isWhiteBalanceModeSupported(.locked) { device.whiteBalanceMode = .locked }
                    #if os(iOS)
                    let lens = device.lensPosition
                    self.rememberLensPosition(lens, on: device)
                    DispatchQueue.main.async { self.lockedLensPosition = lens }
                    #endif
                } else {
                    if !self.retainFocusIfCapturing(),
                       device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                    if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                        device.whiteBalanceMode = .continuousAutoWhiteBalance
                    }
                }
            } catch {
                LLog("focus lock: lockForConfiguration failed — \(error.localizedDescription)")
                return
            }
            self.focusLocked = wantsLock
            // Unlocking is the user asking for the camera back, which includes
            // giving up a tapped subject and a hand-driven lens — otherwise the
            // button would report "auto" over a lens still pinned to a point or
            // a position they can't see.
            if !wantsLock {
                self.manualLensHeld = false
                self.clearTapFocus()
            }
            CaptureSessionLogger.shared.log(
                wantsLock ? "focus_lock" : "focus_unlock", [:])
            self.publishFocusHold()
            DispatchQueue.main.async { self.isFocusLocked = wantsLock }
        }
    }

    func lockExposureAndFocus() {
        sessionQueue.async {
            guard let device = self.videoDevice else { return }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                #if os(iOS)
                let format = device.activeFormat
                let iso = min(max(device.iso, format.minISO), format.maxISO)
                let duration = device.exposureDuration
                let lens = device.lensPosition
                if let refusal = self.writeCustomExposure(on: device, duration: duration, iso: iso).refusal {
                    // The lock still holds: AE's own lock keeps the exposure
                    // where it is, only without numbers the readout can name.
                    LLog("exposure lock: custom exposure refused — \(refusal) — locking AE instead")
                    if device.isExposureModeSupported(.locked) {
                        device.exposureMode = .locked
                    }
                }
                #else
                if device.isExposureModeSupported(.locked) {
                    device.exposureMode = .locked
                }
                #endif
                if device.isFocusModeSupported(.locked) {
                    device.focusMode = .locked
                }
                if device.isWhiteBalanceModeSupported(.locked) {
                    device.whiteBalanceMode = .locked
                }
                self.exposureLocked = true
                // This lock really did stop the lens (above), so it owns focus
                // until the matching unlock — unlike the brightness slider,
                // which sets `exposureLocked` and nothing else.
                self.exposureLockHoldsFocus = device.isFocusModeSupported(.locked)
                self.publishFocusHold()
                #if os(iOS)
                CaptureSessionLogger.shared.log("exposure_lock", [
                    "iso": iso,
                    "shutterSeconds": duration.seconds,
                    "shutterLabel": "1/\(Int((1 / max(duration.seconds, 0.000001)).rounded()))",
                    "lensPosition": lens,
                ])
                self.lockedISOValue = iso
                self.lockedShutterValue = duration.seconds
                self.rememberLensPosition(lens, on: device)
                // Re-anchor the brightness slider on every fresh lock.
                self.anchorISOValue = iso
                self.anchorShutterValue = duration.seconds
                let minISO = format.minISO
                let maxISO = format.maxISO
                DispatchQueue.main.async {
                    self.isExposureLocked = true
                    self.lockedISO = iso
                    self.lockedShutterSeconds = duration.seconds
                    self.lockedLensPosition = lens
                    self.isoRange = minISO...maxISO
                }
                #else
                // The Mac locks by mode, not by custom ISO/shutter values —
                // there are none to record.
                CaptureSessionLogger.shared.log("exposure_lock", ["mode": "locked"])
                DispatchQueue.main.async {
                    self.isExposureLocked = true
                }
                #endif
            } catch { LLog("camera: \(#function) could not lock the device — \(error.localizedDescription)") }
        }
    }

    /// Return exposure, focus and white balance to their continuous-auto modes.
    func unlockExposureAndFocus() {
        sessionQueue.async {
            guard let device = self.videoDevice else { return }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
                if !self.retainFocusIfCapturing(),
                   device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
                if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                    device.whiteBalanceMode = .continuousAutoWhiteBalance
                }
                self.exposureLocked = false
                self.exposureLockHoldsFocus = false
                self.manualLensHeld = false
                // This already put the lens back on continuous auto above, so
                // the pin is dropped without a second write.
                self.clearTapFocus()
                CaptureSessionLogger.shared.log("exposure_unlock")
                self.publishFocusHold()
                DispatchQueue.main.async {
                    self.isExposureLocked = false
                }
            } catch { LLog("camera: \(#function) could not lock the device — \(error.localizedDescription)") }
        }
    }

    /// Adjust ISO while holding the current shutter, keeping the lock asserted.
    func setISO(_ iso: Float) {
        #if os(iOS)
        sessionQueue.async {
            guard let device = self.videoDevice,
                  device.isExposureModeSupported(.custom) else { return }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                let format = device.activeFormat
                let clamped = min(max(iso, format.minISO), format.maxISO)
                let duration = device.exposureDuration
                if let refusal = self.writeCustomExposure(on: device, duration: duration, iso: clamped).refusal {
                    LLog("setISO: refused — \(refusal)")
                    return
                }
                self.exposureLocked = true
                self.lockedISOValue = clamped
                self.lockedShutterValue = duration.seconds
                DispatchQueue.main.async {
                    self.isExposureLocked = true
                    self.lockedISO = clamped
                    self.lockedShutterSeconds = duration.seconds
                }
            } catch { LLog("camera: \(#function) could not lock the device — \(error.localizedDescription)") }
        }
        #else
        _ = iso
        #endif
    }

    /// Move exposure a number of stops either side of the value the lock froze
    /// at — positive brightens, negative darkens. The gain is spent on ISO
    /// first (it costs no motion blur and no frame pacing) and only the
    /// remainder on shutter duration, so the control still travels when ISO is
    /// already pinned: the daylight case, where the lock lands on the sensor's
    /// minimum ISO and ISO alone could only ever brighten.
    func setExposureOffset(stops: Float) {
        #if os(iOS)
        sessionQueue.async {
            guard let device = self.videoDevice,
                  device.isExposureModeSupported(.custom) else { return }
            // A lock taken before this build (or a stale anchor) falls back to
            // wherever the device is now, so the slider is never dead.
            let anchorISO = self.anchorISOValue > 0 ? self.anchorISOValue : device.iso
            let anchorSeconds = self.anchorShutterValue > 0
                ? self.anchorShutterValue
                : device.exposureDuration.seconds
            guard anchorISO > 0, anchorSeconds > 0 else { return }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                let format = device.activeFormat
                let gain = pow(2.0, Double(stops))
                let wantedISO = Double(anchorISO) * gain
                let iso = min(max(Float(wantedISO), format.minISO), format.maxISO)
                // Whatever the ISO clamp couldn't deliver goes to the shutter.
                let remaining = wantedISO / Double(iso)
                // Same frame-interval clamp `reassertExposureLock` applies: a
                // shutter longer than the frame duration drags the delivered
                // rate below the requested fps.
                var maxSeconds = format.maxExposureDuration.seconds
                let frameDuration = device.activeVideoMaxFrameDuration
                if frameDuration.isValid, frameDuration.seconds > 0 {
                    maxSeconds = min(maxSeconds, frameDuration.seconds)
                }
                let seconds = min(
                    max(anchorSeconds * remaining, format.minExposureDuration.seconds),
                    maxSeconds
                )
                let duration = CMTimeMakeWithSeconds(seconds, preferredTimescale: 1_000_000)
                if let refusal = self.writeCustomExposure(on: device, duration: duration, iso: iso).refusal {
                    LLog("exposure offset: refused — \(refusal)")
                    return
                }
                self.exposureLocked = true
                self.lockedISOValue = iso
                self.lockedShutterValue = seconds
                DispatchQueue.main.async {
                    self.isExposureLocked = true
                    self.lockedISO = iso
                    self.lockedShutterSeconds = seconds
                }
            } catch { LLog("camera: \(#function) could not lock the device — \(error.localizedDescription)") }
        }
        #else
        _ = stops
        #endif
    }

    // MARK: - Photo manual exposure (M)

    /// True while M currently owns the physical-device swap below — set by
    /// `setManualExposureDeviceNeeded`, read by `restoreOpticsInputIfNeeded`
    /// so DNG's own disarm doesn't hand the lens back to the virtual device
    /// out from under an exposure the user is actively dialling in.
    /// sessionQueue-confined.
    private var manualExposureWantsPhysicalDevice = false

    /// sessionQueue-confined. Recomputes `supportsManualExposure` from
    /// whatever `deriveStops()` just settled on: true if the active device
    /// already takes `.custom`, or — the common case, an idle virtual
    /// multi-cam device — if its physical constituent for this stop would.
    /// Photo's M must not depend on the output format being DNG just
    /// because DNG happens to already run on that same physical device.
    private func publishManualExposureSupport() {
        let supported: Bool
        if let device = videoDevice, device.isExposureModeSupported(.custom) {
            supported = true
        } else if let stop = currentStop, let physical = physicalDevice(for: stop) {
            supported = physical.isExposureModeSupported(.custom)
        } else {
            supported = false
        }
        DispatchQueue.main.async {
            if self.supportsManualExposure != supported { self.supportsManualExposure = supported }
        }
    }

    /// Called whenever Photo's M toggles. Unlike `armPhotoAspectPreview`,
    /// this never touches the session preset or requires Bayer RAW support
    /// — a JPEG shoot keeps its normal framing; only the underlying device
    /// (and with it, the smooth cross-lens zoom the virtual device gives)
    /// changes while M is on.
    func setManualExposureDeviceNeeded(_ needed: Bool) {
        #if os(iOS)
        sessionQueue.async {
            self.manualExposureWantsPhysicalDevice = needed
            if needed {
                self.armPhysicalDeviceForManualExposure()
            } else {
                self.restoreOpticsInputIfNeeded()
                self.deriveStops()
            }
        }
        #endif
    }

    #if os(iOS)
    /// sessionQueue-confined: swap the session input to the nearest optical
    /// stop's physical constituent, the same swap `armPhotoAspectPreview`
    /// makes for DNG — but alone, since M needs none of DNG's other side
    /// effects. A no-op if the device is already physical (DNG got there
    /// first, or single-camera hardware never left it).
    private func armPhysicalDeviceForManualExposure() {
        guard let optics = opticsDevice, videoDevice === optics, optics.isVirtualDevice else {
            publishManualExposureSupport()
            return
        }
        // Same optical-only snap DNG makes, and for a related reason: once
        // `physicalWorldActive`, `selectPhysicalStop` refuses any non-
        // optical stop outright (digital zoom lives on `videoZoomFactor`
        // within ONE physical device, and switching devices for a crop
        // makes no sense) — `deriveStops()` mirrors this by filtering the
        // offered stops to optical-only while `manualExposureWantsPhysicalDevice`
        // is set, so the picker never offers a stop that would silently
        // refuse. Snapping here keeps the arm and the offered list honest
        // with each other from the first frame.
        guard let target = nearestOpticalStop(to: currentStop),
              let device = physicalDevice(for: target),
              let input = try? AVCaptureDeviceInput(device: device) else {
            publishManualExposureSupport()
            return
        }
        beginLensCover()
        session.beginConfiguration()
        if let videoInput { session.removeInput(videoInput) }
        if session.canAddInput(input) {
            session.addInput(input)
            videoInput = input
            videoDevice = device
        }
        session.commitConfiguration()
        currentStop = target
        deriveStops()
        endLensCoverAfterSettle()
    }
    #endif

    /// The active format's real shutter-duration envelope, in seconds — the
    /// SHUTTER wheel's detents are clamped to this, since a device's real
    /// range can be narrower than the full third-stop list. `Format`'s
    /// exposure-duration properties don't exist in the macOS AVFoundation at
    /// all (a compile-time unavailability, not just an unsupported mode), so
    /// the fallback branch there isn't a "camera refused" case — there is no
    /// API to ask.
    var manualExposureDurationRange: ClosedRange<Double> {
        let fallback = ManualExposureDetents.shutterSeconds.first!...ManualExposureDetents.shutterSeconds.last!
        #if os(iOS)
        guard let format = videoDevice?.activeFormat else { return fallback }
        let lo = format.minExposureDuration.seconds
        let hi = format.maxExposureDuration.seconds
        guard lo.isFinite, hi.isFinite, lo > 0, lo < hi else { return fallback }
        return lo...hi
        #else
        return fallback
        #endif
    }

    /// The active format's real ISO envelope, mirroring the shutter range
    /// above (kept separate from the older `isoRange`, which only refreshes
    /// on an AE/AF lock — M needs real bounds before any lock ever happens).
    var manualExposureISORange: ClosedRange<Float> {
        let fallback = ManualExposureDetents.iso.first!...ManualExposureDetents.iso.last!
        #if os(iOS)
        guard let format = videoDevice?.activeFormat, format.minISO < format.maxISO else { return fallback }
        return format.minISO...format.maxISO
        #else
        return fallback
        #endif
    }

    /// A synchronous read of whatever AE currently reads — not the frozen
    /// `lockedISO`/`lockedShutterSeconds` publishers, which belong to the
    /// older AE/AF-lock feature. Used once, to seed the manual wheels the
    /// instant M is tapped on, so the picture doesn't jump.
    func currentAutoExposure() -> (shutter: Double, iso: Float)? {
        #if os(iOS)
        guard let device = videoDevice else { return nil }
        let seconds = device.exposureDuration.seconds
        let iso = device.iso
        guard seconds > 0, seconds.isFinite, iso > 0 else { return nil }
        return (seconds, iso)
        #else
        return nil
        #endif
    }

    private enum ManualExposureFreeParameter { case shutter, iso }
    private var manualExposureServoTimer: Timer?
    private var manualExposureFreeParameter: ManualExposureFreeParameter?
    private var manualExposurePinnedShutter: Double?
    private var manualExposurePinnedISO: Float?

    /// Photo mode's manual exposure. Either side may be `nil` to mean "hand
    /// this parameter back to AE" — approximated by a light live servo
    /// (below) since `.custom` mode fixes BOTH parameters and nothing
    /// auto-tracks on its own once you're in it, regardless of which
    /// sentinel you pass. `nil` on both sides is full auto and never enters
    /// `.custom` at all.
    func setPhotoManualExposure(shutterSeconds: Double?, iso: Float?) {
        #if os(iOS)
        guard shutterSeconds != nil || iso != nil else {
            exitPhotoManualExposure()
            return
        }
        if let shutterSeconds, let iso {
            stopManualExposureServo()
            sessionQueue.async {
                guard let device = self.videoDevice, device.isExposureModeSupported(.custom) else { return }
                self.writeManualExposure(device: device, shutterSeconds: shutterSeconds, iso: iso)
            }
            return
        }
        // Exactly one side is nil ("A"): pin the other, seed the free side
        // from the device's own current reading so the picture doesn't
        // jump, then let the servo carry it from there.
        sessionQueue.async {
            guard let device = self.videoDevice, device.isExposureModeSupported(.custom) else { return }
            let seededShutter = shutterSeconds ?? device.exposureDuration.seconds
            let seededISO = iso ?? device.iso
            self.writeManualExposure(device: device, shutterSeconds: seededShutter, iso: seededISO)
            DispatchQueue.main.async {
                if shutterSeconds == nil {
                    self.manualExposurePinnedISO = seededISO
                    self.manualExposurePinnedShutter = nil
                    self.startManualExposureServo(freeParameter: .shutter)
                } else {
                    self.manualExposurePinnedShutter = seededShutter
                    self.manualExposurePinnedISO = nil
                    self.startManualExposureServo(freeParameter: .iso)
                }
            }
        }
        #else
        _ = shutterSeconds
        _ = iso
        #endif
    }

    /// Leaves Photo manual exposure: stops the servo and returns the device
    /// to continuous AE. Safe to call whether or not manual was ever
    /// entered (mode switch away from Photo, or the capture screen closing).
    func exitPhotoManualExposure() {
        stopManualExposureServo()
        sessionQueue.async {
            guard let device = self.videoDevice else { return }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
            } catch { LLog("camera: \(#function) could not lock the device — \(error.localizedDescription)") }
        }
    }

    #if os(iOS)
    private func startManualExposureServo(freeParameter: ManualExposureFreeParameter) {
        manualExposureFreeParameter = freeParameter
        manualExposureServoTimer?.invalidate()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.tickManualExposureServo()
        }
        RunLoop.main.add(timer, forMode: .common)
        manualExposureServoTimer = timer
    }
    #endif

    private func stopManualExposureServo() {
        manualExposureServoTimer?.invalidate()
        manualExposureServoTimer = nil
        manualExposureFreeParameter = nil
        manualExposurePinnedShutter = nil
        manualExposurePinnedISO = nil
    }

    /// One ~4 Hz nudge of whichever parameter is on `A`, gain-limited to
    /// ±1/3 stop per tick — the same ceiling `HolyGrailRampEngine.gatedStep`
    /// already proved stable against oscillation, here applied to a single
    /// already-known parameter instead of a two-parameter ramp target. A
    /// small dead zone skips the write entirely once the offset is within
    /// metering noise, so a settled scene doesn't chatter at 4 Hz forever.
    private static let manualExposureServoStopsPerTick = 1.0 / 3.0
    private static let manualExposureServoDeadZoneStops = 0.02

    #if os(iOS)
    private func tickManualExposureServo() {
        // Read the pinned/free state here, on the same (main) thread every
        // write to it happens on, and hand the *values* across to
        // sessionQueue — not `self` property access from inside the closure,
        // which would read `manualExposurePinnedISO`/`manualExposurePinnedShutter`
        // from a queue that never writes them, the one cross-queue access
        // this file is otherwise careful to avoid (see the "sessionQueue-
        // confined" properties elsewhere in this class).
        guard let free = manualExposureFreeParameter else { return }
        let pinnedISO = manualExposurePinnedISO
        let pinnedShutter = manualExposurePinnedShutter
        sessionQueue.async {
            guard let device = self.videoDevice, device.isExposureModeSupported(.custom) else { return }
            // `exposureTargetOffset` is positive when the frame is BRIGHTER
            // than target (HolyGrailRampEngine.sceneEV100's doc comment,
            // proven on real shoots) — so the correction is the opposite
            // sign: brighter-than-target needs LESS exposure, darker needs
            // MORE. Applying the raw offset directly (the bug this replaced)
            // pushed exposure further whichever way it already was off —
            // positive feedback instead of negative, confirmed runaway on a
            // real iPad (2026-09-07, pinning ISO to 32 with shutter free).
            let rawOffset = Double(device.exposureTargetOffset)
            guard rawOffset.isFinite else { return }
            let correction = -rawOffset
            let step = min(max(correction, -Self.manualExposureServoStopsPerTick), Self.manualExposureServoStopsPerTick)
            guard abs(step) > Self.manualExposureServoDeadZoneStops else { return }
            let gain = pow(2.0, step)
            switch free {
            case .shutter:
                let iso = pinnedISO ?? device.iso
                let seconds = device.exposureDuration.seconds * gain
                self.writeManualExposure(device: device, shutterSeconds: seconds, iso: iso)
            case .iso:
                let seconds = pinnedShutter ?? device.exposureDuration.seconds
                let iso = device.iso * Float(gain)
                self.writeManualExposure(device: device, shutterSeconds: seconds, iso: iso)
            }
        }
    }

    /// The one write every manual-exposure call site shares — see
    /// `writeCustomExposure` for the clamp and the refusal check. sessionQueue.
    private func writeManualExposure(device: AVCaptureDevice, shutterSeconds: Double, iso: Float) {
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            let duration = CMTimeMakeWithSeconds(shutterSeconds, preferredTimescale: 1_000_000)
            if let refusal = writeCustomExposure(on: device, duration: duration, iso: iso).refusal {
                LLog("manual exposure: refused — \(refusal)")
            }
        } catch { LLog("camera: \(#function) could not lock the device — \(error.localizedDescription)") }
    }

    // MARK: - Custom exposure writes

    /// Why a custom-exposure write did or did not reach the camera.
    enum CustomExposureWriteOutcome: Equatable {
        /// Written. `lensAperture` is the f-number the write locked a
        /// variable-aperture lens at (iOS 27); nil on a fixed lens.
        case applied(lensAperture: Float?)
        /// Not written: the format would have refused it, and why.
        case rejected(String)

        var refusal: String? {
            if case .rejected(let reason) = self { return reason }
            return nil
        }
    }

    /// The f-number a custom exposure locks `format`'s lens at when that lens
    /// can move (`CaptureAperturePolicy`), nil for a fixed one — which takes
    /// `AVCaptureDevice.currentLensAperture` instead. iOS 27 is the first SDK
    /// with a movable aperture; earlier systems have nothing to lock.
    private func lockedLensAperture(for format: AVCaptureDevice.Format) -> Float? {
        guard #available(iOS 27, *) else { return nil }
        return CaptureAperturePolicy.lockedFNumber(
            minimum: format.minLensAperture, maximum: format.maxLensAperture,
            recommended: format.recommendedLensApertureStops)
    }

    /// The one `setExposureModeCustom` call in the app. Runs inside the
    /// caller's `lockForConfiguration` scope, sessionQueue. Never raises:
    ///
    /// - Duration and ISO are clamped through the ACTIVE format every time —
    ///   an out-of-range value is an uncatchable ObjC exception, not a Swift
    ///   error (the iPad bracket trap, CLAUDE.md), and a device's real
    ///   envelope can be narrower than any detent table.
    /// - On iOS 27 the exact triple is put to the format first
    ///   (`supportsExposureModeCustom(lensAperture:duration:iso:)`), because
    ///   the setter now validates it and aborts the process on a refusal.
    ///   The one that took the iPhone 18 Pro down on 2026-09-21: a fully
    ///   locked custom exposure — which is what the two-argument call now
    ///   means, aperture held at "current" — is refused on every VIRTUAL
    ///   device (dual, dual-wide, triple camera) by
    ///   `-[AVCaptureDeviceFormat _checkCustomExposureModeWithLensAperture:
    ///   duration:ISO:entryPoint:]`, while `isExposureModeSupported(.custom)`
    ///   keeps answering true there. Physical constituents pass, which is why
    ///   the DNG pipeline and Photo's M — both already on a physical lens —
    ///   never saw it (docs/fieldtests/2026-09-21-ios27-virtual-device-custom-
    ///   exposure.md). A refusal comes back as `.rejected` with the facts.
    /// - A variable-aperture lens is locked at the policy f-number; a fixed
    ///   one keeps its own (a numeric value there is itself a refusal).
    @discardableResult
    private func writeCustomExposure(
        on device: AVCaptureDevice, duration requested: CMTime, iso requestedISO: Float,
        completionHandler: ((CMTime) -> Void)? = nil
    ) -> CustomExposureWriteOutcome {
        guard device.isExposureModeSupported(.custom) else {
            return .rejected("this camera does not accept a custom exposure right now"
                             + " · \(exposureDeviceFacts(device))")
        }
        let format = device.activeFormat
        guard requestedISO.isFinite, requested.isValid, requested.seconds.isFinite else {
            return .rejected(String(format: "not a number (%.4fs ISO %.0f)",
                                    requested.seconds, Double(requestedISO)))
        }
        let iso = min(max(requestedISO, format.minISO), format.maxISO)
        var duration = requested
        if CMTimeCompare(duration, format.minExposureDuration) < 0 {
            duration = format.minExposureDuration
        }
        if CMTimeCompare(duration, format.maxExposureDuration) > 0 {
            duration = format.maxExposureDuration
        }
        if #available(iOS 27, *) {
            let locked = lockedLensAperture(for: format)
            let aperture = locked ?? AVCaptureDevice.currentLensAperture
            guard format.supportsExposureModeCustom(lensAperture: aperture, duration: duration, iso: iso) else {
                let dims = format.formatDescription.dimensions
                let apertureLabel = locked.map { String(format: "f/%.2f", $0) } ?? "the lens's own aperture"
                return .rejected(String(
                    format: "the format refuses a locked custom exposure (%.4fs ISO %.0f at %@)"
                        + " · %@ · format %d×%d exp %.5f–%.4fs ISO %.0f–%.0f aperture f/%.2f–f/%.2f",
                    duration.seconds, Double(iso), apertureLabel, exposureDeviceFacts(device),
                    Int(dims.width), Int(dims.height),
                    format.minExposureDuration.seconds, format.maxExposureDuration.seconds,
                    Double(format.minISO), Double(format.maxISO),
                    Double(format.minLensAperture), Double(format.maxLensAperture)))
            }
            device.setExposureModeCustom(
                lensAperture: aperture, duration: duration, iso: iso,
                completionHandler: completionHandler)
            return .applied(lensAperture: locked)
        } else {
            device.setExposureModeCustom(duration: duration, iso: iso, completionHandler: completionHandler)
            return .applied(lensAperture: nil)
        }
    }

    /// What the camera is, for a refusal line: the facts the 2026-08-27
    /// hypothesis ("a virtual device with switching unlocked refuses
    /// `.custom`") could have been tested against, had they been recorded
    /// anywhere a project carries — and the ones that named the 2026-09-21
    /// cause once they were.
    private func exposureDeviceFacts(_ device: AVCaptureDevice) -> String {
        var parts = [device.localizedName]
        if device.isVirtualDevice {
            let active = device.activePrimaryConstituent?.deviceType.rawValue
                .replacingOccurrences(of: "AVCaptureDeviceTypeBuiltIn", with: "") ?? "none"
            parts.append("virtual on \(active), switching \(constituentSwitchRestore == nil ? "unlocked" : "locked")")
        } else {
            parts.append("physical")
        }
        parts.append("custom exposure \(device.isExposureModeSupported(.custom) ? "supported" : "unsupported")")
        parts.append("mode \(Self.exposureModeName(device.exposureMode))")
        return parts.joined(separator: " · ")
    }

    /// The exposure mode's name, as the logs spell it.
    private static func exposureModeName(_ mode: AVCaptureDevice.ExposureMode) -> String {
        switch mode {
        case .locked: return "locked"
        case .autoExpose: return "autoExpose"
        case .continuousAutoExposure: return "continuousAutoExposure"
        case .custom: return "custom"
        @unknown default: return "unknown"
        }
    }
    #endif

    /// Lock focus at an explicit lens position (0 = near, 1 = far).
    func setLensPosition(_ position: Float) {
        #if os(iOS)
        sessionQueue.async {
            guard let device = self.videoDevice,
                  device.isFocusModeSupported(.locked) else { return }
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                let clamped = min(max(position, 0), 1)
                // Devices that support `.locked` but not a custom lens position
                // (the ultra-wide) throw on an explicit value — lock them where
                // they are and report back the position they actually hold.
                let custom = device.isLockingFocusWithCustomLensPositionSupported
                device.setFocusModeLocked(
                    lensPosition: custom ? clamped : AVCaptureDevice.currentLensPosition,
                    completionHandler: nil
                )
                let applied = custom ? clamped : device.lensPosition
                self.rememberLensPosition(applied, on: device)
                self.manualLensHeld = true
                // Driving the lens by hand supersedes a tapped subject: leaving
                // the pin standing would let the next re-acquire pull the slider
                // back to wherever the tap landed.
                self.tapFocusLocked = false
                self.tapFocusPoint = nil
                self.publishFocusHold()
                DispatchQueue.main.async {
                    self.lockedLensPosition = applied
                }
            } catch { LLog("camera: \(#function) could not lock the device — \(error.localizedDescription)") }
        }
        #else
        _ = position
        #endif
    }

    // MARK: - Focus hold (tap to focus, and the lock every shoot takes)

    /// sessionQueue → main. The one place that decides what the viewfinder is
    /// told about focus.
    private func publishFocusHold() {
        let held = focusIsHeld
        let byTap = tapFocusLocked
        DispatchQueue.main.async {
            if self.isFocusHeld != held { self.isFocusHeld = held }
            if self.isFocusPinnedByTap != byTap { self.isFocusPinnedByTap = byTap }
        }
    }

    /// sessionQueue-confined. Bounded wait for the lens to stop moving.
    ///
    /// Modelled on `awaitConstituentSettle`: a blocking poll is the honest
    /// shape, because everything queued behind it — the lock, the format write,
    /// the first segment — is ordered work on this queue that must not overtake
    /// it. `expectStart` covers a focus we just asked for: the ISP takes a beat
    /// to even begin moving, and without the grace window the poll reads
    /// "settled" off the frame before the hunt started. A hunt that outlasts the
    /// budget is locked wherever it got to and said out loud — carrying on into
    /// the run under continuous auto-focus is the failure this path exists to
    /// prevent.
    /// Returns whether a hunt was ever observed — false when `expectStart`
    /// was asked and the lens never began to move within the grace window.
    @discardableResult
    private func awaitFocusSettle(
        on device: AVCaptureDevice,
        expectStart: Bool = false,
        startingFromLocked: Bool = false,
        timeout: TimeInterval = 1.5
    ) -> Bool {
        let settleSignpost = LLPerf.begin("focus settle")
        defer { LLPerf.end("focus settle", settleSignpost) }
        var huntSeen = !expectStart
        if expectStart {
            // Coming out of a hard lock the ISP takes appreciably longer to
            // begin than it does from continuous auto — the motor is parked, not
            // tracking. 0.12s was short enough to expire first, and then the
            // poll below read "settled" off a frame from before the hunt had
            // started, so `pinFocusHere` re-pinned the lens exactly where it
            // already was. That is a tap that is accepted, draws its reticle,
            // and moves nothing.
            let grace = startingFromLocked ? 0.35 : 0.12
            let graceUntil = Date().addingTimeInterval(grace)
            while !device.isAdjustingFocus, Date() < graceUntil {
                Thread.sleep(forTimeInterval: 0.02)
            }
            huntSeen = device.isAdjustingFocus
            if !huntSeen {
                LLog(String(format: "focus: no hunt began within %.2fs — lens may not move", grace))
            }
        }
        let deadline = Date().addingTimeInterval(timeout)
        while device.isAdjustingFocus, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if device.isAdjustingFocus {
            LLog(String(format: "focus: still hunting after %.1fs — pinning where it is", timeout))
        }
        return huntSeen
    }

    /// sessionQueue-confined. Blocks until AE and AWB have settled on `device`,
    /// or until `timeout` seconds have elapsed — whichever comes first.
    ///
    /// Called only when the user hasn't locked exposure manually: a manual lock
    /// owns the sensor already, so there is nothing to wait for. The guard is
    /// the caller's responsibility.
    ///
    /// Modelled on `awaitFocusSettle`. The first interval frame is the worst
    /// place for AE/AWB to still be hunting — a bad exposure baked into frame 0
    /// of a timelapse can't be un-cooked. Dark/high-ISO scenes are the worst
    /// case: the metering loop takes longer to converge when the signal is weak.
    #if os(iOS)
    private func awaitExposureSettle(
        on device: AVCaptureDevice,
        timeout: TimeInterval = 2.0
    ) {
        let settleSignpost = LLPerf.begin("AE settle")
        defer { LLPerf.end("AE settle", settleSignpost) }
        let deadline = Date().addingTimeInterval(timeout)
        var logged = false
        while (device.isAdjustingExposure || device.isAdjustingWhiteBalance),
              Date() < deadline {
            if !logged {
                LLog("exposure: AE/AWB still settling at run start — waiting up to \(timeout)s")
                logged = true
            }
            Thread.sleep(forTimeInterval: 0.02)
        }
        if device.isAdjustingExposure || device.isAdjustingWhiteBalance {
            LLog(String(format: "exposure: still settling after %.2fs — shooting anyway (AE %@, AWB %@)", timeout,
                        device.isAdjustingExposure ? "adjusting" : "settled",
                        device.isAdjustingWhiteBalance ? "adjusting" : "settled"))
        } else if logged {
            LLog("exposure: settled — firing first interval frame")
        }
    }
    #endif

    /// sessionQueue-confined. The lens position to re-assert on `device`, or nil
    /// when nothing comparable has been measured on it.
    private func heldLensPosition(for device: AVCaptureDevice) -> Float? {
        guard lockedLensDevice === device else { return nil }
        return lockedLensValue
    }

    /// sessionQueue-confined. Record a measured lens position against the camera
    /// it was measured on. Every write to `lockedLensValue` goes through here so
    /// the stamp can never drift from the value.
    private func rememberLensPosition(_ position: Float, on device: AVCaptureDevice) {
        lockedLensValue = position
        lockedLensDevice = device
    }

    /// sessionQueue-confined. Pin the lens where it is now and remember the
    /// position, so every later configuration change can put it back.
    private func pinFocusHere(on device: AVCaptureDevice) {
        guard device.isFocusModeSupported(.locked) else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            #if os(iOS)
            let custom = device.isLockingFocusWithCustomLensPositionSupported
            device.setFocusModeLocked(
                lensPosition: custom ? device.lensPosition : AVCaptureDevice.currentLensPosition,
                completionHandler: nil)
            let lens = device.lensPosition
            rememberLensPosition(lens, on: device)
            DispatchQueue.main.async { self.lockedLensPosition = lens }
            #else
            device.focusMode = .locked
            #endif
        } catch {
            LLog("focus: lockForConfiguration failed — \(error.localizedDescription)")
        }
    }

    /// sessionQueue-confined. Hand the lens back to the camera — the one place
    /// that does it, and the counterpart to every path that pins.
    ///
    /// The point of interest goes back to centre with the mode. It is per-device
    /// state that outlives a focus mode change, so leaving it on a subject the
    /// user has moved on from would have continuous auto-focus quietly keep
    /// weighting the last tap for the rest of the app's life.
    private func resumeContinuousAutoFocus(on device: AVCaptureDevice? = nil) {
        guard let device = device ?? videoDevice else { return }
        guard device.isFocusModeSupported(.continuousAutoFocus)
                || device.isFocusPointOfInterestSupported else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5)
            }
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
        } catch {
            LLog("focus: could not resume auto — \(error.localizedDescription)")
            return
        }
        manualLensHeld = false
        focusCarriedForRun = false
        if lockedLensDevice === device {
            lockedLensValue = nil
            lockedLensDevice = nil
        }
    }

    // MARK: - Carrying focus across a run's opening reconfiguration

    /// Focus as it stood at one moment — the plane the shot was framed on.
    ///
    /// Pressing Record reconfigures the session before the run's own hold is
    /// taken: the lens pin swaps the input, the live-blend path adds a video
    /// output, the DNG world switches to the photo preset. Every one of those
    /// hands the lens back to continuous auto-focus, and a freshly added input
    /// starts hunting for itself the moment it joins the session — so
    /// `lockFocusForRun` waited out that hunt and pinned wherever it landed.
    /// What the user saw was the shot re-focusing at the press.
    ///
    /// It bites hardest exactly where it was reported: an iPhone 16 Pro at 1×
    /// is a virtual triple camera in the session, and `pinLensForSequence`
    /// swaps it for the wide constituent — the same glass the preview was
    /// already focused through, arriving as a new device object with no idea
    /// where the lens was.
    ///
    /// So: snapshot before the reconfiguration, put it back after the commit,
    /// and the press changes nothing.
    private struct FocusState {
        let device: AVCaptureDevice
        let mode: AVCaptureDevice.FocusMode
        /// -1 where there is no lens position to read at all — `lensPosition`
        /// is not macOS API (see `resumeContinuousAutoFocus`).
        let lensPosition: Float
        /// The lens was between two planes when this was read, so the position
        /// is a moment in a hunt rather than a plane anyone framed on.
        let wasAdjusting: Bool
    }

    /// sessionQueue-confined. Read focus as it stands right now.
    ///
    /// Clearing the carry flag is part of taking the snapshot: a flag left
    /// standing from the previous run would have `lockFocusForRun` skip a
    /// settle and a re-aim that nothing had done for it.
    private func captureFocusState(on device: AVCaptureDevice? = nil) -> FocusState? {
        focusCarriedForRun = false
        guard let device = device ?? videoDevice else { return nil }
        #if os(iOS)
        return FocusState(device: device, mode: device.focusMode,
                          lensPosition: device.lensPosition,
                          wasAdjusting: device.isAdjustingFocus)
        #else
        return FocusState(device: device, mode: device.focusMode,
                          lensPosition: -1, wasAdjusting: device.isAdjustingFocus)
        #endif
    }

    #if os(iOS)
    /// sessionQueue-confined. The snapshot's lens position expressed on
    /// `device`, or nil when the two are not the same piece of glass.
    private func carriedLensPosition(
        from state: FocusState,
        to device: AVCaptureDevice,
        reason: String
    ) -> Float? {
        guard state.lensPosition >= 0, state.lensPosition <= 1 else { return nil }
        // A lens caught mid-hunt has no plane worth carrying: the number is
        // wherever the motor had got to, and pinning it would hold the run
        // between two planes — the one thing worse than the hunt. The run's own
        // settle-then-pin is the right answer there, so leave it to it.
        guard !state.wasAdjusting else {
            LLog("focus: \(reason) — lens was still hunting at the press, letting it settle")
            return nil
        }
        if state.device === device { return state.lensPosition }
        // A virtual device's lens position is the constituent actually driving
        // the preview, so a swap ONTO that constituent is the same lens and the
        // number carries exactly. Any other pairing is two different lenses,
        // whose positions are not comparable at all (see `lockedLensDevice`).
        guard state.device.isVirtualDevice,
              state.device.activePrimaryConstituent === device else { return nil }
        // Two objects wrapping one piece of hardware have to agree. If they
        // don't, one of the readings is wrong and there is no way to tell
        // which — and carrying a wrong plane pins a whole run out of focus,
        // where the old behaviour merely hunts once at the press. Decline,
        // loudly, and let the run fall back to settling the hunt.
        let direct = device.lensPosition
        guard abs(direct - state.lensPosition) <= 0.02 else {
            LLog(String(format: "focus: %@ — %@ reads lens %.3f, the virtual device read %.3f;"
                        + " not carrying focus across", reason, device.localizedName,
                        direct, state.lensPosition))
            return nil
        }
        return direct
    }
    #endif

    /// sessionQueue-confined. Put a snapshot back after the reconfiguration
    /// that would otherwise have reset it.
    ///
    /// Only ever re-states focus the user already had, and every path that
    /// calls it takes the run's own hold (`lockFocusForRun`) immediately
    /// afterwards — or hands the lens back through
    /// `abandonCarriedFocusIfUnowned` if the start fails first, so a carry can
    /// never strand the lens the way an ownerless hold did in round 2.
    @discardableResult
    private func restoreFocusState(
        _ state: FocusState?,
        on device: AVCaptureDevice? = nil,
        reason: String
    ) -> Bool {
        #if os(iOS)
        guard let state, let device = device ?? videoDevice,
              device.isFocusModeSupported(.locked),
              let carried = carriedLensPosition(from: state, to: device, reason: reason)
        else { return false }
        // Already locked on that exact plane and not moving: the reconfiguration
        // left focus alone, so there is nothing to put back. Anything else — a
        // mode reset, a hunt already under way — is what this exists to undo.
        if device.focusMode == .locked,
           !device.isAdjustingFocus,
           abs(device.lensPosition - carried) <= 0.001 {
            focusCarriedForRun = true
            return true
        }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            // Same expression `pinFocusHere` uses: a device that supports
            // `.locked` without a custom position (the ultra-wide) throws on an
            // explicit value and is locked where it already is.
            let custom = device.isLockingFocusWithCustomLensPositionSupported
            device.setFocusModeLocked(
                lensPosition: custom ? carried : AVCaptureDevice.currentLensPosition,
                completionHandler: nil)
        } catch {
            LLog("focus: could not carry across \(reason) — \(error.localizedDescription)")
            return false
        }
        focusCarriedForRun = true
        rememberLensPosition(carried, on: device)
        DispatchQueue.main.async { self.lockedLensPosition = carried }
        CaptureSessionLogger.shared.log("focus_carry", [
            "lensPosition": carried,
            "reason": reason,
            "modeBefore": state.mode.rawValue,
            "inputSwap": state.device !== device,
        ])
        LLog(String(format: "focus: carried lens %.3f across %@%@", carried, reason,
                    state.device !== device ? " (input swap)" : ""))
        return true
        #else
        // No Mac camera supports focus at all, so there is nothing to carry.
        _ = (state, device, reason)
        return false
        #endif
    }

    /// sessionQueue-confined. A start path that carried focus and then failed
    /// before the run's hold was taken would leave the lens pinned with nothing
    /// to release it — the stuck-until-relaunch failure this file already fixed
    /// once. Hand it back, unless a standing user lock owns it.
    private func abandonCarriedFocusIfUnowned() {
        let carried = focusCarriedForRun
        focusCarriedForRun = false
        guard carried, !runFocusLocked, !focusHeldByUser else { return }
        resumeContinuousAutoFocus()
        LLog("focus: carried hold handed back — the run never started")
    }

    /// Pin the lens for the length of a capture run.
    ///
    /// A user presses record when the shot looks right, and that includes
    /// focus — so the lens has to stop moving at exactly that moment and stay
    /// stopped until the run ends. Before this, the opposite happened: the
    /// shutter press pins the run to one physical lens (a device input swap)
    /// and then writes `activeFormat`, and each of those hands focus back to
    /// continuous auto — so the opening frames of a take were shot through a
    /// hunt, and every burst boundary re-opened one mid-shoot.
    ///
    /// `deviceChanged` means the run just moved to a different camera, which
    /// buys a grace window for a lens that may start hunting on its own as it
    /// joins the session — and a re-aim when the user had tapped a subject,
    /// since a point of interest is per-device state. Otherwise nothing is
    /// asked of the lens at all: it is pinned exactly where the user left it.
    ///
    /// sessionQueue-confined. Called after any input swap the run performs and
    /// before its first frame.
    private func lockFocusForRun(deviceChanged: Bool) {
        guard let device = videoDevice, device.isFocusModeSupported(.locked) else { return }
        // A lock the user took themselves already owns focus, and owns it past
        // the end of this run — taking a second one over the top would mean
        // releasing theirs when ours ends. Manual *exposure* alone is not such a
        // lock: bailing on it meant a shoot where the user had only touched
        // brightness took no focus hold at all, and then had one written over it
        // by the first format change with nothing tracking it.
        guard !focusHeldByUser else { return }

        // Aim again only when the user picked a subject and the run has moved to
        // a different camera: a point of interest is per-device state, so the
        // new lens has never been told about it. Deliberately NOT an
        // unconditional re-focus on every device change — an `AVCaptureDevice`
        // is a shared object, and the constituent a run pins to is usually the
        // one that was already driving the preview, focused on what the user is
        // looking at. Re-hunting that would be a visible pump at the shutter
        // press, in the name of finding the plane it was already on.
        //
        // Unless the run's own reconfiguration already carried the plane across
        // (see `restoreFocusState`): then the lens is sitting exactly where the
        // user framed the shot, on the same glass that measured it, and asking
        // for a hunt here would BE the refocus-at-the-press this is meant to
        // stop. Nothing to aim at, and nothing to settle either.
        let carried = focusCarriedForRun
        if deviceChanged, !carried, let point = tapFocusPoint {
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = point
                }
                if device.isFocusModeSupported(.autoFocus) { device.focusMode = .autoFocus }
            } catch {
                LLog("focus: run lock could not aim — \(error.localizedDescription)")
            }
        }
        // Never pin mid-hunt. A lens caught between two planes is worse than the
        // hunt was, because nothing will correct it for the whole run. The grace
        // window on a device change covers both the aim above and a fresh input
        // that starts hunting for itself the moment it joins the session.
        awaitFocusSettle(on: device, expectStart: deviceChanged && !carried)
        pinFocusHere(on: device)
        runFocusLocked = true
        publishFocusHold()
        // -1 reads as "no comparable position" — the Mac has no lens position at
        // all, and neither does a device nothing has measured yet.
        let pinned = heldLensPosition(for: device) ?? -1
        CaptureSessionLogger.shared.log("focus_run_lock", [
            "lensPosition": pinned,
            "source": tapFocusLocked ? "tap" : "auto",
            "deviceChanged": deviceChanged,
            "carried": carried,
        ])
        LLog(String(format: "focus: run pinned at lens %.3f%@%@", pinned,
                    deviceChanged ? " (after lens change)" : "",
                    carried ? " (carried from the press)" : ""))
    }

    /// Hand the lens back at the end of a shoot. Focus is a per-shoot decision:
    /// whatever aimed this run — a tap, or the run's own hold at the shutter
    /// press — is spent when the run is, and the next shoot starts from a camera
    /// that is focusing for itself again.
    ///
    /// The one thing that survives is a lock the user took themselves, because
    /// it is a standing choice with a control on screen still reporting it and a
    /// way to undo it. A tap has neither, which is what made it able to strand
    /// the lens with nothing left to release it.
    ///
    /// sessionQueue-confined.
    private func releaseRunFocusLock() {
        // Cleared ahead of the guard: the carry belongs to the run that opened,
        // whether or not that run went on to take a hold of its own.
        focusCarriedForRun = false
        guard runFocusLocked else { return }
        runFocusLocked = false
        clearTapFocus()
        guard !focusHeldByUser else { publishFocusHold(); return }
        resumeContinuousAutoFocus()
        publishFocusHold()
        LLog("focus: run lock released")
    }

    /// sessionQueue-confined. Aim the lens at a point the user picked, then pin
    /// it there.
    ///
    /// `.autoFocus` parks the lens when it converges but leaves the device one
    /// subject-area change away from moving again, so the settled result is
    /// promoted to a hard lock. That is what makes the promise hold: what the
    /// user tapped is what the shutter press inherits.
    private func applyTapFocus(_ point: CGPoint) {
        guard let device = videoDevice else { return }
        // Coming out of a hard lock needs a longer grace before the hunt is
        // judged to have started (see `awaitFocusSettle`).
        let wasLocked = device.focusMode == .locked
        #if os(iOS)
        // Where the lens was before the tap, so the log can show a tap that
        // asked for a hunt and got no movement — the way this path is most
        // likely to fail, and the one that looks like nothing happened.
        let before = device.lensPosition
        #endif
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = point
            }
            if device.isFocusModeSupported(.autoFocus) {
                device.focusMode = .autoFocus
            }
            // Photo mode: the tap meters there too, the way the system
            // camera's does — unless the user holds the exposure themselves.
            if photoViewfinderActive, !exposureLocked, device.isExposurePointOfInterestSupported {
                device.exposurePointOfInterest = point
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
            }
        } catch {
            LLog("focus tap: lockForConfiguration failed — \(error.localizedDescription)")
            return
        }
        tapFocusPoint = point
        tapFocusLocked = true
        publishFocusHold()
        // The tele's hunt can start later than the grace, or not at all from
        // a lens position another constituent left behind (2026-09-11, 5×
        // blurry after taps: every tap logged "no hunt began" and pinned the
        // lens exactly where it was, which is a tap that makes things worse).
        // A tap whose hunt never began is not pinned: the point of interest
        // stays and the lens goes back to continuous auto, so at least the
        // picture focuses — the pin is only worth having on a hunt that ran.
        let hunted = awaitFocusSettle(on: device, expectStart: true, startingFromLocked: wasLocked)
        if hunted {
            pinFocusHere(on: device)
        } else {
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
            } catch { LLog("camera: \(#function) could not lock the device — \(error.localizedDescription)") }
            tapFocusLocked = false
            publishFocusHold()
            LLog("focus: tap left the lens on continuous auto-focus (no hunt to pin)")
        }
        #if os(iOS)
        let after = device.lensPosition
        CaptureSessionLogger.shared.log("focus_tap", [
            "x": Double(point.x), "y": Double(point.y),
            "lensBefore": before, "lensPosition": after,
            "moved": abs(after - before) >= 0.001,
        ])
        LLog(String(format: "focus: tap at %.2f,%.2f %@ lens %.3f (from %.3f)",
                    point.x, point.y, hunted ? "pinned at" : "left continuous at", after, before))
        #else
        CaptureSessionLogger.shared.log("focus_tap", [
            "x": Double(point.x), "y": Double(point.y),
        ])
        #endif
    }

    /// sessionQueue-confined. An unlock that lands mid-shoot gives the user
    /// their exposure and white balance back, but never the lens: a running
    /// shoot holds focus, full stop, and a lock button is not an exception to
    /// that. The hold is transferred to the run, so the ordinary end-of-run
    /// release still hands the camera back at the right moment.
    ///
    /// Returns true when the caller must leave focus alone.
    private func retainFocusIfCapturing() -> Bool {
        guard captureIsRunning else { return false }
        runFocusLocked = true
        LLog("focus: unlock kept the lens pinned — a shoot is running")
        return true
    }

    /// sessionQueue-confined. Whether a shoot is actually running, asked of the
    /// objects doing the shooting rather than of the `@Published` mirrors.
    ///
    /// The mirrors are for the UI and can be wrong: they are written on the main
    /// queue, they lag a run that has just started, and a teardown that misses
    /// one strands it true forever. Gating tap-to-focus on `isIntervalRunning`
    /// while gating lens changes on `intervalTimer` is what let a stranded flag
    /// disable tapping while pinching still worked — the exact shape of the bug
    /// that made "pinch to change lens" look like a focus fix.
    private var captureIsRunning: Bool {
        movieOutput.isRecording || intervalTimer != nil || isLiveBlendActive
    }

    /// Give up a tapped subject. Both callers are unlock paths that have already
    /// put the lens back on continuous auto in the same configuration block, so
    /// this only drops the state that would otherwise re-acquire the point later
    /// — it never writes to the device itself.
    /// sessionQueue-confined.
    private func clearTapFocus() {
        guard tapFocusLocked || tapFocusPoint != nil else { return }
        tapFocusLocked = false
        tapFocusPoint = nil
        publishFocusHold()
    }

    /// sessionQueue-confined. Picking a lens is picking a shot, so it hands focus
    /// back to the camera for the new framing.
    ///
    /// A tapped point does not survive the change: it is expressed in an image
    /// the stop has just re-cropped, and on a virtual camera the stop can hand
    /// over to a different constituent outright, where the point has never been
    /// set and the lens position it was pinned at means nothing. Re-acquiring it
    /// was how a plane from the last shot followed the user into the next one.
    ///
    /// An explicit focus lock is re-taken rather than dropped — the button is
    /// still on screen saying "locked" — but re-taken *on the new camera*, after
    /// a hunt, so it holds a real plane instead of a stale number.
    private func releaseFocusForLensChange() {
        guard !captureIsRunning else { return }
        clearTapFocus()
        guard let device = videoDevice else { return }
        guard focusHeldByUser else {
            resumeContinuousAutoFocus(on: device)
            return
        }
        guard device.isFocusModeSupported(.autoFocus) else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if device.isFocusPointOfInterestSupported {
                device.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5)
            }
            device.focusMode = .autoFocus
        } catch {
            LLog("focus: lens change could not re-aim — \(error.localizedDescription)")
            return
        }
        awaitFocusSettle(on: device, expectStart: true, startingFromLocked: true)
        pinFocusHere(on: device)
    }

    #if os(iOS)
    /// A tap on the viewfinder: focus there, and hold it.
    ///
    /// `point` is in the preview layer's own coordinates — the layer converts
    /// it, because only the layer knows the letterboxing, the mirroring and the
    /// rotation between what is on screen and what the sensor sees. A tap that
    /// lands in the letterbox bars converts to a point outside the image and is
    /// refused rather than clamped to an edge nobody aimed at.
    ///
    /// Refused outright while a shoot is running: focus is locked for the whole
    /// of one, and a stray touch on a rigged phone must not be able to move it.
    /// Returns false when the tap was refused, so the viewfinder doesn't draw a
    /// reticle for something that didn't happen.
    @discardableResult
    func focusPreview(atLayerPoint point: CGPoint) -> Bool {
        guard let layer = previewLayer else { return false }
        // A UI-side fast path, not the authority — the same three flags the
        // capture chrome is drawn from, so a tap during a visible run doesn't
        // draw a reticle. Every teardown must clear them (see `stop()`): a
        // stranded flag here refuses taps for the life of the controller, while
        // lens changes carry on working off `captureIsRunning`.
        guard !isRecording, !isIntervalRunning, !isLiveBlendRunning else { return false }
        let devicePoint = layer.captureDevicePointConverted(fromLayerPoint: point)
        guard (0...1).contains(devicePoint.x), (0...1).contains(devicePoint.y) else { return false }
        LLPerf.event("focus tap")
        sessionQueue.async {
            // The authority, on the queue that owns the device.
            guard !self.captureIsRunning else { return }
            self.applyTapFocus(devicePoint)
        }
        return true
    }
    #endif

    // MARK: - Movie recording

    func startRecording() {
        startRecording(mode: .marker)
    }

    func startRecording(mode: LiveCaptureSequence.Mode) {
        sessionQueue.async {
            guard !self.movieOutput.isRecording else { return }
            // The rig's preview tap must be gone BEFORE the writer starts —
            // synchronously, on this queue. The view's own detach arrives a
            // beat later and would reconfigure the session under the
            // recording (see detachTestCardTapNow). The Watch framing tap is
            // the same kind of output and carries the same hazard.
            self.detachTestCardTapNow()
            self.detachFramingTapNow()
            self.detachShapeTapNow()

            let startedAt = Date()
            // Geotagging: open this take's fix tracking now, so the location
            // baked into every segment is where the recording started — the fix
            // already in hand if it's accurate enough, else the first accurate
            // one to arrive while shooting.
            if self.gpsTaggingEnabled { LocationService.shared.beginRecordingFix() }
            // The staging folder is named by the run's project id (W10), so an
            // orphaned capture log's `projectID` names the frames it left.
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("live-capture-\(self.runIdentity.mint().uuidString)")
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let resolution = LiveCaptureSequence.Resolution(
                width: self.selectedResolution.width,
                height: self.selectedResolution.height
            )
            let baseFrameRate = self.selectedFrameRate
            // One burst format per sequence, snapshotted here alongside the
            // orientation and the lens. Rate can still move between bursts;
            // resolution cannot, because the lens pin below validated exactly
            // these two formats and nothing revalidates them mid-run.
            let burstResolution = mode == .ramp ? self.selectedBurstResolution : self.selectedResolution
            self.activeSequenceBurstResolution = burstResolution
            self.activeSequence = LiveCaptureSequence(
                mode: mode,
                createdAt: startedAt,
                lockedResolution: resolution,
                baseFrameRate: baseFrameRate,
                rampFrameRate: mode == .ramp ? self.selectedRampFrameRate : nil,
                segments: [],
                markers: [],
                rampIntervals: []
            )
            self.activeSequenceDirectory = directory
            self.activeSequenceStartedAt = startedAt
            self.segmentURLs = []
            self.pendingRampFrameRate = nil
            self.isFinishingSequence = false
            self.isDiscardingSequence = false
            self.rampIntervalActive = false
            self.markIntervalActive = false
            self.markGeneration += 1
            #if os(iOS)
            // One orientation per sequence: every segment records with the
            // pose the run started in (see activeSequenceOrientation).
            self.activeSequenceOrientation = self.captureOrientation()
            // One lens per sequence, alongside one orientation per sequence:
            // decided here from every rate the run can reach, held to the last
            // segment (see pinLensForSequence).
            var runConfigurations = [(resolution: self.selectedResolution, fps: baseFrameRate)]
            if mode == .ramp {
                runConfigurations.append((burstResolution, self.selectedRampFrameRate))
            }
            let deviceBeforePin = self.videoDevice
            self.pinLensForSequence(configurations: runConfigurations)
            // Focus is decided HERE — at the shutter press, on whatever the run
            // will actually shoot through — and held to the last segment. After
            // the pin, because a swapped input arrives with its own lens to
            // settle; before the first segment, because that segment's format
            // write would otherwise hand focus straight back to auto.
            self.lockFocusForRun(deviceChanged: self.videoDevice !== deviceBeforePin)
            #else
            self.lockFocusForRun(deviceChanged: false)
            #endif
            // One format per sequence when the sensor offers it, alongside
            // one lens and one orientation: with both rates on a single
            // format, every segment switch is a frame-duration change (see
            // sequenceSharedRampRates). Set before the first segment so the
            // run opens on the shared format rather than switching onto it.
            //
            // A burst that changes resolution can have no such format, so the
            // preference is switched off rather than left to mis-sort: it would
            // rank formats by whether they carry both rates, when the two
            // segments are landing on different formats by design. That run
            // pays the full `activeFormat` switch at every boundary — the cost
            // the burst resolution is bought with.
            self.sequenceSharedRampRates =
                mode == .ramp
                && baseFrameRate != self.selectedRampFrameRate
                && burstResolution == self.selectedResolution
                ? [baseFrameRate, self.selectedRampFrameRate] : []
            CaptureSessionLogger.shared.log("burst_set", [
                "fps": self.selectedRampFrameRate,
                "resolution": "\(burstResolution.width)x\(burstResolution.height)",
                "mode": mode.rawValue,
                "baseFPS": baseFrameRate,
            ])
            let projectID = self.runIdentity.current ?? self.runIdentity.mint()
            CaptureSessionLogger.shared.log("capture_start", [
                "kind": "video",
                "fps": baseFrameRate,
                "resolution": "\(resolution.width)x\(resolution.height)",
                "sequenceMode": mode.rawValue,
                "projectID": projectID.uuidString,
            ])
            // Refused (its connection stayed inactive): nothing was recorded
            // and the take's state is already wound back — the screen never
            // shows it recording.
            guard self.startNextSegment(
                resolution: self.selectedResolution, frameRate: self.selectedFrameRate) else { return }
            DispatchQueue.main.async {
                self.recordingStartedAt = startedAt
                self.captureRunStartedAt = startedAt
                self.isRecording = true
                self.activeSequenceMode = mode
                self.markerCount = 0
                self.rampIntervalCount = 0
                self.segmentCount = 1
                self.isRampActive = false
                self.isRampHighRate = false
                self.activeBaseFrameRate = baseFrameRate
                self.rampSpans = []
            }
        }
    }

    /// `source` names who asked, for the session log only — the stop itself is
    /// identical whichever way it arrives.
    func stopRecording(source: CaptureSessionLogger.StopSource = .phone) {
        CaptureSessionLogger.shared.log("stop_requested", ["source": source.rawValue, "kind": "video"])
        cancelScheduledStop()
        sessionQueue.async {
            if self.movieOutput.isRecording {
                self.closeOpenRampInterval(at: Date())
                // A mark left open at the stop still has a real end — the end
                // of the run. Closing it here beats writing a sidecar with a
                // dangling `relativeEnd: nil` that every reader downstream has
                // to invent a value for.
                self.closeOpenMarkInterval(at: Date())
                self.isFinishingSequence = true
                self.movieOutput.stopRecording()
            }
        }
    }

    func triggerLiveMoment() {
        sessionQueue.async {
            // A manual toggle supersedes any timed burst: its pending
            // auto-revert must not fire on top of what the user just chose.
            self.timedBurstGeneration += 1
            self.performLiveMomentToggle()
        }
    }

    /// The Watch's "burst Ns" press: jump to the burst rate now (if not
    /// already there) and revert to the base rate after `duration`. The timer
    /// lives here rather than on the Watch so the revert still lands when the
    /// Watch sleeps mid-burst. Pressing again reschedules the revert; a
    /// manual toggle cancels it.
    func triggerTimedLiveMoment(duration: TimeInterval) {
        sessionQueue.async {
            guard self.activeSequence != nil else { return }
            self.timedBurstGeneration += 1
            self.beginTimedBurst(duration: duration, generation: self.timedBurstGeneration)
        }
    }

    /// Opens the timed burst, waiting out any segment switch already in
    /// flight (`pendingRampFrameRate` can't be interrupted). A stale open is
    /// worse than none (a burst nobody asked for anymore firing seconds
    /// late), so unlike the revert below this wait gives up — loudly.
    private func beginTimedBurst(duration: TimeInterval, generation: Int, attempt: Int = 0) {
        guard generation == timedBurstGeneration, activeSequence != nil else { return }
        if !rampIntervalActive {
            if pendingRampFrameRate != nil || !movieOutput.isRecording {
                guard attempt < 20 else {
                    LLog("timedBurst open abandoned: segment switch still in flight after 3s")
                    return
                }
                sessionQueue.asyncAfter(deadline: .now() + 0.15) {
                    self.beginTimedBurst(duration: duration, generation: generation, attempt: attempt + 1)
                }
                return
            }
            performLiveMomentToggle()
            // The toggle can refuse (e.g. burst rate equals the base rate) —
            // nothing opened, so there is nothing to revert.
            guard rampIntervalActive else { return }
        }
        armTimedBurstRevert(duration: duration, generation: generation)
    }

    /// Starts the countdown only once the burst-rate segment is actually
    /// rolling: the marker opens instantly, but the switch behind it first
    /// finalizes the previous segment — minutes of footage take a while — and
    /// "2s" must buy two seconds AT the burst rate, not two seconds of mostly
    /// switch latency.
    private func armTimedBurstRevert(duration: TimeInterval, generation: Int) {
        guard generation == timedBurstGeneration,
              activeSequence != nil,
              rampIntervalActive else { return }
        guard pendingRampFrameRate == nil, movieOutput.isRecording else {
            sessionQueue.asyncAfter(deadline: .now() + 0.15) {
                self.armTimedBurstRevert(duration: duration, generation: generation)
            }
            return
        }
        LLog("timedBurst rolling: revert in \(duration)s")
        sessionQueue.asyncAfter(deadline: .now() + duration) {
            self.endTimedBurst(generation: generation)
        }
    }

    private func endTimedBurst(generation: Int, attempt: Int = 0) {
        guard generation == timedBurstGeneration,
              activeSequence != nil,
              rampIntervalActive else { return }
        if pendingRampFrameRate != nil || !movieOutput.isRecording {
            // Never give up: finalizing a long previous segment can outlast
            // any fixed retry budget, and a missed revert pins the rest of
            // the recording at the burst rate.
            if attempt == 0 { LLog("timedBurst revert waiting on segment switch") }
            sessionQueue.asyncAfter(deadline: .now() + 0.15) {
                self.endTimedBurst(generation: generation, attempt: attempt + 1)
            }
            return
        }
        if attempt > 0 { LLog("timedBurst revert ran after \(attempt) deferrals") }
        performLiveMomentToggle()
    }

    // MARK: - Test-card rig tap

    /// Attach the rig's sparse preview tap (see TestCardRig.swift). Safe to
    /// call repeatedly; the output is created once and re-added as needed.
    /// Refused outright while any capture is in flight: the view's
    /// idle-detection is main-thread state that can lag the session queue,
    /// and adding an output reconfigures the session under a live movie
    /// writer — which kills it (see detachTestCardTapNow).
    func startTestCardTap(_ tap: TestCardFrameTap) {
        sessionQueue.async {
            guard !self.movieOutput.isRecording,
                  self.activeSequence == nil,
                  !self.intervalActive else {
                LLog("testcard: tap refused — capture in flight")
                return
            }
            let output: AVCaptureVideoDataOutput
            if let existing = self.testCardOutput {
                output = existing
            } else {
                output = AVCaptureVideoDataOutput()
                output.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                ]
                output.alwaysDiscardsLateVideoFrames = true
                self.testCardOutput = output
            }
            if !self.session.outputs.contains(output) {
                self.runTapTransaction("testcard tap attached") {
                    if self.session.canAddOutput(output) {
                        self.session.addOutput(output)
                    } else {
                        LLog("testcard: session refused the preview tap")
                    }
                }
            }
            output.setSampleBufferDelegate(tap, queue: tap.queue)
        }
    }

    /// Detach the rig's tap entirely so a recording (test run or manual)
    /// starts with the session exactly as it would be without the rig.
    func stopTestCardTap() {
        sessionQueue.async {
            self.detachTestCardTapNow()
        }
    }

    // MARK: - Watch framing tap

    /// Attach the Watch framing preview's tap (see FramingPreviewService).
    /// Same guards and the same reasoning as the test-card tap: idle only,
    /// because adding an output reconfigures the session and doing that under
    /// a live writer kills the recording.
    // The tap type lives in FramingPreviewService, which is iOS-only — the
    // Watch link it serves does not exist on a Mac. `detachFramingTapNow` is
    // deliberately NOT guarded: it is called from the cross-platform capture
    // starts, and a no-op there is cheaper than another `#if` at each site.
    #if os(iOS)
    func startFramingTap(_ tap: FramingFrameTap) {
        sessionQueue.async {
            guard !self.movieOutput.isRecording,
                  self.activeSequence == nil,
                  !self.intervalActive else {
                LLog("framing: tap refused — capture in flight")
                return
            }
            let output: AVCaptureVideoDataOutput
            if let existing = self.framingOutput {
                output = existing
            } else {
                output = AVCaptureVideoDataOutput()
                output.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                ]
                output.alwaysDiscardsLateVideoFrames = true
                self.framingOutput = output
            }
            if !self.session.outputs.contains(output) {
                self.runTapTransaction("framing tap attached") {
                    if self.session.canAddOutput(output) {
                        self.session.addOutput(output)
                    } else {
                        LLog("framing: session refused the preview tap")
                    }
                }
            }
            output.setSampleBufferDelegate(tap, queue: tap.queue)
        }
    }

    func stopFramingTap() {
        sessionQueue.async {
            self.detachFramingTapNow()
        }
    }
    #endif

    // MARK: - Live shape tap

    /// Attach the Photo viewfinder's shape tap (see LiveShapeFinder.swift).
    /// Same guards, same reasoning as the two taps above: idle only, and the
    /// output is removed from the session whenever the pass stops watching.
    func startShapeTap(_ tap: ShapeFrameTap) {
        sessionQueue.async {
            guard !self.movieOutput.isRecording,
                  self.activeSequence == nil,
                  !self.intervalActive else {
                LLog("shapes: tap refused — capture in flight")
                return
            }
            let output: AVCaptureVideoDataOutput
            if let existing = self.shapeOutput {
                output = existing
            } else {
                output = AVCaptureVideoDataOutput()
                output.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                ]
                output.alwaysDiscardsLateVideoFrames = true
                self.shapeOutput = output
            }
            if !self.session.outputs.contains(output) {
                self.runTapTransaction("shapes tap attached") {
                    if self.session.canAddOutput(output) {
                        self.session.addOutput(output)
                    } else {
                        LLog("shapes: session refused the preview tap")
                    }
                }
            }
            output.setSampleBufferDelegate(tap, queue: tap.queue)
            LLog("shapes: tap attached (outputs \(self.session.outputs.count), inputs \(self.session.inputs.count), connection \(output.connection(with: .video) != nil), device \(self.videoDevice != nil))")
            #if os(iOS)
            if self.shapePressureObservation == nil, let device = self.videoDevice {
                LLog(String(format: "shapes: device frame duration %.1f–%.1f ms, format %@",
                            device.activeVideoMinFrameDuration.seconds * 1000, device.activeVideoMaxFrameDuration.seconds * 1000,
                            String(describing: device.activeFormat.formatDescription.dimensions.width) + "×" + String(describing: device.activeFormat.formatDescription.dimensions.height)))
                self.shapePressureObservation = device.observe(\.systemPressureState, options: [.initial, .new]) { device, _ in
                    let state = device.systemPressureState
                    LLog("shapes: camera pressure \(Self.systemPressureName(state)) (factors \(state.factors.rawValue))")
                }
            }
            #endif
        }
    }

    func stopShapeTap() {
        sessionQueue.async {
            self.detachShapeTapNow()
        }
    }

    /// The one way a preview tap joins or leaves the session: the transaction,
    /// bracketed by the zoom re-assert every other session transaction in this
    /// file already ends in (`applyCaptureFormat`, `restoreStandardCaptureFormat`,
    /// `deriveStops`). The three taps were the only ones without it, and a
    /// `commitConfiguration` re-sends the device's zoom record to the pipeline
    /// — so a record left stale by a cut-short ramp came back as a 2.5×
    /// punch-in the moment Find Shapes was pressed (2026-09-18). Re-asserted
    /// BEFORE the commit so the configuration it sends already carries the
    /// stop, and again after in case the commit itself reset it.
    /// sessionQueue-confined.
    private func runTapTransaction(_ reason: String, _ body: () -> Void) {
        #if os(iOS)
        if let device = videoDevice {
            LLog("optics: \(reason) — before · \(opticsStateLine(device))")
            reassertStopZoom(on: device, deviceIsLocked: false, formatChanged: false, reason: "\(reason), pre-commit")
        }
        #endif
        session.beginConfiguration()
        body()
        session.commitConfiguration()
        #if os(iOS)
        if let device = videoDevice {
            reassertStopZoom(on: device, deviceIsLocked: false, formatChanged: false, reason: reason)
        }
        #endif
    }

    /// sessionQueue-confined, synchronous detach — called inline from every
    /// capture start beside the other two.
    private func detachShapeTapNow() {
        shapePressureObservation = nil
        guard let output = shapeOutput else { return }
        output.setSampleBufferDelegate(nil, queue: nil)
        if session.outputs.contains(output) {
            runTapTransaction("shapes tap detached") { session.removeOutput(output) }
            LLog("shapes: tap detached")
        }
    }

    /// sessionQueue-confined, synchronous detach — called inline from every
    /// capture start for exactly the reason `detachTestCardTapNow` is.
    private func detachFramingTapNow() {
        guard let output = framingOutput else { return }
        output.setSampleBufferDelegate(nil, queue: nil)
        if session.outputs.contains(output) {
            runTapTransaction("framing tap detached") { session.removeOutput(output) }
            LLog("framing: tap detached")
        }
    }

    /// sessionQueue-confined, synchronous detach. Capture starts call this
    /// INLINE before touching the movie output: the view-driven
    /// `stopTestCardTap` rides a main-thread `.onChange` and lands on this
    /// queue AFTER `startRecording` — a session reconfiguration under a
    /// starting writer, which dies with -11805 "Cannot Record" or -11818
    /// "Recording Stopped" on its first frame (2026-08-11: every recording
    /// in Video mode was a one-frame dud while the rig's tap was attached).
    private func detachTestCardTapNow() {
        guard let output = testCardOutput else { return }
        output.setSampleBufferDelegate(nil, queue: nil)
        if session.outputs.contains(output) {
            runTapTransaction("testcard tap detached") { session.removeOutput(output) }
            LLog("testcard: tap detached")
        }
    }

    private func performLiveMomentToggle() {
        guard let sequence = activeSequence,
              movieOutput.isRecording,
              let startedAt = activeSequenceStartedAt else { return }

        switch sequence.mode {
        case .marker:
            toggleRampInterval(at: Date(), sequenceStartedAt: startedAt)
        case .ramp:
            guard pendingRampFrameRate == nil else { return }
            let shouldTurnRampOn = !rampIntervalActive
            let targetFrameRate = shouldTurnRampOn
                ? (sequence.rampFrameRate ?? selectedRampFrameRate)
                : sequence.baseFrameRate
            // The run's two formats, not the pickers': `selectedResolution` is
            // the base menu's value and a burst may land somewhere else.
            let baseResolution = CaptureResolution(
                width: sequence.lockedResolution.width,
                height: sequence.lockedResolution.height,
                isProRes: selectedResolution.isProRes)
            let targetResolution = shouldTurnRampOn
                ? (activeSequenceBurstResolution ?? baseResolution)
                : baseResolution
            let currentFrameRate = activeRecordingFrameRate ?? selectedFrameRate
            guard targetFrameRate != currentFrameRate else { return }
            if shouldTurnRampOn {
                openRampInterval(at: Date(), sequenceStartedAt: startedAt)
            } else {
                closeOpenRampInterval(at: Date())
            }
            // Freeze AE/AWB at today's values before the pipeline goes down,
            // so the next file opens on them instead of re-metering. The stop
            // waits for the exposure latch: pendingRampFrameRate is set FIRST
            // so re-entry (this method's top guard) and the timed-burst wait
            // loops already see the switch as in flight during the wait.
            pendingRampFrameRate = targetFrameRate
            pendingRampResolution = targetResolution
            beginSwitchExposureHold { [weak self] in
                guard let self else { return }
                // Then the CADENCE latch, on the same principle: write the new
                // frame duration now and hold, so the sensor's re-timing frames
                // stay in this segment's tail instead of opening the next file
                // at the wrong rate. A step DOWN needs no wait — slowing down
                // just means waiting longer between reads, and the 2026-08-13
                // shoot's 100→25 segment is clean from its first frame.
                guard targetFrameRate > currentFrameRate,
                      self.prepareRampRateChange(to: targetResolution, fps: targetFrameRate)
                else {
                    LLog("rampSettle \(currentFrameRate)→\(targetFrameRate): skipped ("
                        + (targetFrameRate > currentFrameRate
                            ? "format change needed" : "step down") + ")")
                    self.movieOutput.stopRecording()
                    return
                }
                let settle = Self.rampSettleSeconds(leaving: currentFrameRate)
                LLog(String(format: "rampSettle %d→%d: hold %.2fs",
                            currentFrameRate, targetFrameRate, settle))
                self.sessionQueue.asyncAfter(deadline: .now() + settle) {
                    // The user's Stop can land inside the hold — it takes the
                    // recording with it, and the delegate's own ordering
                    // already lets it win. Don't fire a second stop into
                    // whatever comes next.
                    guard self.movieOutput.isRecording, !self.isFinishingSequence else {
                        LLog("rampSettle: hold elapsed after the run already stopped")
                        return
                    }
                    self.movieOutput.stopRecording()
                }
            }
        }
    }

    private func toggleRampInterval(at date: Date, sequenceStartedAt: Date) {
        if rampIntervalActive {
            closeOpenRampInterval(at: date)
        } else {
            openRampInterval(at: date, sequenceStartedAt: sequenceStartedAt)
        }
    }

    private func openRampInterval(at date: Date, sequenceStartedAt: Date) {
        guard var sequence = activeSequence, !rampIntervalActive else { return }
        let interval = LiveCaptureSequence.RampInterval(
            index: sequence.rampIntervals.count,
            relativeStart: date.timeIntervalSince(sequenceStartedAt),
            relativeEnd: nil
        )
        sequence.rampIntervals.append(interval)
        activeSequence = sequence
        rampIntervalActive = true
        CaptureSessionLogger.shared.log("burst_start", [
            "index": interval.index,
            "atSeconds": interval.relativeStart,
            "fps": sequence.rampFrameRate ?? selectedRampFrameRate,
            "mode": sequence.mode.rawValue,
        ])
        publishRampState(isActive: true, intervalCount: sequence.rampIntervals.count)
    }

    private func closeOpenRampInterval(at date: Date) {
        guard var sequence = activeSequence,
              rampIntervalActive,
              let sequenceStartedAt = activeSequenceStartedAt,
              let index = sequence.rampIntervals.lastIndex(where: { $0.relativeEnd == nil })
        else { return }

        let relativeEnd = max(
            sequence.rampIntervals[index].relativeStart,
            date.timeIntervalSince(sequenceStartedAt)
        )
        sequence.rampIntervals[index].relativeEnd = relativeEnd
        activeSequence = sequence
        rampIntervalActive = false
        CaptureSessionLogger.shared.log("burst_end", [
            "index": sequence.rampIntervals[index].index,
            "atSeconds": relativeEnd,
            "durationSeconds": relativeEnd - sequence.rampIntervals[index].relativeStart,
        ])
        publishRampState(isActive: false, intervalCount: sequence.rampIntervals.count)
    }

    // MARK: - Marks

    /// Annotate the moment being shot: an in point, an out point, nothing else.
    ///
    /// **A mark changes no footage.** It opens no file, switches no frame rate,
    /// and costs the capture pipeline nothing — it is a note that says "come
    /// back to this stretch", recorded at whatever rate the run is already
    /// shooting at. That is why it is available in any mode and at any moment,
    /// where a burst is not.
    ///
    /// Wholly independent of `rampIntervals`: a mark can be opened before a
    /// burst and closed after it, or the other way round, and neither one's
    /// state is entangled with the other's.
    ///
    /// `seconds > 0` closes it on the phone's own timer, so the OUT lands even
    /// if the wrist that asked for it has gone to sleep.
    func toggleMarkInterval(seconds: Double = 0) {
        sessionQueue.async {
            guard self.activeSequence != nil, let startedAt = self.activeSequenceStartedAt else { return }
            if self.markIntervalActive {
                self.closeOpenMarkInterval(at: Date())
                return
            }
            self.openMarkInterval(at: Date(), sequenceStartedAt: startedAt)
            guard seconds > 0 else { return }
            self.markGeneration += 1
            let generation = self.markGeneration
            self.sessionQueue.asyncAfter(deadline: .now() + seconds) {
                // A later manual close (or a new mark) supersedes this timer;
                // the generation is what tells them apart.
                guard generation == self.markGeneration, self.markIntervalActive else { return }
                self.closeOpenMarkInterval(at: Date())
            }
        }
    }

    private func openMarkInterval(at date: Date, sequenceStartedAt: Date) {
        guard var sequence = activeSequence, !markIntervalActive else { return }
        let interval = LiveCaptureSequence.RampInterval(
            index: sequence.markIntervals.count,
            relativeStart: date.timeIntervalSince(sequenceStartedAt),
            relativeEnd: nil
        )
        sequence.markIntervals.append(interval)
        activeSequence = sequence
        markIntervalActive = true
        CaptureSessionLogger.shared.log("mark_in", [
            "index": interval.index,
            "atSeconds": interval.relativeStart,
        ])
        publishMarkState(isActive: true, count: sequence.markIntervals.count)
    }

    private func closeOpenMarkInterval(at date: Date) {
        guard var sequence = activeSequence,
              markIntervalActive,
              let sequenceStartedAt = activeSequenceStartedAt,
              let index = sequence.markIntervals.lastIndex(where: { $0.relativeEnd == nil })
        else { return }
        let relativeEnd = max(
            sequence.markIntervals[index].relativeStart,
            date.timeIntervalSince(sequenceStartedAt)
        )
        sequence.markIntervals[index].relativeEnd = relativeEnd
        activeSequence = sequence
        markIntervalActive = false
        CaptureSessionLogger.shared.log("mark_out", [
            "index": sequence.markIntervals[index].index,
            "atSeconds": relativeEnd,
            "durationSeconds": relativeEnd - sequence.markIntervals[index].relativeStart,
        ])
        publishMarkState(isActive: false, count: sequence.markIntervals.count)
    }

    private func publishMarkState(isActive: Bool, count: Int) {
        DispatchQueue.main.async {
            self.isMarkActive = isActive
            self.markIntervalCount = count
        }
    }

    private func publishRampState(isActive: Bool, intervalCount: Int) {
        let spans = (activeSequence?.rampIntervals ?? []).map {
            RampSpan(id: $0.index, start: $0.relativeStart, end: $0.relativeEnd)
        }
        DispatchQueue.main.async {
            self.isRampActive = isActive
            self.isRampHighRate = isActive
            self.rampIntervalCount = intervalCount
            self.markerCount = intervalCount
            self.rampSpans = spans
        }
    }

    /// Opens the next segment file at `resolution`/`frameRate`.
    ///
    /// Resolution is a parameter rather than `selectedResolution` because a
    /// ramp run can hold two: base segments at the shot's resolution, burst
    /// segments at a higher one so a punch-in has pixels to crop. Both were
    /// validated against the pinned lens before the run started.
    @discardableResult
    private func startNextSegment(resolution: CaptureResolution, frameRate: Int) -> Bool {
        guard let directory = activeSequenceDirectory else { return false }
        // Every segment records on the device the run started on: the burst
        // format is a format change, never an input change. The formats the
        // picker offers are exactly the ones this device can shoot without one
        // (see DeviceCapabilityMatrix).
        _ = applyCaptureFormat(resolution: resolution, fps: frameRate)
        #if os(iOS)
        // A new segment reuses the movie output connection; re-assert the
        // run-locked orientation so a fresh connection never records the wrong
        // way up and mid-run rotation can't flip later segments.
        CaptureRotation.apply(
            CaptureRotation.angle(for: activeSequenceOrientation ?? captureOrientation()),
            to: movieOutput.connection(with: .video))
        #endif
        applyVideoStabilization()
        publishFormat()

        #if os(iOS)
        // Unpinned runs only: don't start recording into a constituent
        // hand-off that hasn't landed yet.
        awaitConstituentSettle()
        #endif

        // Last look at the lens before the segment opens. The re-assert above
        // ran inside the format's configuration block, where the device cannot
        // yet report what the commit did to it; here it can. A segment that
        // would have opened on a hunting lens is repaired instead of recorded.
        verifyFocusHold(on: videoDevice)

        // The movie output's connection itself, not the format's word: a take
        // started on an inactive connection throws, an uncatchable abort. (The
        // 18 Pro's 09-20 Video abort, symbolicated as `liveConnections`, was
        // ProRes RAW's external-storage refusal instead — `isSensorDataFormat`
        // keeps that format out.) See `refuseDarkSegment`.
        guard awaitActiveConnection(movieOutput, timeout: 1.5) else {
            refuseDarkSegment(resolution: resolution, frameRate: frameRate)
            return false
        }

        let index = segmentURLs.count
        let url = directory.appendingPathComponent(String(format: "segment-%03d.mov", index))
        activeSegmentURL = url
        activeSegmentStartedAt = Date()
        // The honest stamp arrives from the writer's did-start callback; a
        // leftover from the previous segment must never masquerade as it.
        activeSegmentRecordedStartAt = nil
        activeRecordingFrameRate = frameRate
        activeRecordingResolution = resolution
        #if os(iOS)
        // Once more, last thing before the file opens. A burst segment is a
        // format switch, and assigning `activeFormat` rebuilds the capture
        // pipeline: a turn written to the movie connection before the switch
        // had landed did not survive it, so burst files came out at the right
        // size and rate with no rotation in their header (field report, #44).
        // Asserted here, after the focus check gave the commit time to land,
        // it is the value `startRecording` actually stamps.
        let segmentAngle = CaptureRotation.angle(for: activeSequenceOrientation ?? captureOrientation())
        let movieConnection = movieOutput.connection(with: .video)
        let rotationHeld = CaptureRotation.apply(segmentAngle, to: movieConnection)
        activeSegmentExpectedRotation = Int(segmentAngle)
        LLog("segment \(String(format: "%03d", index)) start: running=\(session.isRunning)"
            + " interrupted=\(session.isInterrupted) inputs=\(session.inputs.count)"
            + " fps=\(frameRate) \(resolution.label)"
            + " rotation=\(Int(segmentAngle))° conn=\(CaptureRotation.describe(movieConnection))"
            + (rotationHeld ? "" : " UNSUPPORTED"))
        #else
        LLog("segment \(String(format: "%03d", index)) start: running=\(session.isRunning)"
            + " inputs=\(session.inputs.count) fps=\(frameRate) \(resolution.label)")
        #endif
        movieOutput.startRecording(to: url, recordingDelegate: self)

        DispatchQueue.main.async {
            self.selectedFrameRate = frameRate
            // Published separately from `selectedResolution` rather than
            // overwriting it: that one is the *base* selection the format sheet
            // and `refreshCaptureOptions` own, and persisting a burst's
            // resolution into it would silently promote the whole shoot.
            self.activeSegmentResolution = resolution
            self.segmentCount = index + 1
            if let sequence = self.activeSequence, sequence.mode == .ramp {
                let highRate = frameRate != sequence.baseFrameRate
                self.isRampHighRate = highRate
                self.isRampActive = highRate
            }
        }
        return true
    }

    private func finishSegment(outputFileURL: URL) {
        guard var sequence = activeSequence,
              let startedAt = activeSequenceStartedAt,
              let segmentStartedAt = activeSegmentStartedAt,
              let frameRate = activeRecordingFrameRate
        else { return }

        let index = sequence.segments.count
        let relativeStart = segmentStartedAt.timeIntervalSince(startedAt)
        let relativeEnd = max(relativeStart, Date().timeIntervalSince(startedAt))
        // Honest stamps: where the file's frames actually sit on the run's
        // clock. The wall-clock bracket above stays for the UI strip and old
        // renderers; the warp compiler prefers these to measure the real
        // inter-file hole instead of estimating it.
        let recordedStart = activeSegmentRecordedStartAt?.timeIntervalSince(startedAt)
        let timing = Self.probeSegmentTiming(outputFileURL)
        let segment = LiveCaptureSequence.Segment(
            index: index,
            fileName: outputFileURL.lastPathComponent,
            frameRate: frameRate,
            relativeStart: relativeStart,
            relativeEnd: relativeEnd,
            recordedStart: recordedStart,
            recordedDuration: timing.duration,
            measuredFrameRate: timing.measuredFrameRate,
            steadyFrameRate: timing.steadyFrameRate,
            settleSeconds: timing.settleSeconds,
            // Stamped only when it differs from the sequence's locked
            // resolution, so a single-resolution shoot writes exactly the
            // sidecar it wrote before this feature existed.
            resolution: activeRecordingResolution.flatMap { recorded in
                let value = LiveCaptureSequence.Resolution(
                    width: recorded.width, height: recorded.height)
                return value == sequence.lockedResolution ? nil : value
            }
        )
        if let recordedStart, let recordedDuration = timing.duration {
            LLog(String(
                format: "segment %03d honest: %.3f +%.3fs (bracket %.3f–%.3f)",
                index, recordedStart, recordedDuration, relativeStart, relativeEnd))
        }
        #if os(iOS)
        // What the header says against what the run asked for — the check the
        // burst-rotation field report (#44) had to be made by eye.
        if let written = timing.rotationDegrees {
            let expected = activeSegmentExpectedRotation
            let matches = expected.map { CaptureRotation.quarterTurn(CGFloat($0)) == CGFloat(written) } ?? true
            LLog("segment \(String(format: "%03d", index)) rotation: written \(written)°"
                + (expected.map { " expected \($0)°" } ?? "")
                + (matches ? "" : " MISMATCH"))
        }
        activeSegmentExpectedRotation = nil
        #endif
        if let measured = timing.measuredFrameRate {
            // asked vs measured is the 98.14-for-100 gap; settle is how much
            // of it was the switch still landing inside this file.
            LLog(String(
                format: "segment %03d cadence: asked %d measured %.3f steady %.3f settle %.3fs",
                index, frameRate, measured,
                timing.steadyFrameRate ?? measured, timing.settleSeconds ?? 0))
        }
        sequence.segments.append(segment)
        activeSequence = sequence
        segmentURLs.append(outputFileURL)
        activeSegmentStartedAt = nil
        activeSegmentRecordedStartAt = nil
        activeSegmentURL = nil
        activeRecordingFrameRate = nil
        activeRecordingResolution = nil
    }

    /// What a finished segment file says about its own timing.
    private struct SegmentTiming {
        var duration: Double?
        var measuredFrameRate: Double?
        var steadyFrameRate: Double?
        var settleSeconds: Double?
        /// The display rotation the file's `preferredTransform` carries, as a
        /// connection angle (0/90/180/270) — the burst-rotation check.
        var rotationDegrees: Int?
    }

    /// The connection angle a movie's `preferredTransform` records. A
    /// connection at 0° writes identity; 90° (portrait) writes a quarter turn
    /// clockwise, which `atan2(b, a)` reads as +90.
    static func connectionAngle(ofTransform transform: CGAffineTransform) -> Int {
        let degrees = atan2(transform.b, transform.a) * 180 / .pi
        return Int(CaptureRotation.quarterTurn(degrees))
    }

    /// Timing of a finished segment file — the QuickTime header's own answers,
    /// read synchronously (milliseconds against the finalize that just
    /// completed on this queue). Every field is nil when the file can't say.
    private static func probeSegmentTiming(_ url: URL) -> SegmentTiming {
        final class Box: @unchecked Sendable { var timing = SegmentTiming() }
        let box = Box()
        let semaphore = DispatchSemaphore(value: 0)
        // userInitiated: the session queue blocks on this — a default-priority
        // task under it trips the Thread Performance Checker's inversion
        // warning (seen 2026-08-11).
        Task.detached(priority: .userInitiated) {
            defer { semaphore.signal() }
            let asset = AVURLAsset(url: url)
            guard let duration = try? await asset.load(.duration),
                  duration.seconds.isFinite, duration.seconds > 0
            else { return }
            let seconds = duration.seconds
            box.timing.duration = seconds
            guard let track = try? await asset.loadTracks(withMediaType: .video).first else { return }
            if let transform = try? await track.load(.preferredTransform) {
                box.timing.rotationDegrees = Self.connectionAngle(ofTransform: transform)
            }
            guard let measured = try? await track.load(.nominalFrameRate), measured > 0 else { return }
            box.timing.measuredFrameRate = Double(measured)
            guard let settle = settlePoint(in: headFrameDurations(asset, track)) else { return }
            let remaining = seconds - settle.seconds
            guard remaining > 0 else { return }
            // The head's own frames are the only ones off-cadence, so the
            // steady rate is what's left once they're taken off both sides.
            let total = Double(measured) * seconds
            box.timing.settleSeconds = settle.seconds
            box.timing.steadyFrameRate = (total - Double(settle.frames)) / remaining
        }
        semaphore.wait()
        return box.timing
    }

    /// Bound on the settle probe's head read. This runs on the sessionQueue at
    /// a segment boundary, so walking all 18k samples of a 12-minute base
    /// segment is not on the table — and the transient it looks for is four
    /// frames long.
    private static let settleProbeSampleLimit = 48

    /// The first frame intervals of a file, from sample REFERENCES — the
    /// reader hands back timing without decoding a single pixel (1.5–2 ms even
    /// on a 1.7 GB segment). Differenced from presentation stamps rather than
    /// read per-sample so it holds up whether or not the muxer wrote sample
    /// durations.
    private static func headFrameDurations(
        _ asset: AVURLAsset, _ track: AVAssetTrack
    ) -> [Double] {
        guard let reader = try? AVAssetReader(asset: asset) else { return [] }
        let output = AVAssetReaderSampleReferenceOutput(track: track)
        guard reader.canAdd(output) else { return [] }
        reader.add(output)
        guard reader.startReading() else { return [] }
        defer { reader.cancelReading() }
        // Collect DOUBLE the window. References arrive chunk-interleaved
        // rather than in presentation order (measured: 0, 0, 0.16, 0.08,
        // 0.04, 0.12 …), so sorting a tight window strands a later sample at
        // the end and invents one huge final interval — which read as "the
        // cadence never settles" on every base segment. Sorting a window
        // twice the size and keeping only its front half discards the
        // stragglers instead.
        var times: [Double] = []
        while times.count < settleProbeSampleLimit * 2,
              let sample = output.copyNextSampleBuffer() {
            let pts = CMSampleBufferGetPresentationTimeStamp(sample)
            if pts.isValid, pts.seconds.isFinite { times.append(pts.seconds) }
        }
        guard times.count >= 2 else { return [] }
        times.sort()
        // Strictly increasing: the reference output repeats the first stamp,
        // and a duplicate would read as a zero-length frame.
        var ordered: [Double] = []
        for time in times where ordered.last.map({ time > $0 }) ?? true {
            ordered.append(time)
            if ordered.count > settleProbeSampleLimit { break }
        }
        guard ordered.count >= 2 else { return [] }
        return zip(ordered.dropFirst(), ordered).map { $0 - $1 }
    }

    /// Where a file's cadence latches. `steady` is the median of the window's
    /// back half — past any head transient by construction — and the settle
    /// point is just after the last sampled frame that missed it.
    private static func settlePoint(in durations: [Double]) -> (seconds: Double, frames: Int)? {
        guard durations.count >= 8 else { return nil }
        let back = durations[(durations.count / 2)...].sorted()
        let steady = back[back.count / 2]
        guard steady > 0 else { return nil }
        var frames = 0
        for (offset, duration) in durations.enumerated()
        where abs(duration - steady) / steady > 0.25 {
            frames = offset + 1
        }
        guard frames < durations.count else { return nil }
        return (durations.prefix(frames).reduce(0, +), frames)
    }

    /// sessionQueue-confined. A segment whose movie connection stayed
    /// inactive is never started. Its size is tried against another size on
    /// the same lens: if that one lights, the refusal is the format's own —
    /// learned (`FormatOutputLedger`), alarmed, and the video menus rebuilt
    /// without it. The take then ends with what it has: nothing for a first
    /// segment (the take is refused and wound back), the segments before it
    /// for a burst switch.
    private func refuseDarkSegment(resolution: CaptureResolution, frameRate: Int) {
        let label = "\(resolution.label)@\(frameRate)"
        if let device = videoDevice {
            let dark = device.activeFormat
            if let contrast = movieContrast(on: device, avoiding: resolution, fps: frameRate),
               applyCaptureFormat(resolution: contrast, fps: frameRate),
               awaitActiveConnection(movieOutput, timeout: 1.5) {
                FormatOutputLedger.record(dark, on: device, output: AVCaptureMovieFileOutput.self)
                DeviceCapabilityMatrix.invalidateCache()
                capabilityMatrix = DeviceCapabilityMatrix.loadOrProbe(devices: allCaptureDevices())
                formatRefusalLearnedThisRun = true
                captureAlarm("format", "\(formatLabel(dark))@\(frameRate) on \(device.localizedName) left the movie"
                             + " output's connection inactive though the format lists it as supported — the segment"
                             + " was not started, and the menus stop offering it on this phone and OS",
                             ["camera": device.localizedName, "size": formatLabel(dark)])
            } else {
                captureAlarm("capture", "the movie output's connection stayed inactive on \(device.localizedName)"
                             + " at \(label) and at another size — the segment was not started")
            }
        }
        CaptureSessionLogger.shared.log("capture_refused", [
            "kind": "video", "reason": "movieConnection", "detail": label,
        ])
        if segmentURLs.isEmpty {
            resetLiveCaptureState()
        } else {
            // Stop's own order: the open burst and mark end where the run does.
            closeOpenRampInterval(at: Date())
            closeOpenMarkInterval(at: Date())
            isFinishingSequence = true
            completeLiveCapture()
        }
        if formatRefusalLearnedThisRun {
            formatRefusalLearnedThisRun = false
            refreshCaptureOptions()
            publishFormat()
        }
    }

    /// Another size `device` records at `fps` — the largest below
    /// `resolution`, else the largest — to tell a format's refusal from a
    /// connection that is simply down.
    private func movieContrast(on device: AVCaptureDevice, avoiding resolution: CaptureResolution, fps: Int) -> CaptureResolution? {
        let outputs = Self.outputsNeeded(stills: false)
        let sizes = Set(device.formats.compactMap { format -> CaptureResolution? in
            let subType = CMFormatDescriptionGetMediaSubType(format.formatDescription)
            guard !Self.proResFourCCs.contains(subType),
                  Self.format(format, on: device, feeds: outputs),
                  format.videoSupportedFrameRateRanges.contains(where: { Self.supportsFrameRate(Double(fps), in: $0) })
            else { return nil }
            #if os(iOS)
            guard !videoStabilizationRequested || stabilizationMode(for: format) != nil else { return nil }
            #endif
            let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
            let size = CaptureResolution(width: dims.width, height: dims.height)
            return size.width == resolution.width && size.height == resolution.height ? nil : size
        })
        return sizes.filter { $0.pixelCount < resolution.pixelCount }.max { $0.pixelCount < $1.pixelCount }
            ?? sizes.max { $0.pixelCount < $1.pixelCount }
    }

    private func completeLiveCapture() {
        guard let sequence = activeSequence,
              let directory = activeSequenceDirectory
        else {
            resetLiveCaptureState()
            return
        }

        let metadataURL = directory.appendingPathComponent("sequence.json")
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(sequence)
            try data.write(to: metadataURL, options: .atomic)
            let result = LiveCaptureResult(
                sequence: sequence,
                segmentURLs: segmentURLs,
                metadataURL: metadataURL
            )
            resetLiveCaptureState()
            DispatchQueue.main.async {
                self.isRecording = false
                self.recordingStartedAt = nil
                if let onFinishLiveCapture = self.onFinishLiveCapture {
                    onFinishLiveCapture(result)
                } else if let primaryVideoURL = result.primaryVideoURL {
                    self.onFinishVideo?(primaryVideoURL)
                }
            }
        } catch {
            resetLiveCaptureState()
            DispatchQueue.main.async {
                self.isRecording = false
                self.recordingStartedAt = nil
            }
        }
    }

    private func resetLiveCaptureState() {
        // Cleared FIRST: both the pin release and the base-rate restore
        // re-apply a resting format, and each should pick with the normal
        // preference, not the run's shared-rates one (the 2026-08-11 stop
        // log showed the release picking "(shared format)" and the restore
        // re-picking right after).
        sequenceSharedRampRates = []
        // A run that pinned a lens leaves the session on that constituent —
        // hand the optics device back before the resting format is re-pinned;
        // then let AE/AWB go if a hold is still standing (a run can end
        // mid-burst).
        #if os(iOS)
        releaseSequenceLensPin()
        #endif
        restoreBaseFrameRateIfNeeded()
        endSwitchExposureHold()
        // After the pin release and the resting-format re-pin, not before: both
        // re-apply a format, and holding focus through them keeps the idle
        // viewfinder still while the run winds down. Only then does the lens go
        // back to whatever should own it now (see releaseRunFocusLock).
        releaseRunFocusLock()
        timedBurstGeneration += 1
        activeSequence = nil
        activeSequenceDirectory = nil
        activeSequenceStartedAt = nil
        #if os(iOS)
        activeSequenceOrientation = nil
        #endif
        activeSegmentStartedAt = nil
        activeSegmentRecordedStartAt = nil
        activeRecordingFrameRate = nil
        activeRecordingResolution = nil
        activeSequenceBurstResolution = nil
        activeSegmentURL = nil
        segmentURLs = []
        pendingRampFrameRate = nil
        pendingRampResolution = nil
        isFinishingSequence = false
        DispatchQueue.main.async { self.activeSegmentResolution = nil }
        isDiscardingSequence = false
        rampIntervalActive = false
        markIntervalActive = false
        markGeneration += 1
        DispatchQueue.main.async {
            self.activeSequenceMode = nil
            self.isMarkActive = false
            self.markIntervalCount = 0
            self.markerCount = 0
            self.rampIntervalCount = 0
            self.segmentCount = 0
            self.isRampActive = false
            self.isRampHighRate = false
            self.activeBaseFrameRate = nil
            self.rampSpans = []
        }
    }

    private func restoreBaseFrameRateIfNeeded() {
        guard let sequence = activeSequence, sequence.mode == .ramp else { return }
        _ = applyCaptureFormat(resolution: selectedResolution, fps: sequence.baseFrameRate)
        publishFormat()
        DispatchQueue.main.async {
            self.selectedFrameRate = sequence.baseFrameRate
        }
    }

    // MARK: - Interval photos

    /// Starts an interval photo session. `frameCap` (Photo mode) auto-stops the
    /// session once that many stills have landed — 1 for a single snapshot, or
    /// the blend depth for a steadied burst that stacks in post. A capped burst
    /// runs at a faster fixed rate than an open-ended Interval shoot, so it
    /// allows a shorter minimum spacing.
    func startInterval(every seconds: Double, frameCap: Int? = nil) {
        let shapeSearch = shapeSearchTokenForNextRun
        shapeSearchTokenForNextRun = nil
        sessionQueue.async {
            guard self.intervalTimer == nil else { return }
            LLPerf.event("run start", frameCap != nil ? "photo" : "interval")
            if Self.stopsAtThermalCritical, ProcessInfo.processInfo.thermalState == .critical {
                LLog("capture: refused to start at thermal critical — the lens stabiliser parks there; let the device cool")
                CaptureSessionLogger.shared.log("capture_refused", ["kind": "interval", "reason": "tooHot"])
                return
            }
            // Same ordering rule as startRecording: both preview taps detach
            // inline before any capture work.
            self.detachTestCardTapNow()
            self.detachFramingTapNow()
            self.detachShapeTapNow()
            // One lens for the whole shoot (Steven, 2026-09-27: "a shoot must
            // never change lenses mid-shoot, even when switching to low
            // light"). The stop's own physical lens, pinned the way a video
            // sequence and a blend run are: no hand-off can reframe the run,
            // and a size only that lens has is really shot. A lens that cannot
            // take the run's size declines by itself, with a line; the combined
            // camera's switching is then locked for the run instead.
            let deviceBeforePin = self.videoDevice
            #if os(iOS)
            let pinnedBefore = self.sequenceLensPin != nil
            let chosenSize = self.stillsResolutionInEffect ?? self.selectedResolution
            if frameCap != nil, self.photoRunStaysOnOptics(resolution: chosenSize) {
                // A Photo shot (2026-09-27, measured on the 18 Pro): swapping the
                // stop's physical lens in for one still cost 0.3 s, a second of
                // that lens's exposure settling from scratch, and 0.6 s swapping
                // it back — two blackouts of the viewfinder per photo. The shot
                // is taken from the combined camera it is previewing on, with
                // its lens switching locked for the run: the still comes off the
                // constituent the preview shows, at the size the menu names,
                // and nothing reframes. The pin below stays for a size only that
                // lens has, and for every Interval and blend run.
                self.lockConstituentSwitchingForRun()
            } else {
                self.pinLensForSequence(
                    configurations: [(chosenSize, self.selectedFrameRate)],
                    stills: true)
                self.stillsRunHoldsLensPin = !pinnedBefore && self.sequenceLensPin != nil
                if self.sequenceLensPin == nil { self.lockConstituentSwitchingForRun() }
            }
            #endif
            // A lens that arrived comes up on the session's preset at zoom 1:
            // the run's size, its photo size and the stop's crop (2×, 8×) go
            // back on it even when the preset happens to land on the same size.
            self.assertStillsFormat(lensArrived: self.videoDevice !== deviceBeforePin)
            // The connection itself, not the format's word — see there.
            self.ensureStillsConnection()
            if frameCap == 1, let device = self.videoDevice {
                // One still: a hunt in flight is allowed to land, and nothing is
                // pinned — a lock taken and released around a single frame moved
                // the lens twice for no frame that could tell the difference.
                // Briefly: the combined camera's tele can report itself
                // adjusting for as long as anyone waits (2026-09-27, 16 Pro).
                self.awaitFocusSettle(on: device, timeout: 0.35)
            } else {
                // Same rule as a video take: the shot is in focus when the user
                // presses the shutter, so the lens stops there for the whole run.
                // An interval shoot is the least forgiving of the three — a hunt
                // three frames in is baked into the finished timelapse for good.
                self.lockFocusForRun(deviceChanged: self.videoDevice !== deviceBeforePin)
            }
            self.installRunThermalGuard()
            // Wait for AE/AWB to converge before the first shutter: the timer
            // fires at .now() so frame 0 is otherwise shot with whatever
            // exposure the sensor happened to be outputting at the press. Dark
            // scenes (high ISO, slow shutter) take the longest to converge —
            // exactly the scenes where a bad first frame is most visible.
            // Skip the wait when the user owns the exposure lock: they set it
            // exactly where they want it, and there's nothing for AE to do.
            #if os(iOS)
            if !self.exposureLocked, let device = self.videoDevice {
                // A single still waits a third of a second at most: its
                // preview has been metering the scene all along, and the
                // combined camera's tele reported "still settling" for the
                // whole 2 s budget on every shot (2026-09-27, 16 Pro) — the
                // system camera does not wait at all.
                self.awaitExposureSettle(on: device, timeout: frameCap == 1 ? 0.35 : 2.0)
            }
            #endif
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("interval-\(self.runIdentity.mint().uuidString)")
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            self.photoDirectory = directory
            self.photoURLs = []
            self.intervalWriter = FrameTimestampWriter(directory: directory)
            self.runStillsHEIC = self.resolveRunStillsHEIC()
            let conditions = self.captureConditions(
                format: self.processedStillsFormatName(), shapeSearch: shapeSearch)
            let projectID = self.runIdentity.current ?? self.runIdentity.mint()
            self.plainRunLog = PlainRunLog(
                sessionID: projectID.uuidString, conditions: conditions,
                isPhoto: frameCap != nil, intervalSeconds: seconds)
            LLPerf.event("capture fire", frameCap != nil ? "photo" : "interval")
            LLog("capture: \(frameCap != nil ? "photo" : "interval") — \(conditions.summary)")
            self.intervalFrameCap = frameCap
            self.intervalFramesRequested = 0
            self.intervalStillSizeNoted = false
            self.intervalStillsRefused = 0
            self.intervalStillRefusal = nil
            // What every still of this run is measured against: the size in
            // effect, which the menu shows (`checkDeliveredStill`).
            self.intervalStillExpected = Self.stillsSize(self.stillsResolutionInEffect ?? self.selectedResolution)
            self.intervalStillsShort = 0
            self.intervalStillShortDetail = nil
            self.intervalActive = true
            CaptureSessionLogger.shared.log("capture_start", [
                "kind": "interval",
                "intervalSeconds": seconds,
                "frameCap": frameCap ?? 0,
                "projectID": projectID.uuidString,
            ])
            DispatchQueue.main.async {
                self.photoCount = 0
                self.captureRunStartedAt = Date()
                self.liveExposure = nil
                self.isIntervalRunning = true
                LLPerf.event("run flag on", frameCap != nil ? "photo" : "interval")
            }
            let period = frameCap != nil ? max(0.05, seconds) : max(0.5, seconds)
            #if os(iOS)
            // One orientation per run: mixed EXIF orientations across a burst
            // would change post-rotation frame sizes and fail the blend
            // pipeline's size guard, so every tick stamps the pose the run
            // started in.
            let runOrientation = self.captureOrientation()
            #endif
            let timer = DispatchSource.makeTimerSource(queue: self.sessionQueue)
            timer.schedule(deadline: .now(), repeating: period)
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                // A capped session stops requesting once the whole burst is
                // out; the remaining stills are still in flight.
                if let cap = self.intervalFrameCap, self.intervalFramesRequested >= cap {
                    return
                }
                #if os(iOS)
                // Per-tick re-assert is cheap and heals any connection rebuild
                // mid-run; the value stays run-locked.
                CaptureRotation.apply(
                    CaptureRotation.angle(for: runOrientation),
                    to: self.photoOutput.connection(with: .video))
                #endif
                let settings = self.runStillsHEIC
                    ? AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
                    : AVCapturePhotoSettings()
                if let photoDimensions = self.selectedPhotoDimensions {
                    // Asked of the live output and format, never assumed:
                    // built against the iOS 27 SDK, a size either would refuse
                    // is an abort, not a dropped still (the 18 Pro, 4224×3024
                    // at 8×, 2026-09-26 — see `PhotoRequestPreflight`).
                    let fitted = PhotoRequestPreflight.dimensions(
                        photoDimensions, output: self.photoOutput, device: self.videoDevice)
                    if let size = fitted.dimensions {
                        settings.maxPhotoDimensions = size
                    }
                    if let note = fitted.note, !self.intervalStillSizeNoted {
                        self.intervalStillSizeNoted = true
                        LLog("capture: still size — \(note)")
                    }
                }
                #if os(iOS)
                settings.suppressShutterSound(for: self.photoOutput)
                #endif
                if let problem = PhotoRequestPreflight.connectionProblem(of: self.photoOutput, device: self.videoDevice) {
                    self.refuseIntervalStill(problem)
                    return
                }
                self.photoOutput.capturePhoto(with: settings, delegate: self)
                self.intervalFramesRequested += 1
                // Burst complete: stop the repeating timer now. The session
                // finalizes when the last requested still is written (see the
                // capture delegate).
                if let cap = self.intervalFrameCap, self.intervalFramesRequested >= cap {
                    self.intervalTimer?.cancel()
                    self.intervalTimer = nil
                }
            }
            timer.resume()
            self.intervalTimer = timer
        }
    }

    func stopInterval(source: CaptureSessionLogger.StopSource = .phone) {
        CaptureSessionLogger.shared.log("stop_requested", ["source": source.rawValue, "kind": "interval"])
        cancelScheduledStop()
        sessionQueue.async {
            self.finishIntervalOnQueue()
        }
    }

    /// sessionQueue-confined. Whether `output`'s video connection is active
    /// and enabled within `timeout` — a format or an input change settles in
    /// the session's own time, and a still or a take needs exactly this.
    private func awaitActiveConnection(_ output: AVCaptureOutput, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let connection = output.connection(with: .video), connection.isActive, connection.isEnabled {
                return true
            }
            if Date() >= deadline { return false }
            Thread.sleep(forTimeInterval: 0.02)
        }
    }

    /// sessionQueue-confined, before a Photo or Interval run's first still.
    /// A format can list the photo output as supported and still leave its
    /// connection inactive (`FormatOutputLedger`); asked here, the run steps
    /// down to the lens's next stills size rather than refusing every still.
    /// If the connection comes up there, the refusal is the format's own —
    /// learned, alarmed once, and the menus stop offering it. If it does not,
    /// the format is not to blame and nothing is learned; the tick's own check
    /// refuses the stills, as before.
    private func ensureStillsConnection() {
        guard let device = videoDevice, photoAspectPreviousPreset == nil,
              !awaitActiveConnection(photoOutput, timeout: 1.5) else { return }
        var dark = [device.activeFormat]
        for _ in 0..<2 {
            let dims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
            let size = CaptureResolution(width: dims.width, height: dims.height)
            guard let fallback = stillsFallback(on: device, for: size) else { break }
            LLog("capture: the photo output's connection stayed inactive on \(device.localizedName) at"
                 + " \(size.width)×\(size.height) — trying \(fallback.width)×\(fallback.height)")
            let wasStills = stillsCaptureActive
            stillsCaptureActive = true
            _ = applyCaptureFormat(resolution: fallback, fps: selectedFrameRate)
            stillsCaptureActive = wasStills
            if awaitActiveConnection(photoOutput, timeout: 1.5) {
                for format in dark {
                    FormatOutputLedger.record(format, on: device, output: AVCapturePhotoOutput.self)
                }
                stillsResolutionInEffect = fallback
                formatRefusalLearnedThisRun = true
                let sizes = dark.map { formatLabel($0) }.joined(separator: ", ")
                captureAlarm("format", "\(sizes) on \(device.localizedName) left the photo output's connection"
                             + " inactive though the format lists it as supported — this run shoots"
                             + " \(fallback.width)×\(fallback.height), and the menus stop offering \(sizes)"
                             + " on this phone and OS", ["camera": device.localizedName, "sizes": sizes])
                return
            }
            dark.append(device.activeFormat)
        }
        LLog("capture: the photo output's connection stayed inactive on \(device.localizedName) through"
             + " \(dark.count) format(s) — not a format's doing, nothing learned")
    }

    /// sessionQueue-confined. A still run shoots at the size the menu shows,
    /// whatever the screen's history: the session can be sitting on the
    /// 1920×1080 it configures with, or on whatever a pinned Holy Grail or
    /// Ladder run left behind — the 18 Pro did both for a week
    /// (docs/fieldtests/2026-09-26-18pro-crash-triage.md). Applied before the
    /// focus lock and the exposure settle, which then work on the real format.
    ///
    /// `lensArrived`: the run's lens pin has just swapped the input. The size
    /// alone cannot say whether the lens is ready then — the zoom and the
    /// photo size belong to the device that left — so the format is applied
    /// whatever size the new lens came up on.
    private func assertStillsFormat(lensArrived: Bool = false) {
        guard let device = videoDevice, photoAspectPreviousPreset == nil else { return }
        #if DEBUG
        if injectStillsFaultIfAsked(on: device) { return }
        #endif
        let chosen = stillsResolutionInEffect ?? selectedResolution
        let target = captureFormatMatch(for: device, resolution: chosen, fps: selectedFrameRate, stills: true) != nil
            ? chosen
            : (stillsFallback(on: device, for: chosen) ?? chosen)
        let dims = CMVideoFormatDescriptionGetDimensions(device.activeFormat.formatDescription)
        if lensArrived {
            LLog("capture: \(device.localizedName) joined on \(dims.width)×\(dims.height)"
                 + " — applying \(target.width)×\(target.height) and the stop's zoom before the first still")
        } else {
            guard dims.width != target.width || dims.height != target.height else { return }
            LLog("capture: the camera is on \(dims.width)×\(dims.height), not \(target.width)×\(target.height)"
                 + " — applying it before the first still")
        }
        let wasStills = stillsCaptureActive
        stillsCaptureActive = true
        _ = applyCaptureFormat(resolution: chosen, fps: selectedFrameRate)
        stillsCaptureActive = wasStills
    }

    #if DEBUG
    /// `LL_STILLS_FAULT=1080p` (DEBUG): the 18 Pro's week, on purpose — the
    /// run's camera goes onto a 1920×1080 video format behind the stills
    /// code's back, so `checkDeliveredStill` has a genuinely short still to
    /// catch. The proof that the alarm rings; never in a shipping build.
    private func injectStillsFaultIfAsked(on device: AVCaptureDevice) -> Bool {
        guard ProcessInfo.processInfo.environment["LL_STILLS_FAULT"] == "1080p",
              let format = device.formats.first(where: { format in
                  let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
                  return dims.width == 1920 && dims.height == 1080
                      && !Self.proResFourCCs.contains(CMFormatDescriptionGetMediaSubType(format.formatDescription))
              })
        else { return false }
        do {
            try device.lockForConfiguration()
            device.activeFormat = format
            device.unlockForConfiguration()
        } catch {
            LLog("LL_STILLS_FAULT: could not lock \(device.localizedName) — \(error.localizedDescription)")
            return false
        }
        if let smallest = format.supportedMaxPhotoDimensions.min(by: { $0.width * $0.height < $1.width * $1.height }) {
            photoOutput.maxPhotoDimensions = smallest
        }
        selectedPhotoDimensions = nil
        LLog("LL_STILLS_FAULT: \(device.localizedName) put on 1920×1080 behind the stills code's back")
        return true
    }
    #endif

    /// Every alarm this controller raises goes through here: one word to grep
    /// in the console ("ALARM"), one `capture_alarm` event in the session log.
    /// Steven chose logs and reports over anything on screen (2026-09-26);
    /// `shoot.py audit` pulls and reads both.
    private func captureAlarm(_ kind: String, _ message: String, _ details: [String: Any] = [:]) {
        LLog("ALARM \(kind): \(message)")
        var fields = details
        fields["kind"] = kind
        fields["message"] = message
        CaptureSessionLogger.shared.log("capture_alarm", fields)
    }

    /// sessionQueue-confined. Every Photo/Interval still, measured against the
    /// size the run chose — from the file itself, not from what was asked for.
    /// The check that would have caught the 18 Pro's week of 1080p on its
    /// first frame, whatever the cause: a lens, a firmware, a format this code
    /// has never met. Alarms once a run; `finishIntervalOnQueue` counts.
    private func checkDeliveredStill(_ photo: AVCapturePhoto, data: Data) {
        guard let expected = intervalStillExpected else { return }
        let delivered: StillsSizing.Size
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? Int,
           let height = properties[kCGImagePropertyPixelHeight] as? Int {
            delivered = StillsSizing.Size(width: width, height: height)
        } else {
            let dims = photo.resolvedSettings.photoDimensions
            delivered = StillsSizing.Size(width: Int(dims.width), height: Int(dims.height))
        }
        guard StillsSizing.isShort(delivered: delivered, expected: expected) else { return }
        intervalStillsShort += 1
        guard intervalStillsShort == 1 else { return }
        let camera = videoDevice.map { "\($0.localizedName), format \(formatLabel($0.activeFormat))" } ?? "no camera"
        let detail = "a still came out \(delivered) — the run chose \(expected) (\(camera))"
        intervalStillShortDetail = detail
        captureAlarm("capture", detail, ["delivered": delivered.description, "chosen": expected.description])
        plainRunLog?.issues.append(CaptureExposureLog.Issue(
            at: Date(), windowIndex: max(photoURLs.count - 1, 0), kind: "resolution", severity: "error",
            detail: detail))
    }

    private func formatLabel(_ format: AVCaptureDevice.Format) -> String {
        let dims = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        return "\(dims.width)×\(dims.height)"
    }

    /// sessionQueue-confined. A still the photo output would refuse is not
    /// asked for — built against the iOS 27 SDK, the refusal is an abort. An
    /// Interval run skips the tick and carries on (a connection can come back);
    /// a Photo asks for nothing more and finishes once what it did ask for has
    /// landed, so the shutter never waits on a still that will not come.
    private func refuseIntervalStill(_ problem: String) {
        intervalStillsRefused += 1
        if intervalStillsRefused == 1 {
            intervalStillRefusal = problem
            LLog("capture: still refused — \(problem)")
            CaptureSessionLogger.shared.log("capture_refused", [
                "kind": intervalFrameCap != nil ? "photo" : "interval",
                "reason": "photoRequest",
                "detail": problem,
            ])
            plainRunLog?.issues.append(CaptureExposureLog.Issue(
                at: Date(), windowIndex: nil, kind: "refused", severity: "error", detail: problem))
        }
        guard intervalFrameCap != nil else { return }
        intervalTimer?.cancel()
        intervalTimer = nil
        intervalFrameCap = intervalFramesRequested
        if photoURLs.count >= intervalFramesRequested {
            finishIntervalOnQueue(reason: "refused")
        }
    }

    /// sessionQueue-confined. Cancels the timer, emits the captured stills and
    /// clears interval state — exactly once (guarded by `intervalActive`), so a
    /// cap-reached finish and a user stop never double-emit. A single frame is
    /// valid output (Photo mode's snapshot), so there is no minimum-frame floor.
    private func finishIntervalOnQueue(dropTrailing: Int = 0, reason: String = "user") {
        guard self.intervalActive else { return }
        self.intervalActive = false
        self.intervalTimer?.cancel()
        self.intervalTimer = nil
        self.removeRunThermalGuard()
        let wasHolyGrail = self.holyGrailActive
        self.endHolyGrailIfActive()
        #if os(iOS)
        // The run's one lens is given back (or the combined camera's switching
        // unlocked) once its last still is in — the blend path's order.
        self.restoreConstituentSwitchingAfterRun()
        if self.stillsRunHoldsLensPin {
            self.stillsRunHoldsLensPin = false
            self.releaseSequenceLensPin()
            self.publishFormat()
        }
        #endif
        if self.formatRefusalLearnedThisRun {
            self.formatRefusalLearnedThisRun = false
            self.refreshCaptureOptions()
            self.publishFormat()
        }
        self.releaseRunFocusLock()
        // Closed before the finish handler runs: registration copies the
        // sidecar from beside the frames, and it must be complete by then.
        self.intervalWriter?.close()
        self.intervalWriter = nil
        self.writePlainRunLog(endReason: reason, dropTrailing: dropTrailing)
        // A thermal stop trims the tail — the stills the lens moved in (see
        // `tooHotTrailingWindows`), with their sidecar lines.
        if dropTrailing > 0, !self.photoURLs.isEmpty {
            let count = min(dropTrailing, self.photoURLs.count)
            for url in self.photoURLs.suffix(count) {
                try? FileManager.default.removeItem(at: url)
            }
            self.photoURLs.removeLast(count)
            if let directory = self.photoDirectory {
                try? FrameTimestamps.dropTrailingEntries(count: count, in: directory)
            }
            LLog("interval: too hot — run ended, last \(count) still(s) discarded")
        }
        let urls = self.photoURLs
        if self.intervalStillsRefused > 0 {
            LLog("capture: \(self.intervalStillsRefused) still(s) refused this run — "
                 + (self.intervalStillRefusal ?? "?"))
        }
        if self.intervalStillsShort > 0 {
            self.captureAlarm("capture", "\(self.intervalStillsShort) of \(urls.count) still(s) came out short"
                              + " this run — \(self.intervalStillShortDetail ?? "?")")
        }
        self.intervalStillExpected = nil
        CaptureSessionLogger.shared.log(
            "capture_end",
            ["kind": wasHolyGrail ? "holyGrail" : "interval", "frameCount": urls.count,
             "endReason": reason, "stillsRefused": self.intervalStillsRefused,
             "stillsShort": self.intervalStillsShort])
        self.intervalFrameCap = nil
        self.intervalFramesRequested = 0
        DispatchQueue.main.async {
            self.isIntervalRunning = false
            LLPerf.event("run flag off", "interval finished")
            if urls.count >= 1 {
                self.onFinishPhotos?(urls)
            }
        }
    }

    /// sessionQueue-confined. The plain still path's `capture_log.json`,
    /// written into the staging directory so registration carries it into
    /// the project's `source/` (the same file, same place, the blend
    /// pipelines write). One document per run, Photo or Interval.
    private func writePlainRunLog(endReason: String, dropTrailing: Int) {
        guard var run = self.plainRunLog, let directory = self.photoDirectory else { return }
        self.plainRunLog = nil
        if dropTrailing > 0 { run.entries.removeLast(min(dropTrailing, run.entries.count)) }
        run.conditions.thermalStateAtEnd = LiveBlendController.thermalStateName()
        if run.conditions.thermalStateAtEnd != run.conditions.thermalState {
            run.issues.append(CaptureExposureLog.Issue(
                at: Date(), windowIndex: nil, kind: "thermal", severity: "info",
                detail: "\(run.conditions.thermalState ?? "?") → \(run.conditions.thermalStateAtEnd ?? "?") over the run"))
        }
        let dimensions = self.selectedPhotoDimensions
        let session = CaptureExposureLog.Session(
            sessionID: run.sessionID,
            deviceModel: LiveBlendController.deviceModelIdentifier(),
            captureMode: run.isPhoto ? "photo" : "interval",
            blendMode: "off",
            captureFlat: FlatCapture.isEnabled(.stills),
            cameraName: self.videoDevice?.localizedName ?? "unknown camera",
            captureWidth: dimensions.map { Int($0.width) },
            captureHeight: dimensions.map { Int($0.height) },
            intervalSeconds: run.isPhoto ? nil : run.intervalSeconds,
            endReason: endReason,
            startedAt: run.startedAt,
            endedAt: Date(),
            frames: run.entries,
            issues: run.issues.isEmpty ? nil : run.issues,
            conditions: run.conditions)
        if CaptureExposureLog.write(session, toDirectory: directory) == nil {
            LLog("capture: could not write \(CaptureExposureLog.sessionFileName) for the run")
        }
    }

    /// sessionQueue-confined. Runs `work` once the ramp's seeded exposure has
    /// had time to take effect — immediately when the seed did not move the
    /// device far enough to matter, which is the common case.
    ///
    /// The delay exists because the seed is now a *re-split* of what AE was
    /// delivering rather than a copy of it (see `seedHolyGrailRamp`): in the
    /// dark it can swap 1/17 s ISO 3200 for 0.7 s ISO 270, and firing the first
    /// shutter into that transition would trade one preview-shaped frame for
    /// one half-latched frame. The delay is consumed here, so a run that never
    /// reaches this point cannot leave it armed for the next one.
    ///
    /// A non-zero hold is only ever a Holy Grail one, so `holyGrailActive` is
    /// what says the run is still there when it elapses. It has to be checked:
    /// a screen exit or a session reconfiguration inside the hold tears the run
    /// down, and starting a controller that has already finished leaves it
    /// firing into a stopped session for as long as the screen is up
    /// (`window N captured=0/1 … Capture failed`, forever). Observed on the
    /// 2026-08-26 bench before this guard existed.
    private func afterHolyGrailSeedSettles(_ work: @escaping () -> Void) {
        let wait = holyGrailSeedSettleSeconds
        holyGrailSeedSettleSeconds = 0
        guard wait > 0 else {
            #if os(iOS)
            retryHolyGrailSeedIfNeeded()
            #endif
            work()
            return
        }
        LLog(String(format: "holygrail: holding %.2fs for the seeded exposure to latch", wait))
        sessionQueue.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self else { return }
            guard self.holyGrailActive else {
                LLog("holygrail: seed hold abandoned — the run ended inside it")
                return
            }
            #if os(iOS)
            self.retryHolyGrailSeedIfNeeded()
            #endif
            work()
        }
    }

    // MARK: - Holy Grail (auto-ramping interval)

    // iOS/iPadOS only, and not by omission: the ramp needs a numeric exposure
    // envelope (`format.min/maxExposureDuration`, `min/maxISO`), manual
    // exposure (`setExposureModeCustom`), per-frame EXIF off the capture
    // (`AVCapturePhoto.metadata`) and Bayer RAW — none of which AVFoundation
    // offers on macOS. The capture screen hides the RAMP dial there rather
    // than pretending a webcam can do this.
    #if os(iOS)

    /// How long to give a custom exposure to take effect before firing the
    /// shutter, when the device doesn't report the latch itself. The ISP needs
    /// a few frames for a large ISO move; 0.3 s covers it at every rate the
    /// photo configuration runs at.
    private static let holyGrailSettleSeconds: TimeInterval = 0.3

    /// sessionQueue-confined. Seeds the ramp from the exposure AE is delivering
    /// right now, so the first frame is already correct and the 1/3-stop limit
    /// costs nothing at the head of the shoot.
    private func seedHolyGrailRamp(interval: TimeInterval, rung: Rung? = nil) {
        guard let device = videoDevice else {
            holyGrailEngine = nil
            holyGrailLimits = nil
            holyGrailSeedSettleSeconds = 0
            holyGrailSeedNeedsRetry = false
            return
        }
        let formatLimits = holyGrailHardwareLimits(for: device, interval: interval)
        // Ladder: the rung's box, cut from the format's envelope. Everything
        // below — the seed's split, the engine's limits — works inside it.
        let limits = rung?.exposureBox(within: formatLimits) ?? formatLimits
        holyGrailLimits = limits
        let metered = HolyGrailRampEngine.ExposureTarget(
            shutterSeconds: device.exposureDuration.seconds, iso: device.iso)
        // AE metered through the iris IT chose; the run locks the policy's
        // (`CaptureAperturePolicy`, a variable-aperture lens only). The same
        // light through a smaller hole needs more gain — f/1.48 → f/1.8 is
        // +0.56 stop — or frame 0 of every shoot on that lens lands under.
        var meteredGain = metered.lightGain
        let meteredAperture = device.lensAperture
        if meteredAperture.isFinite, meteredAperture > 0, limits.aperture > 0,
           abs(limits.aperture / meteredAperture - 1) > 0.005 {
            let ratio = pow(Double(limits.aperture / meteredAperture), 2)
            meteredGain *= ratio
            LLog(String(format: "holygrail: aperture locks f/%.2f (AE metered at f/%.2f) — seed gain ×%.2f",
                        Double(limits.aperture), Double(meteredAperture), ratio))
        }
        // AE's *exposure* is right; AE's *split* is not ours to inherit.
        //
        // What the device is delivering here is metered for the live preview,
        // whose shutter can never be longer than one preview frame — 1/17 s on
        // the photo configuration. In daylight that costs nothing (AE is
        // nowhere near the ceiling), but in the dark AE has to buy the whole
        // exposure in ISO: the 2026-08-23 Prague run opened at 1/17 s ISO 3200
        // and settled on 1 s ISO 320 two frames later. Same light gain, ten
        // times the noise — and at ISO 3200 the clipped black floor lifts the
        // blue channel hardest (blue carries the largest white-balance gain),
        // so frame 0 of that shoot renders violet while every frame after it is
        // clean. Re-splitting the same gain through the run's own shutter-first
        // policy puts the first frame on the exposure the ramp would have
        // chosen anyway, instead of leaving one preview-shaped frame at the
        // head of every dark shoot.
        let seed = HolyGrailRampEngine.split(gain: meteredGain, limits: limits)
        let seedMoveStops = abs(log2(max(seed.shutterSeconds, 1e-6)
                                      / max(metered.shutterSeconds, 1e-6)))
        if seedMoveStops > 0.17 {
            LLog(String(format: """
                holygrail: re-split the AE seed — metered %.4fs ISO %.0f, \
                seeding %.4fs ISO %.0f (same gain, %.1f stops off the shutter)
                """, metered.shutterSeconds, Double(metered.iso),
                seed.shutterSeconds, Double(seed.iso), seedMoveStops))
        }
        // A move this big needs the ISP to catch up before the shutter fires;
        // anything smaller is inside the noise of an ordinary window step.
        holyGrailSeedSettleSeconds = seedMoveStops > 0.5 ? Self.holyGrailSettleSeconds : 0
        var engine = HolyGrailRampEngine(seed: seed, limits: limits)
        // The 2026-08-25 fixes, on for every Dynamic run. Anchor drift walks
        // the seed rendering onto the device AE's own opinion at 1/20 stop a
        // window (the frozen anchor turned a 2 h dawn 6.1 stops dark); the
        // gate stops the servo flip-flopping between the ISP's coarse
        // short-shutter latch states (13 oscillation events, same dawn).
        // Values from the bench diagnosis; the test-card scripted ramp is
        // the tuning rig.
        engine.anchorDriftPerStep = 0.05
        engine.deadbandStops = 0.12
        engine.dwellSteps = 3
        engine.reversalRefractorySteps = 10
        // The runaway net, on for every Dynamic and Ladder run: the ramp may
        // not put clearly more of the frame at white than the shoot opened
        // with, whatever the two meters believe. On 2026-09-28 the 18 Pro
        // telephoto's meters read the ramp's own ISO as a darkening scene and
        // the shoot ran from ISO 19 to 7,680 in 2.6 minutes. Relative to the
        // opening since 2026-10-02 — see `HolyGrailRampEngine.highlightHoldExcess`.
        engine.highlightGuardEnabled = true
        holyGrailEngine = engine
        holyGrailGainByWindow = [:]
        holyGrailLoggedHighlightState = .off
        holyGrailReadoutWasRed = false
    }

    /// sessionQueue-confined. The envelope the ramp may move inside.
    ///
    /// Two ceilings, and the tighter wins: the format's own
    /// `maxExposureDuration` (1.0 s on every iPhone 16 Pro format — there is
    /// no multi-second native exposure to reach for), and the interval itself.
    /// A shutter longer than the gap between frames would starve the timer and
    /// silently stretch the shoot, so it is bounded to most of the interval.
    private func holyGrailHardwareLimits(
        for device: AVCaptureDevice, interval: TimeInterval
    ) -> HolyGrailRampEngine.HardwareLimits {
        let format = device.activeFormat
        let hardwareCeiling = format.maxExposureDuration.seconds
        let intervalCeiling = max(0.05, interval - Self.holyGrailSettleSeconds)
        let ceiling = max(format.minExposureDuration.seconds, min(hardwareCeiling, intervalCeiling))
        return HolyGrailRampEngine.HardwareLimits(
            minShutter: format.minExposureDuration,
            maxShutter: HolyGrailRampEngine.time(ceiling),
            minISO: format.minISO,
            maxISO: format.maxISO,
            // The aperture every exposure write will lock — the policy's on a
            // variable lens (iOS 27), the lens's own fixed one otherwise — so
            // the EV maths and the frames' EXIF agree.
            aperture: lockedLensAperture(for: format) ?? device.lensAperture)
    }

    /// How a window's worth of frames reported the scene.
    ///
    /// Both cases are **scene-referred**: neither can be moved by the exposure
    /// the ramp itself chose. That is the property the 2026-08-15 iPad runaway
    /// was missing — measuring through our own exposure meant darkening a
    /// frame "proved" the scene had brightened, and the ramp chased itself
    /// 9.7 stops down at exactly 1/3 stop per frame until the shutter floored.
    enum HolyGrailMeasurement {
        /// Mean linear luma of the delivered image (video-tap path). Compared
        /// against a fixed mid-grey reference; the anchor absorbs the constant.
        case luma(Double)
        /// EXIF APEX brightness, straight off the meter (RAW path).
        case apexBrightness(Double)
    }

    /// sessionQueue-confined. The one place the ramp moves: measure, step,
    /// write the sidecar line, publish.
    ///
    /// `delivered` is the pair the window's frames were actually taken at
    /// (the buffers' own EXIF). Without it the device's pair *right now*
    /// stands in — the next window's write has not been made yet, so that is
    /// still the exposure the closed window ran at. **Never the engine's
    /// target.** Read against the target, the luma route is scene-referred
    /// only while the camera obeys; on 2026-09-04 a refused ramp chased its
    /// own steps 7.9 stops into the 12 Pro's shutter floor over a correctly
    /// exposed dusk (`docs/fieldtests/2026-09-04-ladder-readout-runaway.md`).
    private func advanceHolyGrailRamp(
        frame: Int, delivered: (shutter: Double, iso: Double)?, measurement: HolyGrailMeasurement?,
        highlights: HolyGrailRampEngine.HighlightReading? = nil
    ) {
        guard let limits = holyGrailLimits, holyGrailEngine != nil,
              let measurement
        else { return }
        let pair: (shutter: Double, iso: Double)? = delivered ?? videoDevice.flatMap { device in
            let shutter = device.exposureDuration.seconds
            let iso = Double(device.iso)
            return shutter > 0 && shutter.isFinite && iso > 0 ? (shutter, iso) : nil
        }
        // Both routes end in "the EV that would correctly expose this scene".
        let measuredEV: Double
        switch measurement {
        case .apexBrightness(let brightness):
            measuredEV = HolyGrailMetering.sceneEV100(apexBrightness: brightness)
        case .luma(let luma):
            guard let pair else {
                LLog("holygrail: window \(frame) has no delivered exposure to read its luma against — holding")
                return
            }
            measuredEV = HolyGrailMetering.sceneEV100(
                meanLinearLuma: luma, deliveredShutterSeconds: pair.shutter,
                iso: Float(pair.iso), aperture: limits.aperture)
        }

        // The device AE's own opinion of the scene — absolute, bias-inclusive
        // and available even under custom exposure. The anchor drifts toward
        // it, the Ladder resolves its rungs on it, and the readout prints it;
        // without a reading the anchor simply holds and the rung stays.
        var aeSceneEV: Double?
        if let device = videoDevice, let pair {
            let offset = Double(device.exposureTargetOffset)
            aeSceneEV = HolyGrailMetering.sceneEV100(
                shutterSeconds: pair.shutter, iso: Float(pair.iso),
                aperture: limits.aperture, exposureTargetOffset: offset.isFinite ? offset : 0)
        }
        holyGrailEngine?.advance(
            measuredEV: measuredEV, limits: limits, aeSceneEV: aeSceneEV, highlights: highlights)
        if let gap = holyGrailEngine?.aeGapEV, abs(gap) > 0.5, frame % 100 == 0 {
            LLog(String(format: "holygrail: anchor drifting — aim sits %+.2f stops off AE", gap))
        }
        noteHighlightGuardTransition(window: frame, limits: limits)
        holyGrailLastDelivered = pair
        holyGrailLastSceneEV = aeSceneEV
        holyGrailLastMeasurement = measurement

        // The sidecar carries the DELIVERED pair — what its schema says an
        // exposure time is. It used to carry the command, silently, which is
        // how the runaway had to be reconstructed by pairing two files.
        holyGrailWriter?.append(FrameTimestamps.Entry(
            frame: frame,
            captureTime: Date(),
            shutter: pair?.shutter ?? 0,
            iso: pair?.iso ?? 0,
            ev: holyGrailEngine?.smoothedEV ?? measuredEV))

        publishHolyGrailState()
    }

    /// sessionQueue-confined. A blend window is opening: the exposure chosen
    /// here is held for every frame this window averages.
    ///
    /// Honest limitation: the exposure is applied as the window opens, so the
    /// first frames it collects can still be carrying the previous one while
    /// the ISP latches (~0.3 s). The ramp moves at most 1/3 stop per window,
    /// which bounds that error to a third of a stop on a minority of the
    /// window's frames — visible in the log, not in the picture.
    private func rampHolyGrailBlendWindow(index: Int, scene: BlendWindowScene?) {
        guard holyGrailActive, holyGrailEngine != nil else { return }
        // Measure the window that just ended — it ran at the exposure we set
        // last time — then step, then apply for the window now opening. With
        // no measurement (a window that saw no frames) the ramp holds where it
        // is rather than guessing. RAW frames carry a meter reading of their
        // own (APEX brightness); the video tap's meter is the sampled luma,
        // read against the pair the frames were taken at.
        let measurement: HolyGrailMeasurement? = scene.flatMap { scene in
            if holyGrailPipelineIsRAW, let brightness = scene.apexBrightness {
                return .apexBrightness(brightness)
            }
            if let luma = scene.meanLinearLuma { return .luma(luma) }
            return nil
        }
        let delivered: (shutter: Double, iso: Double)? = scene.flatMap { scene in
            guard let shutter = scene.deliveredShutterSeconds, let iso = scene.deliveredISO,
                  shutter > 0, iso > 0 else { return nil }
            return (shutter, iso)
        }
        // The frames' highlights, stamped with the light they were shot at —
        // which the ramp knows exactly, because it wrote it as their window
        // opened. A reading from before the ramp last moved is then never
        // answered as if it described the frames being shot now.
        let highlights = scene?.highlights.map { reading -> HolyGrailRampEngine.HighlightReading in
            var stamped = reading
            stamped.gain = holyGrailGainByWindow[reading.window]
            return stamped
        }
        advanceHolyGrailRamp(
            frame: index, delivered: delivered, measurement: measurement, highlights: highlights)
        advanceLadder(window: index)
        let outcome = applyHolyGrailExposure()
        noteHolyGrailApply(outcome, stage: "window \(index)")
        if outcome == .applied, let written = holyGrailAppliedExposure.target {
            holyGrailGainByWindow[index] = HolyGrailRampEngine.lightGain(
                shutterSeconds: written.duration.seconds, iso: written.iso)
            // A reading is never more than a few windows late; a short memory.
            holyGrailGainByWindow = holyGrailGainByWindow.filter { $0.key > index - 16 }
        }
        repaceHolyGrailAutoInterval()
        snapshotHolyGrailRecord(scene: scene)
    }

    /// sessionQueue-confined. The highlight guard's trail: one console line
    /// and one `capture_log.json` issue per change of what it is doing —
    /// holding the ramp under its highlights, stepping down off a clip, or
    /// clear again — never one per window.
    private func noteHighlightGuardTransition(window: Int, limits: HolyGrailRampEngine.HardwareLimits) {
        guard let engine = holyGrailEngine else { return }
        let state = engine.highlightState
        guard state != holyGrailLoggedHighlightState else { return }
        let previous = holyGrailLoggedHighlightState
        holyGrailLoggedHighlightState = state
        // The first "clear" of a run is the guard arming, not news.
        if previous == .off, state == .clear { return }
        let reading = engine.lastHighlightReading
        let readingText = reading.map {
            String(format: "%.0f%% of the frame at white (opened at %.0f%%), %.0f%% within ⅓ stop (window %d, peak %.3f)",
                   $0.clippedFraction * 100, (engine.highlightOpening ?? $0.clippedFraction) * 100,
                   $0.hotFraction * 100, $0.window, $0.peak ?? .nan)
        } ?? "no reading"
        let ceilingText = engine.highlightCeilingGain.map {
            String(format: "ceiling EV %.1f",
                   HolyGrailRampEngine.sceneEV100(forGain: $0, aperture: limits.aperture))
        } ?? "no ceiling"
        let detail: String
        let severity: String
        switch state {
        case .darkening:
            detail = "highlights clipping — \(readingText) · \(ceilingText) — stepping down"
            severity = "warning"
        case .holding:
            detail = "highlights holding — \(readingText) · \(ceilingText) — the ramp adds no more light"
            severity = "info"
        case .clear, .off:
            detail = "highlights clear — \(readingText) · \(ceilingText)"
            severity = "info"
        }
        LLog("holygrail: \(detail) · window \(window)")
        noteRunIssue(kind: "highlights", severity: severity, detail: detail)
    }

    // MARK: - Light Ladder

    /// The rung the run is on, or nil outside a Ladder run. sessionQueue.
    private var ladderActiveRung: Rung? {
        guard let ladder = ladderRequestedForRun, let index = ladderRungIndex,
              index < ladder.rungs.count else { return nil }
        return ladder.rungs[index]
    }

    /// sessionQueue-confined. Resolves the opening rung from the live
    /// preview's metering — the same EV the seed re-splits — so the run opens
    /// on the rung the light is actually on, never the middle of the table.
    private func armLadder(_ ladder: LightLadder) -> Rung {
        let normalized = ladder.normalized()
        var selector = LightLadderSelector(ladder: normalized)
        let ev = ladderPreviewEV ?? sceneExposureValue()
        let index = selector.resolve(ev: ev)
        ladderRequestedForRun = normalized
        ladderSelector = selector
        ladderRungIndex = index
        ladderChangeCount = 0
        ladderPacing = nil
        // A rung states the exposure box; the operator's ±EV bias has no part
        // in a Ladder run (design 2a) — the slider isn't drawn, and a value
        // left over from a Dynamic shoot must not leak in.
        holyGrailBiasStops = 0
        DispatchQueue.main.async { if self.holyGrailBias != 0 { self.holyGrailBias = 0 } }
        let rung = normalized.rungs[index]
        let evText = ev.map { String(format: "%.1f", $0) } ?? "none"
        LLog("ladder: armed '\(normalized.name)' on '\(rung.name)' (scene EV \(evText)) — every \(rung.intervalSeconds)s, blend \(rung.blendFrames)")
        return rung
    }

    /// sessionQueue-confined. One window's rung resolution, as the window
    /// opens — between frames, never inside one. Which rung the smoothed scene
    /// EV selects (3-window average, ±0.5 EV switching band); on a change, the
    /// new exposure box for the servo — which walks there from where it is at
    /// ≤ ⅓ stop per window, so a boundary never steps the exposure — and the
    /// rung's pacing through the processing governor: depth yields first, then
    /// the interval stretches, and a rung's EVERY is never shortened (D2).
    private func advanceLadder(window index: Int) {
        guard let ladder = ladderRequestedForRun, var selector = ladderSelector,
              holyGrailEngine != nil else { return }
        let before = ladderRungIndex
        // Resolved on the AE's absolute scene EV (the delivered pair plus the
        // meter's offset) — the scale the rungs are authored on. The engine's
        // smoothed EV is anchored: right about CHANGE, offset in level, and
        // on a refused ramp it follows the engine's own steps — on 2026-09-04
        // it read 19.6 mid-dusk and stepped the Ladder up to Daylight.
        let next = selector.resolve(ev: holyGrailLastSceneEV)
        let changed = selector.changedOnLastResolve
        ladderSelector = selector
        ladderRungIndex = next
        let rung = ladder.rungs[next]

        if changed {
            ladderChangeCount += 1
            if let device = videoDevice {
                let format = holyGrailHardwareLimits(for: device, interval: rung.intervalSeconds)
                let box = rung.exposureBox(within: format)
                holyGrailLimits = box
                holyGrailEngine?.reclamp(to: box)
            }
            let direction = (before ?? next) < next ? "down" : "up"
            let evText = String(format: "%.2f", selector.lastSmoothedEV ?? .nan)
            LLog("ladder: stepped \(direction) to '\(rung.name)' at window \(index) (scene EV \(evText)) — every \(rung.intervalSeconds)s, blend \(rung.blendFrames)")
            noteRunIssue(
                kind: "ladder", severity: "info",
                detail: "stepped \(direction) to '\(rung.name)' (scene EV \(evText)) — every \(rung.intervalSeconds)s, blend \(rung.blendFrames)")
        }

        // Pacing. The RAW path's AIMD governor takes the rung's ask as its
        // maximum and answers with what the pipeline has proven; the JPEG
        // path has no governor and runs the rung as asked.
        let ceiling = liveBlendRawController?.setProcessingCeilingMaximum(rung.blendFrames)
        let pacing = ceiling.map { LightLadderPacing.apply(rung: rung, ceiling: $0) }
            ?? LightLadderPacing(intervalSeconds: rung.intervalSeconds, blendFrames: rung.blendFrames, yield: nil)
        if pacing != ladderPacing {
            let previous = ladderPacing
            ladderPacing = pacing
            liveBlendController?.setIntervalSeconds(pacing.intervalSeconds)
            liveBlendRawController?.setIntervalSeconds(pacing.intervalSeconds)
            liveBlendController?.setFrameTarget(pacing.blendFrames)
            liveBlendRawController?.setFrameTarget(pacing.blendFrames)
            DispatchQueue.main.async { self.activeIntervalSeconds = pacing.intervalSeconds }
            #if os(iOS)
            // The JPEG stream's rate follows the depth it has to feed, and the
            // shutter ceiling follows the spacing.
            if liveBlendController != nil, previous?.intervalSeconds != pacing.intervalSeconds
                || previous?.blendFrames != pacing.blendFrames {
                relaxVideoFrameDurationForBlend(interval: pacing.intervalSeconds)
                throttleBlendStreamForRun(interval: pacing.intervalSeconds, depth: .fixed(pacing.blendFrames))
                // The serious-pressure floor is derived from the need at the
                // moment pressure rose and lifts only at nominal. A rung
                // change moves the need, so the floor must move with it —
                // the 2026-09-03 16 Pro ladder run went serious a minute into
                // Night (need 0.5 fps → the format's 1 fps floor) and every
                // brighter rung on the way back up then starved on a 1 fps
                // stream: Dusk 1 of 3, Fading 2 of 5, Daylight 3 of 10, with
                // processing flat at 100 ms a window the whole time.
                if let level = lastRunPressureLevel, level == .serious || level == .critical {
                    applyPressureFloorToStream()
                    LLog(String(format: "ladder: pressure floor re-derived for %@ — %@",
                                rung.name, streamFrameRate.map { String(format: "%.2f fps", $0) } ?? "unchanged"))
                }
            }
            #endif
            if let yield = pacing.yield, yield != previous?.yield {
                LLog("ladder: governor — \(yield)")
            }
        }
        ladderWriter?.append(
            window: index, rungIndex: next, rung: rung,
            sceneEV: selector.lastSmoothedEV, pacing: pacing, changed: changed)
        publishLadderState()
    }

    /// sessionQueue-confined.
    private func publishLadderState() {
        guard let ladder = ladderRequestedForRun, let index = ladderRungIndex,
              index < ladder.rungs.count else {
            DispatchQueue.main.async { self.ladderState = nil }
            return
        }
        let rung = ladder.rungs[index]
        let pacing = ladderPacing
            ?? LightLadderPacing(intervalSeconds: rung.intervalSeconds, blendFrames: rung.blendFrames, yield: nil)
        // The governor reacts to processing cost; when the device is hot that
        // cost *is* the heat, and "thermal" is the word the operator needs.
        let thermal = ProcessInfo.processInfo.thermalState
        let reason = (thermal == .serious || thermal == .critical) ? "thermal" : "processing"
        let state = LadderState(
            ladderName: ladder.name,
            rungIndex: index,
            rungNames: ladder.rungs.map(\.name),
            spans: ladder.drawingSpans(),
            smoothedEV: ladderSelector?.lastSmoothedEV,
            intervalSeconds: pacing.intervalSeconds,
            blendFrames: pacing.blendFrames,
            readoutLine: pacing.readoutLine(rungName: rung.name, reason: reason),
            changeCount: ladderChangeCount,
            nextRungName: index + 1 < ladder.rungs.count ? ladder.rungs[index + 1].name : nil,
            nextRungThresholdEV: rung.lowerBoundEV,
            previousRungName: index > 0 ? ladder.rungs[index - 1].name : nil)
        DispatchQueue.main.async {
            if self.ladderState != state { self.ladderState = state }
        }
    }

    /// Ladder armed and idle: meter the live preview at 1 Hz so the light
    /// panel can name the rung the shoot would open on. Off during runs — the
    /// ramp's own smoothed EV takes over — and off whenever the dial leaves
    /// Ladder. Safe to call repeatedly.
    func setLadderPreview(enabled: Bool) {
        sessionQueue.async {
            if enabled {
                self.publishLadderFormatInfo()
                guard self.ladderPreviewTimer == nil else { return }
                let timer = DispatchSource.makeTimerSource(queue: self.sessionQueue)
                timer.schedule(deadline: .now() + 0.2, repeating: 1.0)
                timer.setEventHandler { [weak self] in self?.meterLadderPreview() }
                timer.resume()
                self.ladderPreviewTimer = timer
            } else {
                self.ladderPreviewTimer?.cancel()
                self.ladderPreviewTimer = nil
                self.ladderPreviewEV = nil
                DispatchQueue.main.async { self.previewSceneEV = nil }
            }
        }
    }

    /// sessionQueue-confined. Tells the ladder store which lens Ladder is armed
    /// on, so the rung screen can resolve "ISO min" to a number.
    private func publishLadderFormatInfo() {
        guard let device = videoDevice else { return }
        let limits = holyGrailHardwareLimits(for: device, interval: 3600)
        let name: String
        switch device.deviceType {
        case .builtInWideAngleCamera: name = "Wide"
        case .builtInUltraWideCamera: name = "Ultra Wide"
        case .builtInTelephotoCamera: name = "Tele"
        default: name = device.localizedName
        }
        let info = LightLadderFormatInfo(lensName: name, limits: limits)
        DispatchQueue.main.async {
            if LightLadderStore.shared.lastKnownFormat != info {
                LightLadderStore.shared.lastKnownFormat = info
            }
        }
    }

    /// sessionQueue-confined. An EMA over the preview's metering so a passing
    /// cloud doesn't flip the panel; the run's own arm reads the same value.
    private func meterLadderPreview() {
        guard !holyGrailActive, let ev = sceneExposureValue(), ev.isFinite else { return }
        let smoothed = ladderPreviewEV.map { $0 + (ev - $0) * 0.3 } ?? ev
        ladderPreviewEV = smoothed
        DispatchQueue.main.async {
            if self.previewSceneEV.map({ abs($0 - smoothed) > 0.05 }) ?? true {
                self.previewSceneEV = smoothed
            }
        }
    }

    /// sessionQueue-confined. EVERY=Auto only: asks the pacing policy what this
    /// exposure deserves and, if the answer has really moved, hands it to
    /// whichever blend controller is running.
    ///
    /// A no-op on a fixed EVERY — the user pinned the floor there and the ramp
    /// manages exposure above it, which is a valid and deliberate combination.
    private func repaceHolyGrailAutoInterval() {
        guard let current = holyGrailAutoIntervalSeconds,
              let engine = holyGrailEngine, let limits = holyGrailLimits else { return }
        // Two demands on the pacing, and the slower one wins: the exposure
        // the light needs, and the window cost the processing pipeline
        // demonstrably pays. The second is what turns a slow device's
        // starved-window churn into fewer, full windows at honest spacing.
        let exposureNext = HolyGrailAutoInterval.seconds(for: engine, limits: limits)
        let processingFloor = liveBlendRawController?.processingPaceFloorSeconds
        let next = max(exposureNext, processingFloor ?? 0)
        if let processingFloor, processingFloor > exposureNext,
           HolyGrailAutoInterval.isMeaningfulChange(from: current, to: next) {
            LLog(String(format: "holygrail: processing pressure paces the interval — %.1fs (exposure wanted %.1fs)", next, exposureNext))
        }
        guard HolyGrailAutoInterval.isMeaningfulChange(from: current, to: next) else { return }
        holyGrailAutoIntervalSeconds = next
        DispatchQueue.main.async { self.activeIntervalSeconds = next }
        liveBlendController?.setIntervalSeconds(next)
        liveBlendRawController?.setIntervalSeconds(next)
        // The envelope moves with the spacing: a wider interval is a longer
        // shutter the ramp is now allowed to reach for.
        if let device = videoDevice {
            let relaxed = holyGrailHardwareLimits(for: device, interval: next)
            holyGrailLimits = relaxed
            holyGrailEngine?.reclamp(to: relaxed)
        }
        LLog("holygrail: auto interval → \(next)s")
    }

    /// sessionQueue-confined. Writes the ramp's current target to the device
    /// and returns; nothing waits for the latch. The stills path needs the
    /// latch before it fires a shutter — see
    /// `applyHolyGrailExposureThenCapture` — but a blend window has no
    /// shutter to time, only frames arriving continuously.
    /// The ramp's last applied exposure, re-clamped to the format that is
    /// mounted *now*.
    ///
    /// Brackets build manual per-shot settings from this, and an out-of-range
    /// manual bracket raises an uncatchable NSException — so the clamp cannot
    /// be skipped. `applyHolyGrailExposure` already clamped before writing,
    /// but the format can change under a running value during teardown or a
    /// camera switch, which is exactly the staleness the `current` sentinels
    /// were meant to avoid. Clamping here keeps that protection while still
    /// carrying the ramp's real numbers, which the sentinels do not on iPad.
    private func rampExposureForBracket() -> (duration: CMTime, iso: Float)? {
        guard let target = holyGrailAppliedExposure.target else { return nil }
        guard let format = videoDevice?.activeFormat else { return target }
        var duration = target.duration
        if CMTimeCompare(duration, format.minExposureDuration) < 0 {
            duration = format.minExposureDuration
        }
        if CMTimeCompare(duration, format.maxExposureDuration) > 0 {
            duration = format.maxExposureDuration
        }
        let iso = min(max(target.iso, format.minISO), format.maxISO)
        return (duration: duration, iso: iso)
    }

    #if os(iOS)
    /// White balance for JPEG Holy Grail runs: locked gains that FOLLOW the
    /// illuminant instead of freezing its first reading. A plain `.locked`
    /// froze sodium-vapour gains over a 2-hour sunrise and quantised the red
    /// channel to 14 of 255 code values — unrecoverable in 8-bit output
    /// (docs/jpeg-holygrail-wb-brief.md, Finding 2's show-stopper). Fully
    /// continuous AWB is the opposite failure: per-window scene-analysis
    /// jumps read as colour flicker across a timelapse. So: gray-world's
    /// running estimate, EMA-smoothed so scene content passing through (a
    /// red bus) cannot move the gains, then slew-limited per window — the WB
    /// analogue of the ramp's 1/3-stop exposure limit. Within a window the
    /// gains never move at all, which is the property blending needs.
    private struct HolyGrailWhiteBalance {
        var applied: AVCaptureDevice.WhiteBalanceGains
        var smoothed: SIMD3<Double>
        /// Per-window EMA weight of the raw gray-world sample: at 1 s windows
        /// a transient needs ~20 s of presence to half-register.
        static let emaAlpha = 0.05
        /// Max per-channel gain movement per window, in log2. An illuminant
        /// traverse (sodium → daylight is ~1.2 log2 in red) completes in ~2
        /// minutes of 1 s windows while staying invisible frame to frame.
        static let maxStepLog2 = 0.01
    }

    /// One window's WB write for the JPEG pipeline. Called inside the
    /// device's `lockForConfiguration` scope, every window, in place of the
    /// DNG pipeline's plain `.locked`.
    private func applyHolyGrailTrackedWhiteBalance(on device: AVCaptureDevice) {
        // Custom gains on a lens that only takes `AVCaptureWhiteBalanceGainsCurrent`
        // raise (uncatchable); such a lens gets the plain lock the DNG path uses.
        guard device.isLockingWhiteBalanceWithCustomDeviceGainsSupported else {
            device.whiteBalanceMode = .locked
            return
        }
        let maxGain = device.maxWhiteBalanceGain
        // Gray-world reads can be NaN or out of range mid-configuration; a
        // bad sample skips a window rather than poisoning the lock.
        func isUsable(_ gains: AVCaptureDevice.WhiteBalanceGains) -> Bool {
            for gain in [gains.redGain, gains.greenGain, gains.blueGain] {
                guard gain.isFinite, gain >= 1, gain <= maxGain else { return false }
            }
            return true
        }
        guard var state = holyGrailWhiteBalance else {
            // Seed from AWB's settled answer at arm time (the device is
            // still in continuous AWB here) — the same gains a plain
            // `.locked` would freeze, so the run OPENS identically to the
            // old behaviour and diverges only as the illuminant moves.
            let seed = device.deviceWhiteBalanceGains
            guard isUsable(seed) else {
                device.whiteBalanceMode = .locked
                return
            }
            holyGrailWhiteBalance = HolyGrailWhiteBalance(
                applied: seed,
                smoothed: SIMD3(Double(seed.redGain), Double(seed.greenGain), Double(seed.blueGain)))
            device.setWhiteBalanceModeLocked(with: seed, completionHandler: nil)
            LLog(String(format: "holygrail: WB tracking armed (seed R %.2f G %.2f B %.2f)",
                        seed.redGain, seed.greenGain, seed.blueGain))
            return
        }
        let sample = device.grayWorldDeviceWhiteBalanceGains
        if isUsable(sample) {
            let alpha = HolyGrailWhiteBalance.emaAlpha
            state.smoothed = state.smoothed * (1 - alpha)
                + SIMD3(Double(sample.redGain), Double(sample.greenGain), Double(sample.blueGain)) * alpha
        }
        func stepped(_ current: Float, toward target: Double) -> Float {
            let step = min(max(log2(target / Double(current)),
                               -HolyGrailWhiteBalance.maxStepLog2),
                           HolyGrailWhiteBalance.maxStepLog2)
            return Float(Double(current) * pow(2, step))
        }
        var applied = state.applied
        applied.redGain = min(max(stepped(applied.redGain, toward: state.smoothed.x), 1), maxGain)
        applied.greenGain = min(max(stepped(applied.greenGain, toward: state.smoothed.y), 1), maxGain)
        applied.blueGain = min(max(stepped(applied.blueGain, toward: state.smoothed.z), 1), maxGain)
        state.applied = applied
        holyGrailWhiteBalance = state
        device.setWhiteBalanceModeLocked(with: applied, completionHandler: nil)
    }
    #endif

    /// Why a write of the ramp's exposure did or did not reach the camera.
    ///
    /// Every path out of `applyHolyGrailExposure` names itself, because a
    /// silent early return there is how a whole run shoots on AE while the
    /// readout claims a ramp: on the 2026-08-26 bench every JPEG Dynamic run
    /// logged a ramp, drove nothing, and said so nowhere — the engine's target
    /// and the delivered frames finished 4.3 stops apart.
    private enum HolyGrailApplyOutcome: Equatable {
        case applied
        case noDevice
        case noTarget
        case customExposureUnsupported
        /// The format refused the exact write (iOS 27 validates every custom
        /// exposure; a virtual device refuses a fully locked one). The reason
        /// carries the device facts, so the run's issue trail names the lens.
        case rejected(String)
        case lockFailed(String)

        /// Why not, phrased for the log. Nil when the write landed.
        var failureReason: String? {
            switch self {
            case .applied:
                return nil
            case .noDevice:
                return "no capture device"
            case .noTarget:
                return "the ramp has no target"
            case .customExposureUnsupported:
                return "this camera does not accept a custom exposure right now"
            case .rejected(let reason):
                return reason
            case .lockFailed(let message):
                return "lockForConfiguration failed — \(message)"
            }
        }
    }

    @discardableResult
    private func applyHolyGrailExposure() -> HolyGrailApplyOutcome {
        guard let device = videoDevice else { return .noDevice }
        guard let target = holyGrailEngine?.currentTarget else { return .noTarget }
        guard device.isExposureModeSupported(.custom) else { return .customExposureUnsupported }
        // The write clamps to the format's REAL envelope itself (the
        // 2026-08-20 field test's commanded ISO 18 sat below the iPad's
        // floor); this pre-computes the same clamp so a move the envelope
        // forced is logged, and so the reference below is what was written.
        let format = device.activeFormat
        let iso = min(max(target.iso, format.minISO), format.maxISO)
        var duration = target.shutter
        if CMTimeCompare(duration, format.minExposureDuration) < 0 {
            duration = format.minExposureDuration
        }
        if CMTimeCompare(duration, format.maxExposureDuration) > 0 {
            duration = format.maxExposureDuration
        }
        if abs(log2(Double(max(iso, 1)) / Double(max(target.iso, 1)))) > 0.17
            || abs(log2(max(duration.seconds, 1e-6) / max(target.shutter.seconds, 1e-6))) > 0.17 {
            LLog(String(format: """
                holygrail: commanded exposure clamped to the format envelope — \
                asked %.4fs ISO %.0f, applying %.4fs ISO %.0f
                """, target.shutter.seconds, Double(target.iso), duration.seconds, Double(iso)))
        }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if device.isWhiteBalanceModeSupported(.locked) {
                #if os(iOS)
                if holyGrailPipelineIsRAW || ladderActiveRung?.whiteBalance == .locked {
                    // DNG (or a rung asking for the lock): freeze the
                    // arm-time illuminant. RAW carries the
                    // grading latitude, and the stability is the feature.
                    device.whiteBalanceMode = .locked
                } else {
                    // JPEG: the gains are baked into 8-bit output — track
                    // the scene, slew-limited so it cannot flicker.
                    applyHolyGrailTrackedWhiteBalance(on: device)
                }
                #else
                device.whiteBalanceMode = .locked
                #endif
            }
            if let refusal = writeCustomExposure(on: device, duration: duration, iso: iso).refusal {
                return .rejected(refusal)
            }
        } catch {
            return .lockFailed(error.localizedDescription)
        }
        // Outside the device-lock scope (no nested locks): what the bracket
        // path keys on, and what the honesty guard compares delivered frames
        // against. Only what was actually written — a failed apply must not
        // move the reference.
        holyGrailAppliedExposure.set((duration: duration, iso: iso))
        return .applied
    }

    /// The refusal trail. sessionQueue. Records transitions only: the first
    /// refusal (with the reason and the device facts), a recovery, a fresh
    /// refusal after one — never one line per window.
    private func noteHolyGrailApply(_ outcome: HolyGrailApplyOutcome, stage: String) {
        let reason = outcome.failureReason
        if reason != nil { holyGrailRefusals += 1 }
        let changed = !holyGrailApplyAttempted || reason != holyGrailLastApplyReason
        let wasRefused = holyGrailApplyAttempted && holyGrailLastApplyReason != nil
        holyGrailApplyAttempted = true
        holyGrailLastApplyReason = reason
        guard changed else { return }
        if let reason {
            let detail = "exposure write refused at \(stage) — \(reason) · \(holyGrailDeviceFacts())"
            LLog("holygrail: \(detail)")
            noteRunIssue(kind: "ramp", severity: "problem", detail: detail)
        } else if wasRefused {
            let detail = "ramp driving from \(stage)"
            LLog("holygrail: \(detail)")
            noteRunIssue(kind: "ramp", severity: "info", detail: detail)
        }
    }

    /// The active camera's facts for a refusal line (`exposureDeviceFacts`).
    private func holyGrailDeviceFacts() -> String {
        guard let device = videoDevice else { return "no capture device" }
        return exposureDeviceFacts(device)
    }

    /// Hands a camera-layer observation to whichever blend controller is
    /// writing this run's `capture_log.json`. sessionQueue.
    private func noteRunIssue(kind: String, severity: String, detail: String) {
        liveBlendController?.noteExternalIssue(kind: kind, severity: severity, detail: detail)
        liveBlendRawController?.noteExternalIssue(kind: kind, severity: severity, detail: detail)
    }

    /// The ramp's record for the window now open, for the controllers to
    /// stamp on its `capture_log.json` entry at close. sessionQueue.
    private func snapshotHolyGrailRecord(scene: BlendWindowScene?) {
        guard let engine = holyGrailEngine else {
            holyGrailRecord.set(nil)
            return
        }
        var luma: Double?
        var brightness = scene?.apexBrightness
        switch holyGrailLastMeasurement {
        case .luma(let value)?: luma = value
        case .apexBrightness(let value)?: brightness = value
        case nil: break
        }
        let reading = engine.lastHighlightReading
        let aperture = holyGrailLimits?.aperture ?? videoDevice?.lensAperture ?? 1.78
        holyGrailRecord.set(CaptureExposureLog.RampState(
            commandedShutter: engine.currentTarget.shutterSeconds,
            commandedISO: Double(engine.currentTarget.iso),
            smoothedEV: engine.smoothedEV,
            aimEV: engine.smoothedEV.map { engine.aimEV(from: $0) },
            sceneEV: holyGrailLastSceneEV,
            measuredLuma: luma,
            apexBrightness: brightness,
            aeGapEV: engine.aeGapEV,
            applied: holyGrailApplyAttempted ? holyGrailLastApplyReason == nil : nil,
            applyOutcome: holyGrailLastApplyReason,
            rung: ladderActiveRung?.name,
            highlightGuard: engine.highlightState.rawValue,
            highlightClipped: reading?.clippedFraction,
            highlightHot: reading?.hotFraction,
            highlightWindow: reading?.window,
            highlightCeilingEV: engine.highlightCeilingGain.map {
                HolyGrailRampEngine.sceneEV100(forGain: $0, aperture: aperture)
            },
            highlightOpening: engine.highlightOpening,
            highlightPeak: reading?.peak,
            deviceExposureMode: videoDevice.map { Self.exposureModeName($0.exposureMode) }))
    }

    /// sessionQueue-confined. One bounded second attempt at the seed write, for
    /// the case where the camera was not ready to take a custom exposure at arm
    /// time. Runs when the settle hold elapses, so it costs nothing when the
    /// first write already landed — and whichever way it goes, it says so.
    private func retryHolyGrailSeedIfNeeded() {
        guard holyGrailSeedNeedsRetry else { return }
        holyGrailSeedNeedsRetry = false
        let outcome = applyHolyGrailExposure()
        noteHolyGrailApply(outcome, stage: "retry")
        snapshotHolyGrailRecord(scene: nil)
        publishHolyGrailState()
        guard let reason = outcome.failureReason else {
            LLog("holygrail: seed exposure applied on retry")
            return
        }
        LLog("holygrail: WARNING — the ramp is NOT driving this camera (\(reason)). "
             + "This run will shoot on AE; the ramp readout is advisory only.")
    }

    /// Starts the ramp alongside a Live Blend run, so a holy-grail shoot can
    /// blend on the way through: each output image is still the average of a
    /// window's frames (the BLEND dial), and the exposure that window is shot
    /// at is the ramp's. Called from `startLiveBlend` on the sessionQueue,
    /// after the controller exists and before it starts.
    private func beginHolyGrailForBlendRun(
        interval: TimeInterval, directory: URL, autoInterval: Bool, rawPipeline: Bool
    ) {
        holyGrailActive = true
        holyGrailPending = false
        holyGrailRawPixelFormat = nil  // the blend controller owns capture
        // Passed in, not derived: the caller assigns its controller reference
        // and `holyGrailRawPixelFormat` after this returns, so neither can
        // answer "which pipeline?" during the seed's first exposure write.
        holyGrailPipelineIsRAW = rawPipeline
        #if os(iOS)
        holyGrailWhiteBalance = nil
        #endif
        holyGrailWriter = FrameTimestampWriter(directory: directory)
        holyGrailFramesWritten = 0
        // Auto starts at the policy's floor and widens from there as the ramp
        // pushes ISO; a fixed EVERY leaves this nil and never re-paces.
        holyGrailAutoIntervalSeconds = autoInterval ? interval : nil
        if autoInterval {
            let opening = interval
            DispatchQueue.main.async { self.activeIntervalSeconds = opening }
        }
        seedHolyGrailRamp(interval: interval, rung: ladderActiveRung)
        if let ladder = ladderRequestedForRun {
            ladderWriter = LadderWindowWriter(runStartedAt: Date())
            ladderWriter?.writeHeader(
                ladder: ladder, rungIndex: ladderRungIndex ?? 0,
                sceneEV: ladderSelector?.lastSmoothedEV, pipeline: rawPipeline ? "dng" : "jpeg")
            publishLadderState()
        }
        // The apply's own answer is the only report of whether the ramp can
        // actuate — this used to re-ask `isExposureModeSupported(.custom)`
        // separately, which said the right thing while the write that shared
        // the predicate returned silently and the run shot on AE anyway.
        let seedOutcome = applyHolyGrailExposure()
        noteHolyGrailApply(seedOutcome, stage: "arm")
        if let reason = seedOutcome.failureReason {
            LLog("holygrail: the seed exposure did not reach the camera (\(reason))"
                 + " — retrying once before the first frame")
            holyGrailSeedNeedsRetry = true
            holyGrailSeedSettleSeconds = max(holyGrailSeedSettleSeconds,
                                             Self.holyGrailSettleSeconds)
        }
        snapshotHolyGrailRecord(scene: nil)
        publishHolyGrailState()
        LLog("holygrail: blending ramp armed, every \(interval)s\(autoInterval ? " (auto)" : "")"
             + " seed=\(holyGrailEngine.map { String(format: "%.4fs ISO %.0f", $0.currentTarget.shutterSeconds, $0.currentTarget.iso) } ?? "none")")
    }

    /// sessionQueue-confined.
    private func publishHolyGrailState() {
        guard let engine = holyGrailEngine, let limits = holyGrailLimits else {
            DispatchQueue.main.async { self.holyGrailState = nil }
            return
        }
        // The scene EV shown is the AE's absolute one when a window has
        // reported it — the scale the Ladder resolves on and the frames'
        // EXIF approximates — and the engine's own (anchored) EV before that.
        let delivered = holyGrailLastDelivered ?? videoDevice.flatMap { device in
            let shutter = device.exposureDuration.seconds
            let iso = Double(device.iso)
            return shutter > 0 && shutter.isFinite && iso > 0 ? (shutter, iso) : nil
        }
        let state = HolyGrailState(
            shutterSeconds: engine.currentTarget.shutterSeconds,
            iso: engine.currentTarget.iso,
            sceneEV: holyGrailLastSceneEV ?? engine.smoothedEV ?? 0,
            frames: photoURLs.count,
            isISORamping: engine.isISORamping(limits: limits),
            isClipped: engine.isClipped(limits: limits),
            isCapturingRAW: holyGrailRawPixelFormat != nil,
            bias: holyGrailBiasStops,
            isDriving: !holyGrailApplyAttempted || holyGrailLastApplyReason == nil,
            deliveredShutterSeconds: delivered?.shutter,
            deliveredISO: delivered.map { Float($0.iso) },
            notDrivingReason: holyGrailLastApplyReason)
        // The run readout's red line is the one on-screen alarm a shoot has.
        // Logged with the text it shows (CaptureView's `runExposureText`) as
        // it lights and as it clears, so the next "a red notification came
        // up" can be matched to a window and a pair — 2026-09-28's could only
        // be reconstructed from the ramp's arithmetic.
        let readoutRed = state.isDriving && state.isClipped
        if readoutRed != holyGrailReadoutWasRed {
            holyGrailReadoutWasRed = readoutRed
            let pair = "\(ManualExposureDetents.shutterLabel(state.shutterSeconds)) · ISO "
                + String(format: "%.0f · EV %.1f", Double(state.iso), state.sceneEV)
            let detail = readoutRed
                ? "run readout red: \(pair) · past the sensor's limit"
                : "run readout amber again: \(pair)"
            LLog("holygrail: \(detail)")
            noteRunIssue(kind: "readout", severity: readoutRed ? "warning" : "info", detail: detail)
        }
        DispatchQueue.main.async {
            if self.holyGrailState != state { self.holyGrailState = state }
        }
    }

    /// sessionQueue-confined. Called from `finishIntervalOnQueue`, so a Holy
    /// Grail run tears down through exactly the same path as a plain interval
    /// shoot — stop button, frame cap, scheduled stop and screen teardown all
    /// arrive there.
    private func endHolyGrailIfActive() {
        holyGrailRequestedForRun = false
        holyGrailAutoRequestedForRun = false
        holyGrailAutoIntervalSeconds = nil
        DispatchQueue.main.async { self.activeIntervalSeconds = nil }
        holyGrailAppliedExposure.set(nil)
        holyGrailRecord.set(nil)
        if holyGrailApplyAttempted {
            LLog("holygrail: \(holyGrailRefusals) refused exposure write(s) this run"
                 + (holyGrailLastApplyReason.map { " — last: \($0)" } ?? ""))
        }
        holyGrailLastApplyReason = nil
        holyGrailApplyAttempted = false
        holyGrailRefusals = 0
        holyGrailLastDelivered = nil
        holyGrailLastSceneEV = nil
        holyGrailLastMeasurement = nil
        holyGrailGainByWindow = [:]
        holyGrailLoggedHighlightState = .off
        holyGrailReadoutWasRed = false
        if ladderRequestedForRun != nil {
            LLog("ladder: end after \(ladderChangeCount) rung change(s)")
        }
        ladderRequestedForRun = nil
        ladderSelector = nil
        ladderRungIndex = nil
        ladderPacing = nil
        ladderWriter?.close()
        ladderWriter = nil
        DispatchQueue.main.async { self.ladderState = nil }
        // Both belong to the run that is ending, and a hold that outlives it
        // has nothing left to latch — clear them before the `holyGrailActive`
        // gate, so a run torn down before it ever armed cannot leave the next
        // one holding or retrying.
        holyGrailSeedSettleSeconds = 0
        holyGrailSeedNeedsRetry = false
        guard holyGrailActive else { return }
        holyGrailActive = false
        holyGrailPending = false
        LLog("holygrail: end after \(photoURLs.count) frames")
        holyGrailWriter?.close()
        holyGrailWriter = nil
        holyGrailFramesWritten = 0
        holyGrailEngine = nil
        holyGrailLimits = nil
        holyGrailRawPixelFormat = nil
        holyGrailPipelineIsRAW = false
        #if os(iOS)
        holyGrailWhiteBalance = nil
        #endif
        // Hand the camera back: manual exposure is the run's, not the app's.
        if let device = videoDevice, !exposureLocked, (try? device.lockForConfiguration()) != nil {
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }
            device.unlockForConfiguration()
        }
        if holyGrailArmedPhotoAspect {
            holyGrailArmedPhotoAspect = false
            disarmPhotoAspectPreview()
        }
        DispatchQueue.main.async { self.holyGrailState = nil }
    }

    // MARK: - Scanner (motion-triggered interval)

    // Same platform story as the ramp above, for overlapping reasons: Scanner
    // needs a preview tap to difference frames, manual exposure to lock, and
    // RAW to be worth shooting for. The MODE dial doesn't offer it on macOS.
    //
    // Two things make a Scanner run different from every other capture in this
    // file, and both follow from what the frames are *for* — a photogrammetry
    // solver or a compositing stack, not a timelapse:
    //
    // 1. **Nothing about the exposure may move.** A solver seeing the same
    //    surface at two exposures or two white balances reconstructs it worse
    //    than if it had seen it once. AE, AF and WB are locked for the whole
    //    run (§`lockScannerCamera`), and focus in particular is pinned before
    //    the first frame so it cannot hunt between poses.
    // 2. **The shutter is audible on purpose.** Everywhere else in the app a
    //    per-frame shutter sound would be intolerable; here it is the entire
    //    interface. The operator's eyes are on the object, and the click is
    //    what tells them the pose is banked and their hand can go back in.
    //    That is why this path uses real still captures rather than the silent
    //    video tap the Holy Grail JPEG route takes.

    /// How long a fire waits for the device to stop wobbling before it gives up
    /// and skips this pose. Short: the scene has already been still for the
    /// settle delay, so if the phone is *also* not steady by now, something is
    /// holding it and the next re-settle will come round soon enough.
    private static let scannerSteadyTimeout: TimeInterval = 1.5

    /// Answers "is the device itself steady right now?". Set by the capture
    /// screen, which owns the `SteadinessMonitor` — the camera deliberately
    /// doesn't import CoreMotion.
    ///
    /// Scanner requires **both** signals: a still scene and a still device. The
    /// engine watches the scene, this watches the phone, and neither can stand
    /// in for the other — a hand-held phone drifting over a motionless object
    /// produces exactly the frame that ruins a reconstruction, and the scene
    /// difference cannot see it because the whole frame moves together.
    var scannerDeviceIsSteady: (() -> Bool)?

    /// Whether a Scanner run is in flight. Read on the main thread through
    /// `scannerState`; this is the sessionQueue truth.
    var isScannerActive: Bool { scannerActive }

    /// Starts a Scanner shoot. `frameCap` auto-stops the run once that many
    /// poses have landed — 36 is the canonical turntable set (10° a step), and
    /// the target sheet offers it.
    ///
    /// The run opens by capturing the pose that is already framed, then waits
    /// for the scene to be disturbed and go still again for each one after it.
    ///
    /// `preferRAW` is the **format dial's** answer, not Scanner's own opinion.
    /// The mode used to take RAW unconditionally on the grounds that its frames
    /// are for solvers; that made the capture-format control silently
    /// inoperative under Scanner, which is worse — a shoot must capture what
    /// the format sheet says it will. RAW is still what the dial defaults to.
    ///
    /// `trigger` is the paper stock's: `Auto` keeps the motion machine (put it
    /// down, take your hand out, hear the click), a named stock switches to the
    /// document machine (a page, holding still, fires). They are different
    /// questions, not one with a filter on it — see `ScannerEngine`.
    func startScanner(
        frameCap: Int? = nil, preferRAW: Bool = true,
        aspect: PerspectiveAspect = .auto,
        framesPerPose: Int = 1
    ) {
        // **The stock picks the whole trigger, not a filter on one.** A named
        // stock is a declaration that these are pages, and a document shoot has
        // no disturb/settle cycle to wait for — the page is put down and stays
        // put. Auto keeps the turntable machine; a stock switches to "a page,
        // holding still". Derived here rather than passed in, so the trigger and
        // the shape gate below can never be told two different stories.
        let trigger: ScannerEngine.Trigger = aspect == .auto ? .motion : .rectangle
        sessionQueue.async {
            self.scannerPaperAspect = aspect
            guard !self.movieOutput.isRecording, self.intervalTimer == nil,
                  !self.isLiveBlendActive, !self.scannerActive else { return }
            // Same ordering rule as every other capture start: the other
            // preview taps detach inline before any capture work, because
            // adding or removing an output reconfigures the session.
            self.detachTestCardTapNow()
            self.detachFramingTapNow()
            self.detachShapeTapNow()

            // The scene's own light, read before anything in this method
            // disturbs it. The framing preview has been live for as long as the
            // operator took to aim, so AE is settled here; the `.photo` preset
            // switch below re-runs it, and a value read mid-convergence would
            // decide the torch on a transient.
            let sceneEV = self.sceneExposureValue()

            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("scanner-\(self.runIdentity.mint().uuidString)")
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                LLog("scanner: could not create temp directory: \(error)")
                return
            }

            // The preset switch is not about RAW and happens either way: a
            // Scanner pose is a full-sensor still whatever it is encoded as,
            // and the viewfinder is already framing on 4:3 for it.
            self.scannerPreviousPreset = self.session.sessionPreset
            self.session.beginConfiguration()
            self.session.sessionPreset = .photo
            self.session.commitConfiguration()
            // RAW when the format dial asked for it — and claimed honestly. If
            // this device, under this configuration, doesn't offer Bayer RAW,
            // the run shoots processed stills and says so in the log and the
            // HUD rather than writing something that isn't a DNG into a .dng.
            self.scannerWantedRAW = preferRAW
            self.scannerRawPixelFormat = preferRAW ? self.availableBayerRawFormats().first : nil
            if preferRAW, self.scannerRawPixelFormat == nil {
                LLog("scanner: no Bayer RAW under the photo configuration — capturing processed stills")
            } else if !preferRAW {
                LLog("scanner: capturing processed stills — the format dial is on JPEG")
            }
            self.publishFormat()
            if let dimensions = self.videoDevice?.activeFormat.supportedMaxPhotoDimensions.last {
                self.photoOutput.maxPhotoDimensions = dimensions
            }
            // One orientation for the run, set after the preset switch (which
            // rebuilds the photo connection) — the same rule the interval and
            // DNG paths follow.
            CaptureRotation.apply(
                CaptureRotation.angle(for: self.captureOrientation()),
                to: self.photoOutput.connection(with: .video))

            self.photoDirectory = directory
            self.photoURLs = []
            self.scannerFrames = []
            self.scannerFrameCap = frameCap
            self.scannerCapturePending = false
            self.scannerActive = true
            self.scannerWriter = FrameTimestampWriter(directory: directory)
            self.scannerPoseIndexByRequest = [:]
            self.scannerPoseDepth = max(1, framesPerPose)
            self.scannerPoseFramesRemaining = 0
            self.scannerPoseStack = nil
            self.scannerStacking = false

            // Light first, meter second, freeze third. A document run lights
            // the page (see `enableScannerTorch`), and the lamp changes the
            // scene it is about to be metered on — so when it comes on, the
            // exposure lock waits `scannerTorchSettle` for AE to find the newly
            // lit page instead of freezing a pair metered in the dark.
            //
            // The wait costs nothing that matters: this trigger's first pose
            // needs a page in view and a full hold window anyway, and the
            // capture path checks `scannerActive` again on the far side in case
            // the run was stopped inside the gap.
            let lit = trigger == .rectangle
                ? self.enableScannerTorch(sceneEV: sceneEV) : false
            if lit {
                self.sessionQueue.asyncAfter(deadline: .now() + Self.scannerTorchSettle) {
                    guard self.scannerActive else { return }
                    self.lockScannerCamera()
                    self.publishScannerState()
                }
            } else {
                // Exposure before the first frame, not after: everything the run
                // captures has to have been shot under one set of numbers.
                self.lockScannerCamera()
            }

            let engine = ScannerEngine(trigger: trigger)
            self.scannerEngine = engine
            self.attachScannerTapOnQueue()

            let projectID = self.runIdentity.current ?? self.runIdentity.mint()
            CaptureSessionLogger.shared.log("capture_start", [
                "kind": "scanner",
                "projectID": projectID.uuidString,
                "frameCap": frameCap ?? 0,
                "raw": self.scannerRawPixelFormat != nil,
                "rawRequested": preferRAW,
                "trigger": trigger.rawValue,
                "settleDelay": engine.settleDelay,
            ])
            LLog("scanner: start cap=\(frameCap.map(String.init) ?? "none")"
                 + " raw=\(self.scannerRawPixelFormat != nil) (requested \(preferRAW))"
                 + " trigger=\(trigger.rawValue) settle=\(engine.settleDelay)s")

            DispatchQueue.main.async {
                self.photoCount = 0
                self.captureRunStartedAt = Date()
                self.liveExposure = nil
                self.isIntervalRunning = true
            }
            // The opening pose is already framed — fire it rather than making
            // the operator disturb a scene they just finished arranging. Under
            // a named paper stock the engine declines this (there is no page in
            // view yet, and it says so) and takes the first one it sees.
            if engine.start(at: Date()) {
                self.fireScannerCapture()
            }
            self.publishScannerState()
        }
    }

    func stopScanner(source: CaptureSessionLogger.StopSource = .phone) {
        CaptureSessionLogger.shared.log("stop_requested", ["source": source.rawValue, "kind": "scanner"])
        cancelScheduledStop()
        sessionQueue.async {
            self.finishScannerOnQueue()
        }
    }

    /// Takes a pose **now**, on the operator's say-so, into the run already in
    /// progress.
    ///
    /// The Scanner's whole proposition is that the scene fires the shutter, and
    /// that proposition fails in ways no threshold fixes: a matte page on a
    /// matte desk the detector never finds, a stock whose ratio gate is refusing
    /// the quad it does find, a pose the operator wants held rather than
    /// re-placed. Without a manual shutter the answer to any of those is to stop
    /// the run and start another — which splits one set of pages across two
    /// projects, and a set is the unit a solver and an export both consume.
    ///
    /// So the frame lands in the *same* project, indexed and sidecar-stamped
    /// exactly like an automatic one, with whatever corners were in view at the
    /// moment it was asked for (possibly none — see `handleScannerPhoto`). The
    /// engine is then told, so the run's re-arm rules pick up from here rather
    /// than immediately taking the same page again.
    func captureScannerPoseNow() {
        sessionQueue.async {
            guard self.scannerActive, let engine = self.scannerEngine else { return }
            let now = Date()
            guard self.fireScannerCapture() else {
                // Refused, and the reason is worth a line: a pose already in
                // flight, or the pose target already met.
                LLog("scanner: manual capture ignored — capture pending or cap reached")
                return
            }
            engine.didCaptureManually(at: now)
            CaptureSessionLogger.shared.log("scanner_manual_capture", [
                "pose": self.scannerFrames.count + 1,
                "hadRectangle": self.scannerLatestQuad != nil,
            ])
            DispatchQueue.main.async { self.scannerManualCaptures += 1 }
            self.publishScannerState()
        }
    }

    /// Discards the most recent pose without ending the shoot — the control
    /// that matters more here than anywhere else in the app, because a
    /// mis-fire (a hand caught withdrawing, a pose the operator changed their
    /// mind about) is otherwise carried all the way into the solver.
    ///
    /// Returns the new frame count on the main queue. Deleting takes the files
    /// with it: the next capture reuses the index, so the sequence stays
    /// gap-free and `frame-00001…N` still means exactly what it says.
    func deleteLastScannerFrame(completion: ((Int) -> Void)? = nil) {
        sessionQueue.async {
            guard self.scannerActive, let frame = self.scannerFrames.popLast() else {
                let count = self.scannerFrames.count
                DispatchQueue.main.async { completion?(count) }
                return
            }
            for url in frame.urls {
                try? FileManager.default.removeItem(at: url)
            }
            self.photoURLs.removeAll { frame.urls.contains($0) }
            let count = self.scannerFrames.count
            LLog("scanner: deleted last pose — \(count) frames remain")
            CaptureSessionLogger.shared.log("scanner_delete_last", ["frameCount": count])
            DispatchQueue.main.async {
                self.photoCount = count
                completion?(count)
            }
            self.publishScannerState()
        }
    }

    /// sessionQueue-confined. Locks everything that could otherwise drift
    /// between poses.
    ///
    /// Exposure is frozen as a **custom** pair rather than `.locked` so the
    /// numbers are knowable and reportable — the HUD shows the shutter and ISO
    /// every frame of this set was taken at, which is the difference between a
    /// set an operator can trust and one they have to inspect afterwards.
    /// Focus is pinned at wherever it currently is, deliberately: the operator
    /// framed and focused before pressing the shutter, and a lens that hunts
    /// between poses is the single most damaging thing that can happen to a
    /// reconstruction.
    private func lockScannerCamera() {
        guard let device = videoDevice else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if let refusal = writeCustomExposure(
                on: device, duration: device.exposureDuration, iso: device.iso).refusal {
                // No knowable pair on this lens — AE's lock still freezes the
                // set, the HUD just cannot name the numbers.
                LLog("scanner: custom exposure refused — \(refusal) — locking AE instead")
                if device.isExposureModeSupported(.locked) {
                    device.exposureMode = .locked
                }
            }
            if device.isWhiteBalanceModeSupported(.locked) {
                device.whiteBalanceMode = .locked
            }
        } catch {
            LLog("scanner: lockForConfiguration failed — \(error.localizedDescription)")
        }
        // Focus goes through the run lock rather than a bare `focusMode =
        // .locked`, because that helper is the one that refuses to pin a lens
        // caught mid-hunt — and a lens pinned between two planes for a whole
        // 36-pose set is the worst outcome available here. `deviceChanged:
        // true` is not a lie about the input: it asks for the settle grace
        // window, which the `.photo` preset switch just above genuinely needs,
        // and re-aims at the user's tapped subject if they picked one.
        lockFocusForRun(deviceChanged: true)
    }

    /// How bright the document lamp burns. **Not full**, deliberately.
    ///
    /// A page is a flat white sheet a hand's length from the lens: at 1.0 the
    /// near edge blows out and the far one falls away, and the specular sheen
    /// off coated stock lands straight in the middle of the text. It is also the
    /// setting that heats the phone fastest, and a scan is minutes of holding
    /// still. 0.6 lifts a desk-lit page clear of its own shadow — which is the
    /// whole reason to light it, since the operator's own head and phone are
    /// between the page and the room — without either problem.
    private static let scannerTorchLevel: Float = 0.6

    /// How long AE is given to see the lamp before the run freezes the
    /// exposure.
    ///
    /// The order matters more than the number: light the page, let the meter
    /// find it, *then* lock. Locking first and lighting second freezes a pair
    /// metered in the dark and every page in the set comes out blown, which is
    /// the same class of mistake as locking focus mid-hunt.
    private static let scannerTorchSettle: TimeInterval = 0.45

    /// Below this scene EV (at ISO 100) a document run lights its own page.
    ///
    /// EV 5 is the line between "this room is lighting the page" and "the page
    /// is in my own shadow". For scale: bright overcast daylight indoors by a
    /// window is EV 9–11, an ordinary lit living room is EV 5–6, a desk under
    /// one lamp is EV 4–5, and a page held over a table away from the lamp is
    /// EV 2–3. The subject is the case that makes the threshold necessary: a
    /// phone held a hand's length above a sheet puts the operator's head and the
    /// phone itself between the page and the room, so the page is often two or
    /// three stops darker than the room reads.
    ///
    /// Above the line the torch is worse than nothing — it flattens the page,
    /// throws a specular sheen off coated stock, and heats the phone through a
    /// job that takes minutes.
    ///
    /// The scale above is EV at ISO 100 — which `sceneExposureValue()` only
    /// reports since 2026-09-05; before that its ISO term was inverted, so
    /// this line sat two stops of ISO away from where it was written.
    private static let scannerTorchEVThreshold: Double = 5

    /// The scene's brightness in APEX EV at ISO 100, from what the meter is
    /// currently doing: `EV = log2(N² / t) + log2(ISO / 100)`.
    ///
    /// Read while AE is still free — the run freezes exposure a moment later,
    /// and a locked pair describes the decision rather than the room. Returns
    /// nil when the device can't be metered (no aperture, a zero duration, an
    /// ISO of zero), which is the honest answer rather than a fabricated EV.
    /// The scene's EV at ISO 100 as the device is exposing it right now —
    /// the same scale `DNGAuthor.DNGExposure.exposureValue` and
    /// `HolyGrailMetering` use, so a Ladder's rung thresholds, the light
    /// panel and the ramp's AE opinion all read one number.
    ///
    /// Until 2026-09-05 this ADDED the ISO term (`+ log2(iso/100)`) where
    /// EV100 subtracts it: 3.2 stops low at ISO 33, ten stops high at ISO
    /// 3200 — a night scene would have armed the Ladder on Daylight. The
    /// Scanner torch threshold was tuned against the wrong scale and was
    /// re-based with the fix (`scannerTorchEVThreshold`).
    private func sceneExposureValue() -> Double? {
        guard let device = videoDevice else { return nil }
        let aperture = Double(device.lensAperture)
        let seconds = device.exposureDuration.seconds
        let iso = Double(device.iso)
        guard aperture > 0, seconds > 0, iso > 0, seconds.isFinite else { return nil }
        return log2(aperture * aperture / seconds) - log2(iso / 100)
    }

    /// sessionQueue-confined. Lights the page for a document run **if the room
    /// isn't already doing it**.
    ///
    /// Document mode only — a named paper stock says the subject is a sheet at
    /// arm's length, which is exactly the subject a torch helps. Auto is the
    /// turntable/street case, where the operator has lit the scene themselves
    /// and a lamp firing on the object would wreck it; the torch is never
    /// touched there.
    ///
    /// **The decision is taken once, here, and never revisited.** Every frame in
    /// a set has to have been shot under one light: a lamp that came on for
    /// page 14 because a cloud passed would make that page a different
    /// photograph from its thirteen predecessors, and a set whose exposure and
    /// white balance are already locked for exactly that reason cannot then have
    /// its illumination change underneath it. So this is measured before the AE
    /// lock, decided, and left alone until the run ends.
    @discardableResult
    private func enableScannerTorch(sceneEV: Double?) -> Bool {
        guard let device = videoDevice,
              device.isTorchAvailable, device.isTorchModeSupported(.on) else {
            LLog("scanner: no torch on this device — shooting on ambient light")
            return false
        }
        // Metered by the caller before the preset switch; see
        // `sceneExposureValue`. Falls back to a reading taken now if the early
        // one couldn't be taken at all.
        let ev = sceneEV ?? sceneExposureValue()
        let wantsTorch = (ev ?? 0) < Self.scannerTorchEVThreshold
        LLog(String(format: "scanner: torch decision ev=%@ → %@",
                    ev.map { String(format: "%.2f", $0) } ?? "unknown",
                    wantsTorch ? "on" : "off"))
        // An unmeasurable scene lights the page: a document run that cannot read
        // its own light is likelier to be in the dark under a phone than in
        // daylight, and an over-lit page beats an unreadable one.
        guard wantsTorch else { return false }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            try device.setTorchModeOn(
                level: min(Self.scannerTorchLevel, AVCaptureDevice.maxAvailableTorchLevel))
            scannerTorchOn = true
            LLog("scanner: torch on at \(Self.scannerTorchLevel)")
            return true
        } catch {
            // Thermals refuse the torch before the OS will ever dim it for you.
            // Falling back to `.on` would light it at FULL, which is the one
            // level this deliberately isn't — so the run simply goes unlit and
            // says so.
            LLog("scanner: torch refused — \(error.localizedDescription)")
            return false
        }
    }

    /// sessionQueue-confined. Puts the lamp out. Safe to call when it was never
    /// lit, and called from every path that ends a run — including the session
    /// teardown, because a torch left burning after the screen closes is the
    /// most conspicuous bug this feature could have.
    private func disableScannerTorch() {
        guard scannerTorchOn, let device = videoDevice else { return }
        scannerTorchOn = false
        guard device.isTorchAvailable else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if device.torchMode != .off { device.torchMode = .off }
            LLog("scanner: torch off")
        } catch {
            LLog("scanner: could not put the torch out — \(error.localizedDescription)")
        }
    }

    /// sessionQueue-confined. Adds the differencing tap, the same way the
    /// test-card and Watch framing taps are added.
    private func attachScannerTapOnQueue() {
        let analyzer = scannerAnalyzer ?? ScannerMotionAnalyzer()
        scannerAnalyzer = analyzer
        let detector = scannerRectangleDetector ?? RectangleDetector()
        scannerRectangleDetector = detector
        // The pose the run is being shot at, taken once here: the whole run is
        // one orientation (see `startScanner`), and reading it per frame from
        // the tap's queue would be reading main-thread state off it. The same
        // write publishes it, because the overlay has to know which way up the
        // corners it is about to draw were measured.
        let runOrientation = captureOrientation()
        detector.setCaptureOrientation(runOrientation)
        // The stock's shape test, armed with this format's own field of view.
        // Read here rather than stored at start: a run's format is settled by
        // the time the tap goes on, and the number has to describe the frames
        // the detector will actually see.
        detector.setShapeGate(
            aspect: scannerPaperAspect,
            horizontalFieldOfView: videoDevice?.activeFormat.videoFieldOfView ?? 0)
        let quadOrientation = detector.quadOrientation
        DispatchQueue.main.async { self.scannerRectangleOrientation = quadOrientation }
        analyzer.rectangleDetector = detector
        analyzer.reset()
        analyzer.onSample = { [weak self] sample in
            guard let self else { return }
            self.sessionQueue.async {
                self.ingestScannerSample(sample)
            }
        }
        let output: AVCaptureVideoDataOutput
        if let existing = scannerOutput {
            output = existing
        } else {
            output = AVCaptureVideoDataOutput()
            output.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            ]
            output.alwaysDiscardsLateVideoFrames = true
            scannerOutput = output
        }
        if !session.outputs.contains(output) {
            session.beginConfiguration()
            if session.canAddOutput(output) {
                session.addOutput(output)
            } else {
                LLog("scanner: session refused the motion tap")
            }
            session.commitConfiguration()
        }
        output.setSampleBufferDelegate(analyzer, queue: analyzer.queue)
    }

    /// sessionQueue-confined, synchronous detach — same reasoning as
    /// `detachTestCardTapNow`.
    private func detachScannerTapNow() {
        guard let output = scannerOutput else { return }
        output.setSampleBufferDelegate(nil, queue: nil)
        if session.outputs.contains(output) {
            session.beginConfiguration()
            session.removeOutput(output)
            session.commitConfiguration()
            LLog("scanner: motion tap detached")
        }
        scannerAnalyzer?.onSample = nil
        scannerAnalyzer?.rectangleDetector = nil
        scannerRectangleDetector = nil
        publishScannerRectangle(nil, at: Date(), force: true)
    }

    /// sessionQueue-confined. One measurement in; a capture out, or not.
    private func ingestScannerSample(_ sample: ScannerMotionAnalyzer.Sample) {
        let magnitude = sample.magnitude
        let quad = sample.quad
        let time = sample.time
        guard scannerActive, let engine = scannerEngine else { return }
        scannerRefusingOnShape = sample.refusedOnShape
        publishScannerRectangle(quad, at: time)
        #if DEBUG
        // The measurement `defaultMotionThreshold`'s TODO is waiting on. The
        // threshold has to sit above a scene's noise floor (sensor grain, AE
        // micro-adjustments) and below a hand crossing the frame, and neither
        // bound is knowable without printing what a real camera actually
        // reports. Throttled to ~1 Hz so a 30 fps tap doesn't drown the log.
        if time.timeIntervalSince(scannerLastMagnitudeLogAt) >= 1 {
            scannerLastMagnitudeLogAt = time
            // The rectangle half is logged in the same line and to the same
            // end: the corner threshold is as unmeasured today as the motion
            // one was, and this is what a field run has to read to move it.
            let rectangle = quad.map {
                String(format: " rect=%.2f cornerThreshold=%.4f documentThreshold=%.4f",
                       $0.confidence, engine.cornerStabilityThreshold,
                       engine.documentStabilityThreshold)
            } ?? " rect=none"
            let hold = engine.settleProgress(at: time)
                .map { String(format: " hold=%.0f%%", $0 * 100) } ?? ""
            // A refused move is the machine catching an ordering bug in itself,
            // and the log is where a field run reports one.
            let rejected = engine.lastRejectedTransition.map { " REJECTED=\($0)" } ?? ""
            LLog(String(format: "scanner: trigger=%@ mag=%.5f threshold=%.5f state=%@",
                        engine.trigger.rawValue, magnitude, engine.motionThreshold,
                        engine.state.rawValue) + rectangle + hold + rejected)
        }
        #endif
        let previousPhase = engine.state
        let shouldFire = engine.observe(magnitude: magnitude, quad: quad, at: time)
        // A fresh disturbance clears the steady veto. Without this the HUD
        // would keep reading "Hold the phone still" for the rest of the run
        // after one skipped pose, long after the phone had settled — the flag
        // is about the pose that was refused, not about the device.
        if engine.state == .disturbed, previousPhase != .disturbed {
            scannerWaitingForSteady = false
        }
        if shouldFire {
            // The scene says yes. The device still has a veto — see
            // `scannerDeviceIsSteady`. A vetoed pose isn't lost either way: the
            // motion machine's next settle window comes round on its own, and
            // the rectangle machine is told nothing, so it keeps its window
            // satisfied and takes the same page as soon as the phone is still.
            let steady = scannerDeviceIsSteady?() ?? true
            if steady {
                if fireScannerCapture() {
                    engine.didCapture(at: time)
                }
            } else {
                scannerWaitingForSteady = true
                LLog("scanner: ready to fire but the device is not steady — pose held")
            }
        }
        if shouldFire || engine.state != previousPhase {
            publishScannerState()
        } else if engine.settleProgress(at: time) != nil {
            // A window is running, and the HUD draws its progress — so republish
            // at the tap's own rate rather than only on a state change.
            publishScannerState()
        }
    }

    /// The prioritization to actually ask for: what we want, or the output's
    /// ceiling if that is lower.
    ///
    /// The ceiling is raised to `.quality` once, in `configureIfNeeded` — but it
    /// is read back here rather than assumed, because the property answers for
    /// the output *as currently configured* and a preset or format change can
    /// lower what it will accept. Asking for more than it allows is not a
    /// refusal but an `NSInvalidArgumentException`, and a raised exception
    /// halfway through a 36-pose set costs the whole set. One `min` makes the
    /// crash unreachable no matter what the session does to itself.
    private func allowedQualityPrioritization(
        _ requested: AVCapturePhotoOutput.QualityPrioritization
    ) -> AVCapturePhotoOutput.QualityPrioritization {
        let ceiling = photoOutput.maxPhotoQualityPrioritization
        guard requested.rawValue > ceiling.rawValue else { return requested }
        LLog("photo: quality prioritization capped to \(ceiling.rawValue)"
             + " (asked for \(requested.rawValue))")
        return ceiling
    }

    /// sessionQueue-confined. Opens a pose and asks the photo output for its
    /// first frame. Returns whether a request actually went out — the engine
    /// only commits a page as banked when one did.
    ///
    /// A pose is one frame at BLEND Off and `scannerPoseDepth` frames otherwise,
    /// requested one at a time from `finishScannerCapture` and averaged into a
    /// single image by `ScannerPoseStack`. Either way it is **one pose**: one
    /// index, one sidecar entry, one file on disk per format, so nothing
    /// downstream — the count, the target ring, the export, a solver — can tell
    /// a stacked pose from a plain one except by looking less noisy.
    @discardableResult
    private func fireScannerCapture() -> Bool {
        guard scannerActive, !scannerCapturePending else { return false }
        if let cap = scannerFrameCap, scannerFrames.count >= cap { return false }
        scannerCapturePending = true
        scannerWaitingForSteady = false
        scannerPoseIndex = scannerFrames.count
        scannerPoseQuad = scannerLatestQuad
        scannerPoseFramesRemaining = scannerPoseDepth
        scannerPoseStack = scannerPoseDepth > 1
            ? ScannerPoseStack(
                depth: scannerPoseDepth,
                scratch: (photoDirectory ?? FileManager.default.temporaryDirectory)
                    .appendingPathComponent(String(format: "pose-%05d-parts", scannerPoseIndex + 1)))
            : nil
        return requestScannerFrame()
    }

    /// sessionQueue-confined. Asks for one frame of the pose in flight.
    @discardableResult
    private func requestScannerFrame() -> Bool {
        guard scannerActive, scannerPoseFramesRemaining > 0 else { return false }
        scannerPoseFramesRemaining -= 1

        let settings: AVCapturePhotoSettings
        if let rawFormat = scannerRawPixelFormat {
            // RAW plus the processed sibling in one request: the DNG is what a
            // solver wants and the HEIC is what a human can look at without a
            // raw converter.
            let processed: [String: Any]? = photoOutput.availablePhotoCodecTypes.contains(.hevc)
                ? [AVVideoCodecKey: AVVideoCodecType.hevc]
                : nil
            settings = AVCapturePhotoSettings(
                rawPixelFormatType: rawFormat, processedFormat: processed)
        } else {
            settings = AVCapturePhotoSettings()
        }
        // The processed path only. `photoQualityPrioritization` is illegal on a
        // RAW request — `NSInvalidArgumentException: Unsupported when capturing
        // RAW`, which took an iPad to find out, because nothing in the
        // simulator captures RAW and the first real Scanner start on device
        // died on it (2026-08-16).
        //
        // **This branch is a minefield of raised exceptions, and it went two
        // days without ever being executed**: until the format dial started
        // being honoured (2026-08-17) it was reachable only on a device with no
        // Bayer RAW at all, so on the phone it was dead code that read as
        // working code. The first JPEG Scanner shoot hit the second mine below
        // within a second of starting.
        //
        // What is deliberately NOT here: `settings.maxPhotoDimensions`. The
        // value to hand it would be `selectedPhotoDimensions`, which describes
        // the *video* format — but a Scanner run has switched the session to
        // `.photo`, so that size is one the active format need not list (a
        // third exception), and asking for it would shoot pages at a fraction
        // of the sensor. The output-level value `startScanner` sets from the
        // active format's own largest supported size governs instead, exactly
        // as it always has for RAW.
        //
        // What is: the quality preference, which is worth stating here — there
        // is no window to starve, since the next frame waits on a human moving
        // an object, and every frame is a measurement. It goes through the
        // output's ceiling because asking above it is the mine that went off:
        // `photoQualityPrioritization must not be higher than
        // self.maxPhotoQualityPrioritization`. `configureIfNeeded` lifts that
        // ceiling to `.quality`; the clamp keeps the ask legal even if a later
        // reconfiguration lowers it.
        if scannerRawPixelFormat == nil {
            // A guided frame (#131) asks for balance instead: its shutter has
            // to land on a countdown the person is stepping to, hundreds of
            // times in a row, and the slowest processing is the latest shutter
            // and the warmest phone.
            settings.photoQualityPrioritization = allowedQualityPrioritization(
                guideRunActive ? .balanced : .quality)
        }
        scannerPoseIndexByRequest[settings.uniqueID] = scannerPoseIndex
        // The geometry this pose is being shot on, frozen when the pose opened.
        // It rides to the sidecar in `handleScannerPhoto` and no further:
        // nothing here touches the frame itself.
        if let quad = scannerPoseQuad {
            scannerQuadByRequest[settings.uniqueID] = quad
        }
        photoOutput.capturePhoto(with: settings, delegate: self)
        return true
    }

    /// sessionQueue-confined. Hands the overlay its quad, but only when it has
    /// really moved.
    ///
    /// The detector runs at 10 Hz and its corners jitter by a fraction of a
    /// percent on a stationary page. Publishing every one of those would
    /// invalidate the capture screen's body ten times a second for a change
    /// nobody can see — and this is the screen with forty-odd observers on it.
    /// So a quad goes out when it appears, when it disappears, or when a corner
    /// has moved a visible amount; and never more often than 10 Hz.
    ///
    /// The threshold is deliberately far below the settle test's: this decides
    /// whether a *line moves on screen*, not whether the page is still.
    private func publishScannerRectangle(_ quad: NormalizedQuad?, at time: Date, force: Bool = false) {
        let previous = scannerPublishedQuad
        scannerLatestQuad = quad
        if !force {
            switch (previous, quad) {
            case (nil, nil):
                return
            case (let old?, let new?):
                guard old.maxCornerDistance(to: new) > 0.002,
                      time.timeIntervalSince(scannerQuadPublishedAt) >= 0.1 else { return }
            default:
                break  // appeared or disappeared — always worth drawing.
            }
        }
        scannerPublishedQuad = quad
        scannerQuadPublishedAt = time
        DispatchQueue.main.async { self.scannerRectangle = quad }
    }

    /// sessionQueue-confined. Called from the capture delegate as each part of
    /// a pose lands.
    fileprivate func handleScannerPhoto(_ photo: AVCapturePhoto) {
        guard scannerActive, let directory = photoDirectory else { return }
        guard let index = scannerPoseIndexByRequest[photo.resolvedSettings.uniqueID] else { return }

        // A stacked pose's parts never reach the disk under their own name:
        // they are folded into the running average and the pose is written once,
        // when its last frame has landed (see `finishScannerPose`).
        if let stack = scannerPoseStack {
            let isFirstFrame = scannerPoseFramesRemaining == scannerPoseDepth - 1
            if photo.isRawPhoto {
                // The Bayer buffer is what gets averaged; the whole DNG is
                // pulled only for the pose's first frame, whose tags describe
                // the stack (one locked exposure, one sensor). Asking for tens
                // of megabytes of file data per frame would be pure waste.
                let buffer = photo.pixelBuffer
                let reference = isFirstFrame ? photo.fileDataRepresentation() : nil
                scannerStackQueue.async { stack.addRaw(buffer, dngData: reference) }
            } else if let data = photo.fileDataRepresentation() {
                let ext = scannerRawPixelFormat != nil ? "heic" : "jpg"
                scannerStackQueue.async { stack.addProcessed(data, fileExtension: ext) }
            }
            return
        }

        guard let data = photo.fileDataRepresentation() else { return }

        // Sequential and deterministic, assigned at request time — never read
        // back off the filesystem, whose ordering is not a promise anyone made.
        let isRaw = photo.isRawPhoto
        let name = String(format: "frame-%05d.%@", index + 1,
                          isRaw ? "dng" : (scannerRawPixelFormat != nil ? "heic" : "jpg"))
        let url = directory.appendingPathComponent(name)
        let written = isRaw
            ? ((try? data.write(to: url)) != nil)
            : writeCapturedPhoto(data, to: url)
        guard written else { return }

        if isRaw || scannerRawPixelFormat == nil {
            // The frame itself: the DNG, or — on the honest fallback — the
            // processed still standing in for it.
            var frame = ScannerFrame(raw: url, processed: nil)
            if index < scannerFrames.count {
                frame.processed = scannerFrames[index].processed
                scannerFrames[index] = frame
            } else {
                scannerFrames.append(frame)
            }
            // Only the primary file is registered as a project frame, so every
            // count in the app (HUD, target ring, stack estimate) means poses.
            photoURLs.append(url)
            let captureTime = Date()
            // A guided frame: the pause before it rides the time axis, and
            // what the guide knew at the shutter goes into its own sidecar
            // under the same index and the same clock time.
            let guided = guideFrameByPose.removeValue(forKey: index)
            scannerWriter?.append(FrameTimestamps.Entry(
                frame: index,
                captureTime: captureTime,
                shutter: videoDevice?.exposureDuration.seconds ?? 0,
                iso: Double(videoDevice?.iso ?? 0),
                ev: 0,
                // Present only when there was a rectangle at the moment the
                // shutter was asked for — the key's absence is how a later
                // correction knows this frame has no geometry to rectify from.
                rectangle: scannerQuadByRequest[photo.resolvedSettings.uniqueID],
                pausedBefore: guided.flatMap { $0.entry.pausedBefore }))
            if var entry = guided?.entry {
                entry.frame = index
                entry.captureTime = captureTime
                if guideLogWriter?.append(entry) != true {
                    LLog("guide: could not write frame \(index + 1) to \(ShapeGuideLog.fileName)")
                }
            }
        } else if index < scannerFrames.count {
            scannerFrames[index].processed = url
        }
    }

    /// sessionQueue-confined. One capture request has finished, RAW and
    /// processed sibling included.
    ///
    /// At BLEND Off that is the whole pose. Deeper than that, it is one frame of
    /// it: the next is asked for here, so a pose's frames go out one at a time
    /// and only one full-sensor capture is ever in flight.
    fileprivate func finishScannerCapture(uniqueID: Int64) {
        scannerPoseIndexByRequest.removeValue(forKey: uniqueID)
        scannerQuadByRequest.removeValue(forKey: uniqueID)
        if scannerPoseFramesRemaining > 0 {
            requestScannerFrame()
            return
        }
        guard scannerPoseStack != nil else {
            releaseScannerPose()
            return
        }
        finishScannerPose()
    }

    /// sessionQueue-confined. The pose's frames are all in; average them and
    /// write the one image the pose is.
    ///
    /// The gate stays closed across the whole of this — `scannerCapturePending`
    /// is only released on the far side — so a scene that re-settles while a
    /// stack is still being written cannot open a second pose on top of it.
    private func finishScannerPose() {
        guard let stack = scannerPoseStack, let directory = photoDirectory else {
            releaseScannerPose()
            return
        }
        scannerPoseStack = nil
        scannerStacking = true
        publishScannerState()
        let index = scannerPoseIndex
        let quad = scannerPoseQuad
        let wantsRAW = scannerRawPixelFormat != nil
        let shutter = videoDevice?.exposureDuration.seconds ?? 0
        let iso = Double(videoDevice?.iso ?? 0)
        scannerStackQueue.async {
            let result = stack.finalize(directory: directory, index: index, wantsRAW: wantsRAW)
            self.sessionQueue.async {
                self.scannerStacking = false
                guard self.scannerActive else { return }
                // Same bookkeeping an unstacked pose does, in the same order:
                // the primary file is the project frame, the sibling hangs off
                // it, and the sidecar entry carries the corners the shutter was
                // pressed on.
                if let primary = result.raw ?? result.processed {
                    var frame = ScannerFrame(raw: primary, processed: nil)
                    if result.raw != nil { frame.processed = result.processed }
                    if index < self.scannerFrames.count {
                        self.scannerFrames[index] = frame
                    } else {
                        self.scannerFrames.append(frame)
                    }
                    self.photoURLs.append(primary)
                    self.scannerWriter?.append(FrameTimestamps.Entry(
                        frame: index,
                        captureTime: Date(),
                        shutter: shutter,
                        iso: iso,
                        ev: 0,
                        rectangle: quad))
                }
                self.releaseScannerPose()
            }
        }
    }

    /// sessionQueue-confined. The pose is done: open the gate, republish, and
    /// stop the run if it has met its target.
    private func releaseScannerPose() {
        scannerCapturePending = false
        scannerPoseFramesRemaining = 0
        scannerPoseStack = nil
        let count = scannerFrames.count
        DispatchQueue.main.async { self.photoCount = count }
        publishScannerState()
        if let cap = scannerFrameCap, count >= cap {
            LLog("scanner: reached the \(cap)-pose target")
            finishScannerOnQueue()
        }
    }

    /// sessionQueue-confined.
    private func publishScannerState() {
        guard scannerActive, let engine = scannerEngine else {
            DispatchQueue.main.async { self.scannerState = nil }
            return
        }
        let state = ScannerState(
            phase: engine.state.rawValue,
            frames: scannerFrames.count,
            shutterSeconds: videoDevice?.exposureDuration.seconds ?? 0,
            iso: videoDevice?.iso ?? 0,
            isCapturingRAW: scannerRawPixelFormat != nil,
            wantedRAW: scannerWantedRAW,
            settleProgress: engine.settleProgress(at: Date()),
            waitingForDeviceSteady: scannerWaitingForSteady,
            hasRectangle: engine.isTrackingRectangle,
            waitingForRectangle: engine.isWaitingForRectangle,
            trigger: engine.trigger.rawValue,
            refusingOnShape: scannerRefusingOnShape,
            framesPerPose: scannerPoseDepth,
            isStacking: scannerStacking)
        DispatchQueue.main.async {
            if self.scannerState != state { self.scannerState = state }
        }
    }

    /// sessionQueue-confined. Tears the run down exactly once — the stop
    /// button, the pose cap and the screen teardown all arrive here.
    private func finishScannerOnQueue() {
        guard scannerActive else { return }
        // The lamp goes out first, before any of the slower teardown: it is the
        // one part of a run the room can see, so it should stop the moment the
        // run does rather than a beat later.
        disableScannerTorch()
        // A guided run comes down through here too: it was a Scanner-path run
        // with another engine's shutter (see `startGuideRun`).
        let wasGuided = guideRunActive
        if wasGuided {
            guideRunActive = false
            guideLogWriter?.close()
            guideLogWriter = nil
            guideFrameByPose = [:]
            restoreConstituentSwitchingAfterRun()
        }
        scannerActive = false
        scannerCapturePending = false
        detachScannerTapNow()
        scannerEngine?.stop()
        scannerEngine = nil
        scannerWriter?.close()
        scannerWriter = nil
        scannerPoseIndexByRequest = [:]
        scannerQuadByRequest = [:]
        scannerLatestQuad = nil
        scannerWaitingForSteady = false
        scannerRefusingOnShape = false
        // A pose caught mid-stack is abandoned rather than finished: its frames
        // exist only in an accumulator and a scratch directory that goes with
        // it, and a set gains nothing from one more page written after the
        // operator has stopped the run.
        scannerPoseFramesRemaining = 0
        scannerPoseStack = nil
        scannerStacking = false
        let urls = photoURLs
        // TODO (Phase 2, export): offer the perspective correction here, or
        // wherever the finished set is presented. Everything it needs is
        // already on disk and complete —
        //
        //     PerspectiveCorrector.correctSequence(in: directory, aspect: hint)
        //
        // reads the corners out of `frames.timestamps` and writes
        // `frame-NNNNN-corrected.heic` beside each pose that had a rectangle in
        // view. It is not called from here on purpose: the aspect hint is the
        // operator's (`ScannerAspectSetting`, on the capture screen), correcting
        // a 36-pose set is seconds of GPU work that belongs behind an explicit
        // "Correct perspective" action rather than in a capture teardown, and
        // the originals stay untouched either way.
        LLog(wasGuided ? "guide: end after \(urls.count) frames" : "scanner: end after \(urls.count) poses")
        CaptureSessionLogger.shared.log(
            "capture_end", ["kind": wasGuided ? "shapeGuide" : "scanner", "frameCount": urls.count])
        scannerFrameCap = nil
        scannerFrames = []

        // Hand the camera back. The run owned the exposure; the framing screen
        // shouldn't inherit a frozen one. A guided run never took the exposure
        // or the focus, so it has nothing to hand back.
        if !wasGuided,
           let device = videoDevice, !exposureLocked, (try? device.lockForConfiguration()) != nil {
            if device.isExposureModeSupported(.continuousAutoExposure) {
                device.exposureMode = .continuousAutoExposure
            }
            if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                device.whiteBalanceMode = .continuousAutoWhiteBalance
            }
            if device.isFocusModeSupported(.continuousAutoFocus) {
                device.focusMode = .continuousAutoFocus
            }
            device.unlockForConfiguration()
        }
        if let preset = scannerPreviousPreset {
            scannerPreviousPreset = nil
            session.beginConfiguration()
            session.sessionPreset = preset
            session.commitConfiguration()
            applyCaptureFormat(resolution: selectedResolution, fps: selectedFrameRate)
            publishFormat()
        }
        if scannerArmedPhotoAspect {
            scannerArmedPhotoAspect = false
            disarmPhotoAspectPreview()
        }
        releaseRunFocusLock()
        DispatchQueue.main.async {
            self.isIntervalRunning = false
            LLPerf.event("run flag off", wasGuided ? "shape guide finished" : "scanner finished")
            self.scannerState = nil
            if wasGuided { self.isGuideRunning = false }
            if !urls.isEmpty {
                self.onFinishPhotos?(urls)
            }
        }
    }

    // MARK: - Shape guide (a guided handheld interval — #131)
    //
    // The capture half of Shape-mation: a handheld shoot in which a guide says
    // where the subject should sit and how big, and the frames come on a
    // countdown that follows the person (`docs/shape-guide-capture.md`).
    //
    // **The camera's part is deliberately small.** The run is a Scanner-path
    // run — the same full-sensor stills, the same pose bookkeeping, the same
    // `frames.timestamps`, the same teardown — with nothing here deciding when
    // to fire. The capture screen's `ShapeGuideSession` owns the tracker, the
    // alignment and the countdown, and calls `fireGuideFrame` on the beat.
    //
    // What it does **not** take from Scanner, because a walk towards a subject
    // is not a page on a desk: the exposure, white balance and focus lock (all
    // three have to follow the scene), and the lamp.
    //
    // What it adds: the zoom and the lens are held for the whole run
    // (`selectStop` refuses, and the combined camera's lens switching is
    // locked) — the subject's size on screen is the run's measure of distance,
    // and a zoom change or a lens hand-over mid-shoot would break it.

    /// The most pixels a guided frame is asked for: a little over the 4032 ×
    /// 3024 every recent lens offers, so that size is the one chosen.
    private static let guideFramePixelCeiling = 13_000_000

    /// What the guide knew at the moment a frame was asked for. `frame` and
    /// `captureTime` are filled in when the frame lands.
    struct GuideFrame {
        var entry: ShapeGuideLog.Entry
    }

    /// Whether a guided run is in flight — the main-thread mirror the capture
    /// screen reads.
    @Published private(set) var isGuideRunning = false

    #if DEBUG
    /// `LL_SHAPEGUIDE`'s running states: the run flag up with no run behind
    /// it, so the simulator can draw the HUD.
    func stageGuideRun() { isGuideRunning = true }
    #endif

    /// Starts a guided run. `preferRAW` is the format dial's answer, as it is
    /// for Scanner. `plan`, when the shoot follows one, is written beside the
    /// frames so it stays with the shoot. `completion` reports, on the main
    /// queue, whether the run actually started.
    func startGuideRun(
        preferRAW: Bool, plan: ShapeGuidePlan?, completion: @escaping (Bool) -> Void
    ) {
        sessionQueue.async {
            guard !self.movieOutput.isRecording, self.intervalTimer == nil,
                  !self.isLiveBlendActive, !self.scannerActive else {
                LLog("guide: start refused — another capture is in flight")
                DispatchQueue.main.async { completion(false) }
                return
            }
            // The other preview taps come off, as for every capture start. The
            // guide's own tap stays: the tracker must not lose the subject
            // across the first frame.
            self.detachTestCardTapNow()
            self.detachFramingTapNow()
            self.detachShapeTapNow()

            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("guide-\(self.runIdentity.mint().uuidString)")
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                LLog("guide: could not create temp directory: \(error)")
                DispatchQueue.main.async { completion(false) }
                return
            }

            // Full-sensor stills, as Scanner shoots them. Arming the mode has
            // already put the viewfinder on the photo preset, so this is a
            // no-op for the tracker's frames in the normal case.
            self.scannerPreviousPreset = self.session.sessionPreset
            if self.session.sessionPreset != .photo {
                self.session.beginConfiguration()
                self.session.sessionPreset = .photo
                self.session.commitConfiguration()
            }
            self.scannerWantedRAW = preferRAW
            self.scannerRawPixelFormat = preferRAW ? self.availableBayerRawFormats().first : nil
            if preferRAW, self.scannerRawPixelFormat == nil {
                LLog("guide: no Bayer RAW under the photo configuration — capturing processed stills")
            }
            self.publishFormat()
            // The lens's twelve-megapixel size, not its largest. Scanner takes
            // the whole sensor because a page is read at 100 %; a walk is a
            // few hundred frames on a countdown, and on a 48 MP sensor each of
            // those would take a second or more to land, heat the phone and
            // weigh four times as much — for a clip that plays at 4K.
            if let sizes = self.videoDevice?.activeFormat.supportedMaxPhotoDimensions, !sizes.isEmpty {
                let pixels = { (size: CMVideoDimensions) in Int(size.width) * Int(size.height) }
                let chosen = sizes.filter { pixels($0) <= Self.guideFramePixelCeiling }
                    .max { pixels($0) < pixels($1) }
                    ?? sizes.min { pixels($0) < pixels($1) }
                if let chosen {
                    self.photoOutput.maxPhotoDimensions = chosen
                    LLog("guide: frames at \(chosen.width)×\(chosen.height)"
                         + " (the lens offers \(sizes.map { "\($0.width)×\($0.height)" }.joined(separator: ", ")))")
                }
            }
            CaptureRotation.apply(
                CaptureRotation.angle(for: self.captureOrientation()),
                to: self.photoOutput.connection(with: .video))

            self.photoDirectory = directory
            self.photoURLs = []
            self.scannerFrames = []
            self.scannerFrameCap = nil
            self.scannerCapturePending = false
            self.scannerActive = true
            self.guideRunActive = true
            self.scannerWriter = FrameTimestampWriter(directory: directory)
            self.guideLogWriter = ShapeGuideLogWriter(directory: directory)
            if self.guideLogWriter == nil {
                LLog("guide: could not open \(ShapeGuideLog.fileName) — the run goes on without its record")
            }
            self.guideFrameByPose = [:]
            self.scannerPoseIndexByRequest = [:]
            self.scannerPoseDepth = 1
            self.scannerPoseFramesRemaining = 0
            self.scannerPoseStack = nil
            self.scannerStacking = false
            self.scannerEngine = nil
            if let plan {
                do {
                    try plan.write(to: directory.appendingPathComponent(ShapeGuidePlan.fileName))
                } catch {
                    LLog("guide: could not store the plan with the shoot — \(error.localizedDescription)")
                }
            }

            // One lens for the whole shoot: the combined camera may not hand
            // over to another constituent mid-run. (The stop itself is held by
            // `selectStop`.)
            self.lockConstituentSwitchingForRun()

            let projectID = self.runIdentity.current ?? self.runIdentity.mint()
            CaptureSessionLogger.shared.log("capture_start", [
                "kind": "shapeGuide",
                "projectID": projectID.uuidString,
                "raw": self.scannerRawPixelFormat != nil,
                "rawRequested": preferRAW,
                "plan": plan?.id.uuidString ?? "",
                "waypoints": plan?.waypoints.count ?? 0,
            ])
            LLog("guide: start raw=\(self.scannerRawPixelFormat != nil) (requested \(preferRAW))"
                 + " plan=\(plan.map { "\($0.name), \($0.waypoints.count) waypoints" } ?? "none")"
                 + " zoom=\(String(format: "%.2f", Double(self.videoDevice?.videoZoomFactor ?? 0)))")

            DispatchQueue.main.async {
                self.photoCount = 0
                self.captureRunStartedAt = Date()
                self.liveExposure = nil
                self.isIntervalRunning = true
                self.isGuideRunning = true
                completion(true)
            }
        }
    }

    /// Takes one guided frame now. `completion` reports, on the main queue,
    /// whether a request actually went out — it does not when the frame before
    /// is still being written, and the caller asks again on its next tick.
    func fireGuideFrame(_ frame: GuideFrame, completion: @escaping (Bool) -> Void) {
        sessionQueue.async {
            guard self.guideRunActive else {
                DispatchQueue.main.async { completion(false) }
                return
            }
            let index = self.scannerFrames.count
            guard self.fireScannerCapture() else {
                LLog("guide: frame \(index + 1) held — the frame before is still landing")
                DispatchQueue.main.async { completion(false) }
                return
            }
            self.guideFrameByPose[index] = frame
            DispatchQueue.main.async { completion(true) }
        }
    }

    func stopGuideRun(source: CaptureSessionLogger.StopSource = .phone) {
        CaptureSessionLogger.shared.log("stop_requested", ["source": source.rawValue, "kind": "shapeGuide"])
        cancelScheduledStop()
        sessionQueue.async {
            guard self.guideRunActive else { return }
            self.finishScannerOnQueue()
        }
    }

    /// Attaches the Shape guide's tracker tap. Idle or running — the tap is
    /// put on while the mode is armed and stays through the run. If the
    /// session will not take another video output (the Watch's framing tap
    /// may hold the slot), the guide says so in the log and the caller shows
    /// that tracking is unavailable.
    func startGuideTap(_ tracker: ShapeGuideTracker, completion: ((Bool) -> Void)? = nil) {
        sessionQueue.async {
            // The Photo viewfinder's shape pass and the guide never run
            // together (different modes); its output would only take the slot.
            self.detachShapeTapNow()
            let output: AVCaptureVideoDataOutput
            if let existing = self.guideOutput {
                output = existing
            } else {
                output = AVCaptureVideoDataOutput()
                output.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                ]
                output.alwaysDiscardsLateVideoFrames = true
                self.guideOutput = output
            }
            var attached = self.session.outputs.contains(output)
            if !attached {
                self.runTapTransaction("guide tap attached") {
                    if self.session.canAddOutput(output) {
                        self.session.addOutput(output)
                        attached = true
                    } else {
                        LLog("guide: session refused the tracker tap — tracking unavailable")
                    }
                }
            }
            if attached {
                output.setSampleBufferDelegate(tracker, queue: tracker.queue)
            }
            DispatchQueue.main.async { completion?(attached) }
        }
    }

    func stopGuideTap() {
        sessionQueue.async {
            // Never under a guided run: the run's own stop takes the tap off
            // after the last frame.
            guard !self.guideRunActive, let output = self.guideOutput else { return }
            output.setSampleBufferDelegate(nil, queue: nil)
            if self.session.outputs.contains(output) {
                self.runTapTransaction("guide tap detached") { self.session.removeOutput(output) }
                LLog("guide: tracker tap detached")
            }
        }
    }

    #else

    /// macOS has no manual exposure, no per-format ISO envelope and no RAW
    /// photo capture, so there is no ramp to run and no Scanner to run it
    /// beside. Neither is offered in the MODE dial there; the Scanner stubs
    /// exist so the shared teardown paths still compile.

    // MARK: Light Ladder on the Mac — stepped by hand, sessionQueue-confined
    // The phone's ladder is a box of constraints handed to the ramp per
    // window (`advanceLadder`); without a ramp the Mac keeps the half a
    // table still says on its own — the rung's spacing and depth — and lets
    // the operator do the stepping. Same `LadderState` for the rail and
    // toast, same `Logs/ladder-*.jsonl` for the bench.

    private var ladderRequestedForRun: LightLadder?
    private var ladderRungIndex: Int?
    private var ladderChangeCount = 0
    private var ladderWriter: LadderWindowWriter?

    /// A Mac camera reports no exposure, so there is nothing to meter: the
    /// light panel draws without a scene EV and the rung is the operator's.
    func setLadderPreview(enabled: Bool) {}

    /// sessionQueue-confined. The opening rung is the one the operator
    /// picked; a table with no such index opens on its brightest rung.
    private func armLadderByHand(_ ladder: LightLadder, rung index: Int) -> Rung {
        let normalized = ladder.normalized()
        let opening = normalized.rungs.indices.contains(index) ? index : 0
        ladderRequestedForRun = normalized
        ladderRungIndex = opening
        ladderChangeCount = 0
        let rung = normalized.rungs[opening]
        ladderWriter = LadderWindowWriter(runStartedAt: Date())
        ladderWriter?.writeHeader(ladder: normalized, rungIndex: opening, sceneEV: nil, pipeline: "jpeg")
        ladderWriter?.append(window: 0, rungIndex: opening, rung: rung, sceneEV: nil,
                             pacing: LightLadderPacing(rung: rung), changed: false)
        DispatchQueue.main.async { self.activeIntervalSeconds = rung.intervalSeconds }
        LLog("ladder: armed '\(normalized.name)' on '\(rung.name)' by hand — every \(rung.intervalSeconds)s, blend \(rung.blendFrames), exposure auto")
        return rung
    }

    /// The operator stepped the running ladder. The rung's spacing and depth
    /// go to the blend controller for the next window — never the one in
    /// flight, the rule the phone's boundary step keeps too — and the rail
    /// and toast follow through `ladderState`. Idle, there is no run to
    /// step; the capture screen holds the armed rung itself.
    func setLadderRung(_ index: Int) {
        sessionQueue.async {
            guard let ladder = self.ladderRequestedForRun, ladder.rungs.indices.contains(index),
                  index != self.ladderRungIndex else { return }
            let before = self.ladderRungIndex ?? index
            self.ladderRungIndex = index
            self.ladderChangeCount += 1
            let rung = ladder.rungs[index]
            self.liveBlendController?.setIntervalSeconds(rung.intervalSeconds)
            self.liveBlendController?.setFrameTarget(rung.blendFrames)
            DispatchQueue.main.async { self.activeIntervalSeconds = rung.intervalSeconds }
            self.ladderWriter?.append(
                window: self.photoURLs.count, rungIndex: index, rung: rung, sceneEV: nil,
                pacing: LightLadderPacing(rung: rung), changed: true)
            LLog("ladder: stepped \(before < index ? "down" : "up") to '\(rung.name)' by hand at output \(self.photoURLs.count) — every \(rung.intervalSeconds)s, blend \(rung.blendFrames)")
            self.publishLadderState()
        }
    }

    /// sessionQueue-confined. No smoothed EV and no governor here: the pacing
    /// is the rung's as asked, and the rung below is a suggestion, not a
    /// threshold.
    private func publishLadderState() {
        guard let ladder = ladderRequestedForRun, let index = ladderRungIndex,
              index < ladder.rungs.count else {
            DispatchQueue.main.async { self.ladderState = nil }
            return
        }
        let rung = ladder.rungs[index]
        let pacing = LightLadderPacing(rung: rung)
        let state = LadderState(
            ladderName: ladder.name,
            rungIndex: index,
            rungNames: ladder.rungs.map(\.name),
            spans: ladder.drawingSpans(),
            smoothedEV: nil,
            intervalSeconds: pacing.intervalSeconds,
            blendFrames: pacing.blendFrames,
            readoutLine: pacing.readoutLine(rungName: rung.name),
            changeCount: ladderChangeCount,
            nextRungName: index + 1 < ladder.rungs.count ? ladder.rungs[index + 1].name : nil,
            nextRungThresholdEV: rung.lowerBoundEV,
            previousRungName: index > 0 ? ladder.rungs[index - 1].name : nil)
        DispatchQueue.main.async {
            if self.ladderState != state { self.ladderState = state }
        }
    }

    /// No ramp to end on the Mac; what ends here is the hand-stepped ladder.
    private func endHolyGrailIfActive() {
        if let ladder = ladderRequestedForRun {
            LLog("ladder: end of '\(ladder.name)' after \(ladderChangeCount) rung change(s) by hand")
        }
        ladderRequestedForRun = nil
        ladderRungIndex = nil
        ladderWriter?.close()
        ladderWriter = nil
        DispatchQueue.main.async {
            self.activeIntervalSeconds = nil
            self.ladderState = nil
        }
    }

    var isScannerActive: Bool { false }
    var scannerDeviceIsSteady: (() -> Bool)? {
        get { nil }
        set { _ = newValue }
    }
    func startScanner(
        frameCap: Int? = nil, preferRAW: Bool = true,
        aspect: PerspectiveAspect = .auto,
        framesPerPose: Int = 1
    ) {}
    func stopScanner(source: CaptureSessionLogger.StopSource = .phone) {}
    func captureScannerPoseNow() {}
    func deleteLastScannerFrame(completion: ((Int) -> Void)? = nil) {
        DispatchQueue.main.async { completion?(0) }
    }

    #endif

    // MARK: - Shutter ceiling for blend runs

    // These two live OUTSIDE the ramp section above on purpose: the live-blend
    // start/stop paths that call them are shared with macOS, so a copy that
    // only exists on iOS breaks the Mac build. Their bodies are iOS-only —
    // `activeVideoMaxFrameDuration` is an AVCaptureDevice API the Mac doesn't
    // offer — so on macOS they are simply no-ops.

    /// What `activeVideoMaxFrameDuration` was before a blend run relaxed it.
    private var pinnedVideoMaxFrameDuration: CMTime?
    /// What `activeVideoMinFrameDuration` was before a blend run throttled
    /// the stream. sessionQueue-confined.
    private var pinnedVideoMinFrameDuration: CMTime?
    /// The stream rate the running depth strictly needs (frames per second),
    /// nil for the open-ended depths. sessionQueue-confined.
    private var streamNeededFPS: Double?
    /// The policy the running blend was started under. sessionQueue-confined.
    private var streamPolicyForRun: StreamRatePolicy?
    /// The rate the run opened at under its policy (nil = the configured
    /// rate), so cooling can return to it. sessionQueue-confined.
    private var streamStartFPS: Double?
    /// Whether the serious-pressure floor was applied during this run —
    /// what Auto's self-learning counts. sessionQueue-confined.
    private var streamFloorEngaged = false
    /// The rate the tap streams at after throttling, for the run's log.
    private(set) var streamFrameRate: Double?

    /// Let the shutter reach the exposure the ramp is asking for.
    ///
    /// Interval blending taps the VIDEO output, and a video frame's exposure
    /// can never exceed its own frame duration. `applyCaptureFormat` pins
    /// `min == max`, so the ceiling is 1/fps — 40 ms at 25 fps. Measured on a
    /// 16 Pro (2026-08-22): the ramp commanded 1.0 s at ISO 97, the sensor
    /// delivered 0.0399 s at ISO 2534, and AE made up all 4.7 stops with gain
    /// so nothing looked wrong. The DNG path was never affected because it
    /// captures through the PHOTO output, which the frame duration does not
    /// bound — which is why the same shoot reached 1.0 s there.
    ///
    /// Only the MAXIMUM moves. The minimum stays where the format put it, so
    /// bright scenes still run at the configured rate and only a scene that
    /// actually needs a long exposure slows the delivered rate down — exactly
    /// what the iPads were already doing when they shot 1 fps in Psycho.
    private func relaxVideoFrameDurationForBlend(interval: Double) {
        #if os(iOS)
        guard let device = videoDevice else { return }
        var ceiling = min(device.activeFormat.maxExposureDuration.seconds,
                          max(0.05, interval))
        let current = device.activeVideoMaxFrameDuration
        guard current.isValid, current.seconds > 0 else { return }
        // Bounded by the format's own slowest rate, like every other frame-
        // duration write here (`setStreamRate`, `frameDuration(forNominal:in:)`):
        // a duration outside the advertised range is an uncatchable
        // NSException, and `maxExposureDuration` is not a promise about frame
        // durations — a 16 Pro's formats happen to take 1 s, a lens this run
        // was just pinned to may not.
        let pinnedFPS = 1 / (pinnedVideoMinFrameDuration ?? device.activeVideoMinFrameDuration).seconds
        let ranges = device.activeFormat.videoSupportedFrameRateRanges
        if let range = ranges.first(where: { pinnedFPS >= $0.minFrameRate - 0.01 && pinnedFPS <= $0.maxFrameRate + 0.01 })
            ?? ranges.min(by: { abs($0.maxFrameRate - pinnedFPS) < abs($1.maxFrameRate - pinnedFPS) }),
           range.maxFrameDuration.isValid, range.maxFrameDuration.seconds > 0 {
            ceiling = min(ceiling, range.maxFrameDuration.seconds)
        }
        guard ceiling > current.seconds * 1.01 else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if pinnedVideoMaxFrameDuration == nil { pinnedVideoMaxFrameDuration = current }
            device.activeVideoMaxFrameDuration =
                CMTimeMakeWithSeconds(ceiling, preferredTimescale: 1_000_000)
            LLog(String(format:
                "liveblend: shutter ceiling raised %.3fs → %.2fs (video frame duration)",
                current.seconds, ceiling))
        } catch {
            LLog("liveblend: could not raise the shutter ceiling — \(error.localizedDescription)")
        }
        #endif
    }

    /// Puts the frame rate back where the format pinned it. A relaxed ceiling
    /// left behind would let a later VIDEO recording drop frames in low light,
    /// and a throttled floor would leave the preview crawling.
    private func restoreVideoFrameDuration() {
        #if os(iOS)
        if streamPolicyForRun == .auto, streamNeededFPS != nil || streamStartFPS != nil || streamFloorEngaged {
            StreamRateLearning.noteAutoRun(engaged: streamFloorEngaged)
        }
        streamPolicyForRun = nil
        streamStartFPS = nil
        streamFloorEngaged = false
        streamNeededFPS = nil
        streamFrameRate = nil
        guard let device = videoDevice,
              pinnedVideoMaxFrameDuration != nil || pinnedVideoMinFrameDuration != nil
        else { return }
        let pinnedMin = pinnedVideoMinFrameDuration
        let pinnedMax = pinnedVideoMaxFrameDuration
        pinnedVideoMinFrameDuration = nil
        pinnedVideoMaxFrameDuration = nil
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            // Minimum first: it is the shorter duration, so min ≤ max holds
            // at both writes. (Throttling writes them the other way round.)
            if let pinnedMin { device.activeVideoMinFrameDuration = pinnedMin }
            if let pinnedMax { device.activeVideoMaxFrameDuration = pinnedMax }
        } catch {
            LLog("liveblend: could not restore the frame duration — \(error.localizedDescription)")
        }
        #endif
    }

    // MARK: - Stream throttle (the thermal lever)

    /// Runs the blend tap at the rate the window needs, not the format's
    /// pinned rate.
    ///
    /// The JPEG blend path streams the full-resolution tap at the pinned
    /// 30 fps for the whole run regardless of depth: a depth-1 run at 2 s
    /// discards 59 of every 60 frames while the ISP works flat out, and on the
    /// 2026-09-01 sunset the iPhone 12 Pro reached thermal critical at 16 min
    /// that way — the same as unthrottled. The photo-output runs on the same
    /// phone held serious for an hour and more. Apple's guidance for camera
    /// system pressure is this exact lever: "System pressure can be
    /// effectively mitigated by lowering the device's
    /// activeVideoMinFrameDuration" (`AVCaptureDevice.h`). A timelapse can
    /// tolerate a reduced frame rate by definition, and nothing else changes —
    /// same lens, same format, same resolution.
    ///
    /// What happens is the user's policy (`StreamRatePolicy`, Settings ▸
    /// Advanced ▸ Performance): Full never throttles; Reduced opens at twice
    /// the strict need; Auto opens at the configured rate — or reduced, once
    /// this device has learned it needs to — and meets the pressure floor
    /// below. The arithmetic lives in `StreamRatePlan`. sessionQueue-confined.
    private func throttleBlendStreamForRun(interval: Double, depth: BlendDepth) {
        #if os(iOS)
        guard let device = videoDevice else { return }
        let policy = StreamRatePolicy.current
        streamPolicyForRun = policy
        streamFloorEngaged = false
        let needed = StreamRatePlan.neededFPS(
            depth: depth, intervalSeconds: interval,
            throttledTarget: depth == .throttled
                ? Self.throttledFrameTarget(pipeline: "standard", interval: interval)() : nil)
        streamNeededFPS = needed
        streamStartFPS = StreamRatePlan.startFPS(
            policy: policy, neededFPS: needed, learnedReduced: StreamRateLearning.learnedReduced)
        LLog(String(format: "liveblend: stream policy %@%@ — %@ every %.1fs needs %@",
                    policy.rawValue,
                    policy == .auto && StreamRateLearning.learnedReduced ? " (learned reduced)" : "",
                    depth.token, interval,
                    needed.map { String(format: "%.2f fps", $0) } ?? "an open-ended rate"))
        guard let start = streamStartFPS else { return }
        setStreamRate(fps: start, on: device, reason: "\(policy.rawValue) start rate")
        #endif
    }

    #if os(iOS)
    /// The serious-pressure floor under the run's policy: the depth's need
    /// with headroom (open depths to `StreamRatePlan.openDepthPressuredFPS`),
    /// never below the format's own floor. Full does nothing here.
    private func applyPressureFloorToStream() {
        guard let device = videoDevice, liveBlendController?.isActive == true,
              let policy = streamPolicyForRun,
              let floor = StreamRatePlan.floorFPS(policy: policy, neededFPS: streamNeededFPS)
        else { return }
        streamFloorEngaged = true
        setStreamRate(fps: floor, on: device, reason: "camera system pressure serious")
    }

    /// Cooling under Auto: back to the rate the run opened at (Reduced stays
    /// reduced; Full never moved). Only at nominal — fair sits between and
    /// the 2026-09-02 runs oscillated fair↔serious for minutes at a time, so
    /// returning at fair would just flap the frame duration.
    private func liftPressureFloorFromStream() {
        guard let device = videoDevice, liveBlendController?.isActive == true,
              streamPolicyForRun == .auto, streamFloorEngaged else { return }
        let pinnedFPS = pinnedVideoMinFrameDuration.map { 1 / $0.seconds }
        guard let target = streamStartFPS ?? pinnedFPS else { return }
        setStreamRate(fps: target, on: device, reason: "camera system pressure nominal")
    }

    /// Writes a stream rate onto the device, clamped to the active format's
    /// range around the pinned rate — an out-of-range duration is an
    /// uncatchable NSException (see `frameDuration(forNominal:in:)`). Only
    /// ever slows the stream; the maximum moves out with the minimum so
    /// min ≤ max holds at both writes. sessionQueue-confined.
    private func setStreamRate(fps wanted: Double, on device: AVCaptureDevice, reason: String) {
        let currentMin = device.activeVideoMinFrameDuration
        let currentMax = device.activeVideoMaxFrameDuration
        guard currentMin.isValid, currentMin.seconds > 0, wanted > 0 else { return }
        let pinnedFPS = 1 / (pinnedVideoMinFrameDuration ?? currentMin).seconds
        let ranges = device.activeFormat.videoSupportedFrameRateRanges
        let range = ranges.first { pinnedFPS >= $0.minFrameRate - 0.01 && pinnedFPS <= $0.maxFrameRate + 0.01 }
            ?? ranges.min { abs($0.maxFrameRate - pinnedFPS) < abs($1.maxFrameRate - pinnedFPS) }
        guard let range else { return }
        let fps = min(pinnedFPS, max(range.minFrameRate, wanted))
        var duration = CMTimeMakeWithSeconds(1 / fps, preferredTimescale: 1_000_000)
        if CMTimeCompare(duration, range.maxFrameDuration) > 0 { duration = range.maxFrameDuration }
        if CMTimeCompare(duration, range.minFrameDuration) < 0 { duration = range.minFrameDuration }
        let achieved = 1 / duration.seconds
        guard abs(achieved - 1 / currentMin.seconds) > 0.01 else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            if pinnedVideoMinFrameDuration == nil { pinnedVideoMinFrameDuration = currentMin }
            if pinnedVideoMaxFrameDuration == nil { pinnedVideoMaxFrameDuration = currentMax }
            // Slowing: the maximum moves out first so min ≤ max holds.
            // Speeding back up: only the minimum moves — the maximum stays
            // where the ramp (or the earlier slow-down) put it.
            if CMTimeCompare(currentMax, duration) < 0 {
                device.activeVideoMaxFrameDuration = duration
            }
            device.activeVideoMinFrameDuration = duration
            streamFrameRate = achieved
            LLog(String(format: "liveblend: stream %.2f → %.2f fps (%@; format floor %.0f fps)",
                        1 / currentMin.seconds, achieved, reason, range.minFrameRate))
        } catch {
            LLog("liveblend: could not throttle the stream — \(error.localizedDescription)")
        }
    }
    #endif

    // MARK: - Thermal critical stop

    /// iPhones do not shoot at thermal critical. Every framing step in the
    /// 2026-09-02 corpus sweep (28 projects, ~17 k frames) was an iPhone 12 Pro
    /// in a window at critical — none at serious — and the shift is the lens
    /// stabiliser parking, which no API controls. A shoot that ends clean is
    /// recoverable; a sequence that reframed is not, so the run ends at the
    /// transition (and refuses to start there). iPads have no OIS and ride
    /// critical without incident; the Mac has no thermal state to read.
    static let stopsAtThermalCritical: Bool = {
        #if os(iOS)
        return LiveBlendController.deviceModelIdentifier().hasPrefix("iPhone")
        #else
        return false
        #endif
    }()

    /// Outputs discarded at a thermal stop. On every logged event the
    /// framing moved in the window that crossed into critical or the one
    /// before it, and the app's own thermal record moved one window later —
    /// so the last two outputs are the ones that cannot be trusted.
    static let tooHotTrailingWindows = 2

    private var runThermalObserver: NSObjectProtocol?
    #if os(iOS)
    private var runPressureObservation: NSKeyValueObservation?
    private var lastRunPressureLevel: AVCaptureDevice.SystemPressureState.Level?
    #endif
    /// One thermal stop per run, whichever observer sees it first.
    private var runEndedTooHot = false

    /// Arms the run's two heat observers: the device-wide thermal state
    /// (`ProcessInfo`) and the camera's own pressure state, which is
    /// camera-specific and carries its factors. Either reaching critical ends
    /// the run; the camera's serious level throttles the stream (Apple's
    /// prescribed mitigation). sessionQueue-confined.
    private func installRunThermalGuard() {
        removeRunThermalGuard()
        runEndedTooHot = false
        #if os(iOS)
        guard Self.stopsAtThermalCritical else { return }
        runThermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: nil
        ) { [weak self] _ in
            guard let self, ProcessInfo.processInfo.thermalState == .critical else { return }
            self.sessionQueue.async { self.endRunTooHot(trigger: "thermal state critical") }
        }
        guard let device = videoDevice else { return }
        lastRunPressureLevel = nil
        runPressureObservation = device.observe(\.systemPressureState, options: [.initial, .new]) { [weak self] device, _ in
            let state = device.systemPressureState
            guard let self else { return }
            self.sessionQueue.async { self.handleRunPressure(state) }
        }
        #endif
    }

    private func removeRunThermalGuard() {
        if let runThermalObserver {
            NotificationCenter.default.removeObserver(runThermalObserver)
        }
        runThermalObserver = nil
        #if os(iOS)
        runPressureObservation?.invalidate()
        runPressureObservation = nil
        #endif
    }

    #if os(iOS)
    /// sessionQueue-confined.
    private func handleRunPressure(_ state: AVCaptureDevice.SystemPressureState) {
        let name = Self.systemPressureName(state)
        if lastRunPressureLevel != state.level {
            let first = lastRunPressureLevel == nil
            lastRunPressureLevel = state.level
            LLog("capture: camera system pressure \(name)")
            if !first {
                let severity: String
                switch state.level {
                case .serious: severity = "warning"
                case .critical, .shutdown: severity = "problem"
                default: severity = "info"
                }
                liveBlendController?.noteExternalIssue(kind: "systemPressure", severity: severity, detail: name)
            }
        }
        switch state.level {
        case .nominal:
            liftPressureFloorFromStream()
        case .serious, .critical:
            // The camera's critical is Apple's throttling advice, not the
            // measured OIS trigger: every logged framing step sat on the
            // DEVICE-WIDE (`ProcessInfo`) transition into critical, and no
            // data ties the camera's own level to it. So this level only
            // throttles and is recorded — the stop stays on the trigger the
            // corpus proved, so a shoot is never ended on a proxy.
            applyPressureFloorToStream()
        case .shutdown:
            // "Capture must immediately stop" — the OS ends capture here
            // regardless; ending it ourselves keeps the log honest and drops
            // the tail the same way.
            endRunTooHot(trigger: "camera system pressure \(name)")
        default:
            break
        }
    }

    /// "serious(systemTemperature,cameraTemperature)" — level plus factors.
    static func systemPressureName(_ state: AVCaptureDevice.SystemPressureState) -> String {
        let level: String
        switch state.level {
        case .nominal: level = "nominal"
        case .fair: level = "fair"
        case .serious: level = "serious"
        case .critical: level = "critical"
        case .shutdown: level = "shutdown"
        default: level = state.level.rawValue
        }
        var factors: [String] = []
        if state.factors.contains(.systemTemperature) { factors.append("systemTemperature") }
        if state.factors.contains(.peakPower) { factors.append("peakPower") }
        if state.factors.contains(.depthModuleTemperature) { factors.append("depthModuleTemperature") }
        if state.factors.contains(.cameraTemperature) { factors.append("cameraTemperature") }
        return factors.isEmpty ? level : "\(level)(\(factors.joined(separator: ",")))"
    }
    #endif

    /// The camera's own pressure reading for the logs; nil off-iOS.
    private func systemPressureProvider() -> () -> String? {
        #if os(iOS)
        return { [weak self] in
            self?.videoDevice.map { Self.systemPressureName($0.systemPressureState) }
        }
        #else
        return { nil }
        #endif
    }

    /// sessionQueue-confined. Ends whichever run is under way with the
    /// trailing windows dropped — see `tooHotTrailingWindows`.
    private func endRunTooHot(trigger: String) {
        guard !runEndedTooHot else { return }
        runEndedTooHot = true
        let drop = Self.tooHotTrailingWindows
        LLog("capture: TOO HOT — \(trigger); ending the run, last \(drop) output(s) will be discarded")
        CaptureSessionLogger.shared.log("stop_requested", [
            "source": "thermal", "kind": "tooHot", "trigger": trigger,
        ])
        DispatchQueue.main.async {
            var snapshot = self.liveBlendDiagnostics
                ?? LiveBlendDiagnosticsSnapshot(requestedIntervalSeconds: 0, requestedFramesPerBlend: 0)
            snapshot.status = .tooHot
            self.liveBlendDiagnostics = snapshot
        }
        #if os(iOS)
        if let raw = liveBlendRawController, raw.isActive {
            raw.requestStop(discard: false, keepPartial: false, reason: "tooHot", dropTrailing: drop)
            return
        }
        #endif
        if let controller = liveBlendController, controller.isActive {
            liveBlendOutput?.setSampleBufferDelegate(nil, queue: nil)
            controller.requestStop(discard: false, keepPartial: false, reason: "tooHot", dropTrailing: drop)
            return
        }
        if intervalActive {
            finishIntervalOnQueue(dropTrailing: drop, reason: "tooHot")
        }
    }

    #if DEBUG
    /// Bench hook (remote `simulateTooHot`): the critical stop, on demand.
    func simulateTooHot() {
        sessionQueue.async { self.endRunTooHot(trigger: "simulated (remote, DEBUG build)") }
    }
    #endif

    /// A ramped run's sidecar belongs to the ramp, not the blend controller,
    /// so a thermal stop's trailing drop has to reach it from here — after
    /// `endHolyGrailIfActive` has closed the writer. sessionQueue-confined.
    private func trimRampSidecarAfterTooHotStop(_ result: LiveBlendCaptureResult?, ramped: Bool) {
        guard ramped, let result, result.droppedTrailingFrames > 0,
              let first = result.frameURLs.first else { return }
        try? FrameTimestamps.dropTrailingEntries(
            count: result.droppedTrailingFrames, in: first.deletingLastPathComponent())
    }

    #if !os(iOS)
    /// macOS has no ramp (see the Holy Grail section's note), so the shared
    /// live-blend start path's "is this a ramped run?" question has one
    /// answer here. Declared rather than `#if`-ed around every call site so
    /// the shared path stays a single piece of code.
    private var holyGrailRequestedForRun: Bool { false }
    #endif

    // MARK: - Scheduled stop (Watch "stop at…")

    /// Schedules a stop of whatever capture is running, measured over the
    /// whole run: at the `amount`-minute mark from the run's start, or at
    /// `amount` total frames (photos/blends in Interval; fps-derived time in
    /// Video) — "stop at 10 minutes" armed 8 minutes in stops 2 minutes
    /// later. A mark the run has already passed stops immediately; the Watch
    /// floors its dial, so only a race lands there. Replaces any earlier
    /// schedule.
    func scheduleStop(unit: ScheduledStopUnit, amount: Double) {
        DispatchQueue.main.async {
            guard amount > 0 else { return }
            guard self.isRecording || self.isIntervalRunning || self.isLiveBlendRunning else { return }
            self.scheduledStopWorkItem?.cancel()
            self.scheduledStopWorkItem = nil

            let runStart = self.captureRunStartedAt ?? Date()
            let stop: ScheduledStop
            switch unit {
            case .minutes:
                stop = ScheduledStop(
                    unit: .minutes,
                    deadline: runStart.addingTimeInterval(amount * 60),
                    targetCount: nil)
            case .frames:
                if self.isRecording {
                    let fps = Double(max(1, self.selectedFrameRate))
                    stop = ScheduledStop(
                        unit: .frames,
                        deadline: runStart.addingTimeInterval(amount / fps),
                        targetCount: nil)
                } else {
                    stop = ScheduledStop(unit: .frames, deadline: nil, targetCount: Int(amount))
                }
            }
            self.scheduledStop = stop
            if let deadline = stop.deadline {
                let workItem = DispatchWorkItem { [weak self] in self?.performScheduledStop() }
                self.scheduledStopWorkItem = workItem
                DispatchQueue.main.asyncAfter(
                    deadline: .now() + max(0, deadline.timeIntervalSinceNow),
                    execute: workItem)
            }
            // A count target the run has already met fires on the spot.
            self.checkScheduledStopCount()
            LLog("scheduled stop: \(unit.rawValue) \(amount) from run start")
        }
    }

    func cancelScheduledStop() {
        DispatchQueue.main.async {
            self.scheduledStopWorkItem?.cancel()
            self.scheduledStopWorkItem = nil
            if self.scheduledStop != nil {
                self.scheduledStop = nil
                LLog("scheduled stop cancelled")
            }
        }
    }

    /// Main-queue only (didSet of the published counters).
    private func checkScheduledStopCount() {
        guard let stop = scheduledStop, let target = stop.targetCount else { return }
        let current = isLiveBlendRunning ? liveBlendOutputCount : photoCount
        guard current >= target else { return }
        performScheduledStop()
    }

    /// Main-queue only.
    private func performScheduledStop() {
        guard scheduledStop != nil else { return }
        scheduledStopWorkItem?.cancel()
        scheduledStopWorkItem = nil
        scheduledStop = nil
        LLog("scheduled stop firing")
        if isRecording {
            stopRecording(source: .scheduled)
        } else if isIntervalRunning {
            stopInterval(source: .scheduled)
        } else if isLiveBlendRunning {
            // The user asked for an exact count/time; the window in progress
            // is beyond it, so it is dropped rather than kept as a partial.
            stopLiveBlend(keepPartial: false, source: .scheduled)
        }
    }

    // MARK: - Live Blend engine (Interval's blend/DNG pipeline)

    /// Starts a Live Blend run: every `interval` seconds, the depth's worth
    /// of frames — a fixed count, Safe mode's learned count, or everything
    /// unthrottled capture manages — is averaged into one output image. With
    /// `preferDNG` and a Bayer-RAW-capable source, frames come from RAW
    /// photo captures and the output is a blended DNG; otherwise the
    /// processed video stream is tapped and the output is JPEG. The run
    /// hands its outputs over through `onFinishLiveBlend` exactly like
    /// interval capture hands over `onFinishPhotos`.
    /// `autoInterval` means the EVERY dial is on Auto: `interval` is only the
    /// spacing the run *opens* at, and the ramp widens it as the light dies
    /// (see `HolyGrailAutoInterval`). It is meaningless without `holyGrail`.
    /// `ladder` puts the run in **Ladder MODE**: the opening rung decides the
    /// spacing and depth the run opens at (the EVERY and BLEND dials are not
    /// drawn under Ladder and are not consulted), the ramp is implied, and
    /// every window re-resolves the rung — see `advanceLadder(window:)`.
    /// `ladderRung` is the operator's rung where the ladder is stepped by
    /// hand (the Mac — `armLadderByHand`); the phone resolves the rung from
    /// the light and ignores it.
    func startLiveBlend(every interval: Double, depth: BlendDepth, preferDNG: Bool = false, options: LiveBlendCaptureOptions = LiveBlendCaptureOptions(), holyGrail: Bool = false, autoInterval: Bool = false, ladder: LightLadder? = nil, ladderRung: Int? = nil, captureModeName: String? = nil) {
        let shapeSearch = shapeSearchTokenForNextRun
        shapeSearchTokenForNextRun = nil
        sessionQueue.async {
            guard !self.movieOutput.isRecording, self.intervalTimer == nil, !self.isLiveBlendActive else { return }
            self.blendRunLabel = (captureModeName, shapeSearch)
            // A DNG Photo shot arrives here with the viewfinder's shape pass
            // still attached: detached inline like every other capture start,
            // so the blend stream is the only tap running while frames are
            // gathered. (The other two taps ride the view's own idle check
            // here, as they always have — there is no movie writer to race.)
            self.detachShapeTapNow()
            var interval = interval
            var depth = depth
            var holyGrail = holyGrail
            var autoInterval = autoInterval
            #if os(iOS)
            if let ladder {
                let rung = self.armLadder(ladder)
                interval = rung.intervalSeconds
                depth = .fixed(rung.blendFrames)
                holyGrail = true
                autoInterval = false
            } else {
                self.ladderRequestedForRun = nil
            }
            #else
            // No ramp on a Mac camera (see the region comment above
            // `holyGrailSettleSeconds`), so the ladder is stepped by hand:
            // the operator's rung sets the spacing and depth the run opens
            // at, `setLadderRung` moves them mid-run, and exposure stays the
            // camera's own — a plain live blend, paced by a table.
            if let ladder {
                let rung = self.armLadderByHand(ladder, rung: ladderRung ?? 0)
                interval = rung.intervalSeconds
                depth = .fixed(rung.blendFrames)
            } else {
                self.ladderRequestedForRun = nil
            }
            holyGrail = false
            autoInterval = false
            #endif
            if Self.stopsAtThermalCritical, ProcessInfo.processInfo.thermalState == .critical {
                LLog("capture: refused to start at thermal critical — the lens stabiliser parks there; let the device cool")
                CaptureSessionLogger.shared.log("capture_refused", [
                    "kind": holyGrail ? "holyGrailBlend" : "liveBlend", "reason": "tooHot",
                ])
                self.publishLiveBlendRefusal(interval: interval, depth: depth)
                return
            }
            let projectID = self.runIdentity.mint()
            CaptureSessionLogger.shared.log("capture_start", [
                "kind": holyGrail ? "holyGrailBlend" : "liveBlend",
                "intervalSeconds": interval,
                "autoInterval": autoInterval,
                "framesPerBlend": depth.fixedFrames ?? 0,
                "preferDNG": preferDNG,
                "ladder": ladder?.name ?? "",
                "projectID": projectID.uuidString,
            ])
            #if os(iOS)
            self.holyGrailRequestedForRun = holyGrail
            self.holyGrailAutoRequestedForRun = holyGrail && autoInterval
            #endif

            #if os(iOS)
            if preferDNG, self.deviceSupportsBayerRAW() {
                self.startLiveBlendDNG(every: interval, depth: depth, options: options)
                return
            }
            #endif
            if preferDNG {
                LLog("liveblend: DNG requested but unsupported on this source — standard output")
            }
            self.startLiveBlendStandard(
                every: interval,
                depth: depth,
                requestedOutputFormat: preferDNG ? "dng" : "standard")
        }
    }

    /// Safe mode's per-window frame target for the *actual* pipeline the run
    /// landed on: the current bucket's learned count, falling back to the
    /// most conservative learned count for this interval when conditions
    /// drift into an unlearned bucket mid-session, and to a 2-frame floor
    /// only if learning was reset mid-run (the UI gates Safe on a usable
    /// profile before start).
    private static func throttledFrameTarget(pipeline: String, interval: Double) -> () -> Int {
        {
            let store = BlendProfileStore.shared
            let bucket = ThermalBucket(thermalState: ProcessInfo.processInfo.thermalState)
            if let learned = store.safeFrameCount(pipeline: pipeline, bucket: bucket, intervalSeconds: interval) {
                return learned
            }
            let fallback = store.conservativeFrameCount(pipeline: pipeline, intervalSeconds: interval) ?? 2
            LLog("liveblend: no \(bucket.rawValue) profile for \(pipeline) @ \(interval)s — safe target \(fallback)")
            return fallback
        }
    }

    /// What the camera's own AE has settled on right now, read off the live
    /// device rather than off a captured frame.
    ///
    /// Two callers, one reading. Auto needs it because a window's depth has to
    /// be chosen *before* that window's first capture exists. The video-tap
    /// pipeline needs it because its frames come off the preview stream and
    /// carry no EXIF of their own — the device is the only place its exposure
    /// record can come from.
    ///
    /// On macOS this always returns nil: `lensAperture`, `exposureDuration` and
    /// `iso` are unavailable there — a Mac camera exposes no exposure readings
    /// at all — so Auto falls back to its middle band rather than pretending to
    /// have metered anything.
    private func sceneExposureProvider() -> () -> DNGAuthor.DNGExposure? {
        #if os(iOS)
        return { [weak self] in
            guard let device = self?.videoDevice else { return nil }
            let iso = Double(device.iso)
            let shutter = device.exposureDuration.seconds
            let aperture = Double(device.lensAperture)
            // A session still coming up reports zeros; that is an absence of a
            // reading, not a reading of zero.
            guard iso > 0, shutter > 0, aperture > 0 else { return nil }
            return DNGAuthor.DNGExposure(
                iso: iso, exposureDuration: shutter, aperture: aperture,
                capturedAt: Date())
        }
        #else
        return { nil }
        #endif
    }

    /// Logs thermal movement during a run. This used to RE-PROBE — ten
    /// serialized RAW captures fired into the same photo output the run was
    /// using, with no coordination with its in-flight brackets. The 2026-08-22
    /// investigation could not clear that probe of colliding with the 16 Pro's
    /// bracket refusal at its serious transition, and the probe's one product
    /// (a fresher fps) is now redundant: both resolve sites derive the live
    /// ceiling from the stored fps per window, and the processing-aware
    /// ceiling in the controller adapts to real slowdown continuously. So a
    /// thermal change is now just recorded, never acted on with captures.
    private func startCapabilityReprofiling(rawPixelFormat: OSType, interval: Double) {
        #if os(iOS)
        stopCapabilityReprofiling()
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            let state = ProcessInfo.processInfo.thermalState
            guard self.capabilityProfileHolder.isStale(for: state) else { return }
            LLog("capability: thermal state moved mid-run — profile kept, live ceilings adapt")
        }
        #endif
    }

    private func stopCapabilityReprofiling() {
        if let thermalObserver {
            NotificationCenter.default.removeObserver(thermalObserver)
        }
        thermalObserver = nil
    }

    #if os(iOS)
    /// One capability measurement, stored in the holder and handed on. The
    /// completion fires whatever the outcome — a probe that measures nothing
    /// leaves the holder empty, and Auto then runs on the EV table alone, which
    /// is what every other depth has always done.
    private func runCapabilityProbe(
        rawPixelFormat: OSType,
        interval: Double,
        completion: @escaping (DeviceCapabilityProfile?) -> Void
    ) {
        let profiler = DeviceCapabilityProfiler(
            photoOutput: photoOutput,
            captureExecutor: { [weak self] block in self?.sessionQueue.async(execute: block) })
        capabilityProfiler = profiler
        profiler.profile(rawPixelFormat: rawPixelFormat, intervalSeconds: interval) { [weak self] profile in
            guard let self else { return }
            if let profile {
                self.capabilityProfileHolder.set(profile)
            }
            completion(profile)
        }
    }
    #endif

    /// Routes a controller's unthrottled-window lessons into the profile
    /// store under the pipeline that produced them.
    private static func learningRecorder(pipeline: String, interval: Double) -> (ThermalBucket, BlendLearningSample) -> Void {
        { bucket, sample in
            BlendProfileStore.shared.record(
                sample, pipeline: pipeline, bucket: bucket, intervalSeconds: interval)
        }
    }

    /// sessionQueue-confined: the video-tap JPEG path.
    private func startLiveBlendStandard(every interval: Double, depth: BlendDepth, requestedOutputFormat: String) {
            #if os(iOS)
            // A ramped run shoots through the stop's own physical lens, the way
            // a DNG run and Photo's M already do: iOS 27 refuses a fully locked
            // custom exposure on every VIRTUAL device — and aborts the process
            // for it when the app is linked against its SDK (the iPhone 18 Pro,
            // 2026-09-21; `writeCustomExposure`). The same pin a video sequence
            // takes: framing preserved, the stop becomes a crop of that lens,
            // focus carried across the swap inside. It declines by itself, with
            // a line, when the lens cannot shoot the run's format — the run
            // then stays on the optics device and the seed's refusal is
            // reported, not fatal.
            //
            // Every blend run takes the pin now, ramped or not (Steven,
            // 2026-09-27: one lens per shoot, even in low light — and a size
            // only the stop's lens has must be shot on it). A plain blend used
            // to stay on the combined camera with its switching locked to
            // whichever lens was active at the press, which in dim light at a
            // telephoto stop can be the main camera cropped; that lock is now
            // only the fallback for a lens that declines (below, and
            // `lockConstituentSwitchingForRun`). Asked by the stills rules.
            let deviceBeforePin = self.videoDevice
            let blendResolution = self.stillsResolutionInEffect ?? self.selectedResolution
            self.pinLensForSequence(
                configurations: [(blendResolution, self.selectedFrameRate)], stills: true)
            if self.videoDevice !== deviceBeforePin {
                // Adding an input re-applies the session preset; the run's
                // pinned format (and the pin's zoom, via the re-assert) go
                // back on the lens that arrived.
                _ = self.applyCaptureFormat(resolution: blendResolution, fps: self.selectedFrameRate)
                self.rampRunHoldsLensPin = true
                LLog("optics: blend run on \(self.videoDevice?.localizedName ?? "?") — one lens for the whole shoot")
            }
            #endif
            // Focus as the user framed it, before this path's session
            // transaction. Adding an output can have the session re-negotiate
            // the active format, and a format write hands the lens back to
            // continuous auto — the same reset the lens pin causes in a video
            // take. Same device from here on, so the position carries exactly.
            let focusBeforeStart = self.captureFocusState()
            if self.liveBlendOutput == nil {
                let output = AVCaptureVideoDataOutput()
                output.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferMetalCompatibilityKey as String: true,
                ]
                output.alwaysDiscardsLateVideoFrames = true
                self.session.beginConfiguration()
                if self.session.canAddOutput(output) {
                    self.session.addOutput(output)
                    self.liveBlendOutput = output
                }
                self.session.commitConfiguration()
            }
            guard let output = self.liveBlendOutput else {
                LLog("liveblend: session refused the video data output")
                self.abandonCarriedFocusIfUnowned()
                self.publishLiveBlendStartFailure(interval: interval, depth: depth)
                return
            }
            // A ramped run commands exposures this path cannot deliver while
            // the frame rate is pinned. Only ramped runs get the ceiling
            // raised: a plain run has no command to honour, and its AE is
            // already doing the right thing inside the configured rate.
            if self.holyGrailRequestedForRun {
                self.relaxVideoFrameDurationForBlend(interval: interval)
            }
            // The thermal lever: stream at the rate the depth needs, not 30 fps.
            self.throttleBlendStreamForRun(interval: interval, depth: depth)
            // Everything that touches the device or the session on this path is
            // now behind us, so put focus back where the press found it.
            self.restoreFocusState(focusBeforeStart, reason: "live blend start")

            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("liveblend-\((self.runIdentity.current ?? self.runIdentity.mint()).uuidString)")
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                LLog("liveblend: could not create temp directory: \(error)")
                self.abandonCarriedFocusIfUnowned()
                self.publishLiveBlendStartFailure(interval: interval, depth: depth)
                return
            }

            let dimensions = self.videoDevice.map {
                CMVideoFormatDescriptionGetDimensions($0.activeFormat.formatDescription)
            }
            self.runStillsHEIC = self.resolveRunStillsHEIC()
            let configuration = LiveBlendController.Configuration(
                intervalSeconds: interval,
                blendDepth: depth,
                outputDirectory: directory,
                logURL: Self.liveBlendLogURL(),
                cameraName: self.videoDevice?.localizedName ?? "unknown camera",
                captureWidth: Int(dimensions?.width ?? 0),
                captureHeight: Int(dimensions?.height ?? 0),
                configuredFrameRate: self.selectedFrameRate,
                streamFrameRate: self.streamFrameRate,
                systemPressure: self.systemPressureProvider(),
                requestedOutputFormat: requestedOutputFormat,
                throttledFrameTarget: Self.throttledFrameTarget(pipeline: "standard", interval: interval),
                capabilityProfile: { [weak self] in self?.capabilityProfileHolder.profile },
                sceneExposure: sceneExposureProvider(),
                // Only a ramped run has a commanded exposure to diverge from.
                rampExposure: self.holyGrailRequestedForRun
                    ? { [weak self] in self?.holyGrailAppliedExposure.target ?? nil }
                    : nil,
                rampState: self.holyGrailRequestedForRun
                    ? { [weak self] in self?.holyGrailRecord.state ?? nil }
                    : nil,
                sessionID: (self.runIdentity.current ?? UUID()).uuidString,
                deviceModel: LiveBlendController.deviceModelIdentifier(),
                gpsMetadata: { [weak self] in
                    guard let self, self.gpsTaggingEnabled,
                          let location = LocationService.shared.latestLocation else { return nil }
                    return location.exifGPSDictionary()
                },
                // A live-blend run is a stills run (Interval or Photo), so it
                // reads the stills scope — Video's Log choice says nothing
                // about whether these JPEGs want the flat grade.
                captureFlat: FlatCapture.isEnabled(.stills),
                // Each window's picture in the run's processed format.
                stillsFormat: self.runStillsHEIC ? .heic : .jpeg,
                // Holy Grail owns the sidecar on ramped runs — the ramp
                // appends richer entries (scene EV) per window.
                writesFrameTimestamps: !self.holyGrailRequestedForRun,
                conditions: self.captureConditions(
                    format: self.processedStillsFormatName(),
                    shapeSearch: self.blendRunLabel.shapeSearch),
                captureModeName: self.blendRunLabel.captureModeName)
            LLog("liveblend: \(configuration.captureModeName ?? "interval") — \(configuration.conditions?.summary ?? "")")

            let controller: LiveBlendController
            do {
                controller = try LiveBlendController(configuration: configuration)
            } catch {
                LLog("liveblend: controller init failed: \(error)")
                self.abandonCarriedFocusIfUnowned()
                self.publishLiveBlendStartFailure(interval: interval, depth: depth)
                return
            }
            controller.onLearningSample = Self.learningRecorder(pipeline: "standard", interval: interval)
            #if os(iOS)
            // Holy Grail: one exposure per blend window, chosen by the ramp.
            if self.holyGrailRequestedForRun {
                controller.onWindowOpened = { [weak self] index, scene in
                    guard let self else { return }
                    self.sessionQueue.async {
                        self.rampHolyGrailBlendWindow(index: index, scene: scene)
                    }
                }
            }
            #endif
            controller.onDiagnostics = { [weak self] snapshot in
                guard let self else { return }
                self.publishLiveExposure()
                if self.liveBlendDiagnostics != snapshot { self.liveBlendDiagnostics = snapshot }
                if self.liveBlendOutputCount != snapshot.outputCount {
                    self.liveBlendOutputCount = snapshot.outputCount
                }
                self.noteBankedOutput(snapshot.lastOutputURL)
            }
            controller.onFinished = { [weak self] result in
                guard let self else { return }
                self.isLiveBlendRunning = false
                self.sessionQueue.async {
                    self.liveBlendOutput?.setSampleBufferDelegate(nil, queue: nil)
                    self.removeRunThermalGuard()
                    #if os(iOS)
                    let ramped = self.holyGrailRequestedForRun
                    self.endHolyGrailIfActive()
                    self.trimRampSidecarAfterTooHotStop(result, ramped: ramped)
                    self.restoreConstituentSwitchingAfterRun()
                    // On the lens the run relaxed it on — before that lens
                    // leaves the session.
                    self.restoreVideoFrameDuration()
                    if self.rampRunHoldsLensPin {
                        self.rampRunHoldsLensPin = false
                        // Optics device back, resting format re-pinned on it
                        // (the video path's release); the stop list does not
                        // change, the published format is re-read.
                        self.releaseSequenceLensPin()
                        self.publishFormat()
                    }
                    #endif
                    self.releaseRunFocusLock()
                }
                if let result {
                    self.onFinishLiveBlend?(result)
                }
            }

            self.liveBlendController = controller
            #if os(macOS)
            // The hand-stepped ladder's rail and toast — published only once
            // the run really has a controller to step.
            self.publishLadderState()
            #endif
            #if os(iOS)
            // Lock the stream orientation for the whole run, the same way the
            // interval tick orients each photo. Buffers must keep one size and
            // orientation per run; rotating the device mid-run keeps the
            // locked framing rather than resizing frames under the blender.
            CaptureRotation.apply(
                CaptureRotation.angle(for: self.captureOrientation()),
                to: output.connection(with: .video))
            #endif
            // A blend run is a timelapse like any other: focus stops at the
            // shutter press and stays stopped. A ramped run swapped lenses
            // above and gets the settle grace; a plain one has nothing to
            // settle first.
            #if os(iOS)
            self.lockFocusForRun(deviceChanged: self.videoDevice !== deviceBeforePin)
            #else
            self.lockFocusForRun(deviceChanged: false)
            #endif
            #if os(iOS)
            // And the lens itself stops too: no silent constituent hand-offs
            // while frames are being averaged. (The DNG path already runs on
            // a pinned physical device, and so does a ramped run now; a plain
            // blend stays on the virtual one, pinned here.)
            self.lockConstituentSwitchingForRun()
            // Heat: the run ends at critical and the stream drops at serious.
            self.installRunThermalGuard()
            // The ramp arms HERE, after the pin — not up with its callback.
            //
            // Arming before it meant every JPEG Dynamic run on the 2026-08-26
            // bench reported a ramp and drove nothing: the device refused the
            // custom exposure, the seed write returned silently,
            // `holyGrailAppliedExposure` stayed nil, and with no commanded
            // target the controller's divergence guard had nothing to compare —
            // so the engine and the sensor finished 4.3 stops apart with the
            // logs clean. The refusal correlates with the virtual back camera
            // still having constituent switching unlocked, which is why the
            // arm moved here; that mechanism is a hypothesis, not a measurement
            // (docs/holygrail-ramp-actuation.md), so it is deliberately not the
            // only defence — `retryHolyGrailSeedIfNeeded` re-attempts once, and
            // a nil commanded target is now itself a reported fault.
            if self.holyGrailRequestedForRun {
                self.beginHolyGrailForBlendRun(
                    interval: interval, directory: directory,
                    autoInterval: self.holyGrailAutoRequestedForRun,
                    rawPipeline: false)
            }
            #endif
            output.setSampleBufferDelegate(controller, queue: controller.videoQueue)
            self.afterHolyGrailSeedSettles { [weak self] in
                guard let self, self.liveBlendController === controller else { return }
                controller.start()
            }
            DispatchQueue.main.async {
                self.captureRunStartedAt = Date()
                self.isLiveBlendRunning = true
                self.liveBlendOutputCount = 0
                self.liveBlendDiagnostics = LiveBlendDiagnosticsSnapshot(
                    requestedIntervalSeconds: interval,
                    requestedFramesPerBlend: configuration.initialDisplayFrames)
            }
    }

    #if os(iOS)
    /// The pinned preset to restore once a DNG run ends. sessionQueue-confined.
    private var dngRunPreviousPreset: AVCaptureSession.Preset?
    /// Fast-capture output state to restore after a DNG run (zero shutter
    /// lag, responsive capture, fast prioritization). sessionQueue-confined.
    private var dngRunPreviousFastCapture: (zsl: Bool, responsive: Bool, fast: Bool)?

    /// sessionQueue-confined DNG variant of `startLiveBlend`: switches the
    /// session to a RAW-capable photo configuration for the run (restored on
    /// finish), then RAW photo captures feed a linear-space average — one
    /// blended DNG per interval.
    private func startLiveBlendDNG(every interval: Double, depth: BlendDepth, options: LiveBlendCaptureOptions) {
        let deviceBeforeSwap = videoDevice
        // Focus as the user framed it, ahead of both reconfigurations below.
        // Carried across the swap first — while the virtual device can still
        // say which constituent it was using — and again across the preset
        // switch, which is a format change and resets focus on its own.
        var focusBeforeStart = captureFocusState()
        // DNG frames come from a physical camera. The armed framing preview
        // normally swapped the input already, but the arm is async — if the
        // run starts from the standard world, move to the nearest optical
        // stop's constituent now.
        if let device = videoDevice, device.isVirtualDevice,
           let target = nearestOpticalStop(to: currentStop),
           let physical = physicalDevice(for: target),
           let input = try? AVCaptureDeviceInput(device: physical) {
            session.beginConfiguration()
            if let videoInput { session.removeInput(videoInput) }
            if session.canAddInput(input) {
                session.addInput(input)
                videoInput = input
                videoDevice = physical
            }
            session.commitConfiguration()
            currentStop = target
            restoreFocusState(focusBeforeStart, reason: "dng lens swap")
            // Re-snapshot on the device the run will actually shoot through, so
            // the preset carry below is a same-device one whatever the swap did.
            focusBeforeStart = captureFocusState()
        }
        let previousPreset = session.sessionPreset
        session.beginConfiguration()
        session.sessionPreset = .photo
        session.commitConfiguration()
        restoreFocusState(focusBeforeStart, reason: "dng photo preset")
        guard let rawFormat = availableBayerRawFormats().first else {
            session.beginConfiguration()
            session.sessionPreset = previousPreset
            session.commitConfiguration()
            applyCaptureFormat(resolution: selectedResolution, fps: selectedFrameRate)
            // That format write is one more reset to undo before the standard
            // path takes its own snapshot of what focus is doing.
            restoreFocusState(focusBeforeStart, reason: "dng fallback")
            LLog("liveblend-dng: photo configuration offers no Bayer RAW — standard output")
            startLiveBlendStandard(every: interval, depth: depth, requestedOutputFormat: "dng")
            return
        }
        dngRunPreviousPreset = previousPreset
        // The preview now shows the 4:3 photo feed; keep the published
        // letterbox dimensions honest even when the run started without the
        // armed framing preview.
        publishFormat()
        if let dimensions = videoDevice?.activeFormat.supportedMaxPhotoDimensions.last {
            photoOutput.maxPhotoDimensions = dimensions
        }

        // Fast-capture experiment: the responsive pipeline (zero shutter
        // lag + overlapped capture/processing) is what the system camera
        // uses for rapid shot-to-shot. Enable order matters (ZSL before
        // responsive before fast prioritization); the restore runs it in
        // reverse. Skipped when brackets are requested — the two rapid-fire
        // mechanisms aren't combined.
        var responsiveApplied = false
        // One more session transaction, and it rebuilds the photo connection —
        // carried across like the two before it.
        let focusBeforeFastCapture = captureFocusState()
        if #available(iOS 17.0, *), options.responsiveCapture, !options.bracketedRAW {
            dngRunPreviousFastCapture = (
                zsl: photoOutput.isZeroShutterLagEnabled,
                responsive: photoOutput.isResponsiveCaptureEnabled,
                fast: photoOutput.isFastCapturePrioritizationEnabled)
            session.beginConfiguration()
            if photoOutput.isZeroShutterLagSupported {
                photoOutput.isZeroShutterLagEnabled = true
            }
            if photoOutput.isResponsiveCaptureSupported {
                photoOutput.isResponsiveCaptureEnabled = true
                responsiveApplied = true
            }
            if photoOutput.isFastCapturePrioritizationSupported {
                photoOutput.isFastCapturePrioritizationEnabled = true
            }
            session.commitConfiguration()
        }
        restoreFocusState(focusBeforeFastCapture, reason: "dng fast capture")
        let bracketMax = Int(photoOutput.maxBracketedCapturePhotoCount)
        LLog("liveblend-dng: capture options responsive=\(responsiveApplied) burst=\(options.burstScheduling) bracketed=\(options.bracketedRAW) bracketMax=\(bracketMax)")
        // Lock the RAW orientation for the run, after both configuration
        // passes above — the .photo preset switch and fast-capture setup can
        // rebuild the photo connection. Apple stamps TIFF tag 274 from this
        // value into every pass-through DNG, and CIRAWFilter bakes it into
        // the decoded working image for authored blends.
        CaptureRotation.apply(
            CaptureRotation.angle(for: captureOrientation()),
            to: photoOutput.connection(with: .video))
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("liveblend-dng-\((self.runIdentity.current ?? self.runIdentity.mint()).uuidString)")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            LLog("liveblend-dng: could not create temp directory: \(error)")
            abandonCarriedFocusIfUnowned()
            publishLiveBlendStartFailure(interval: interval, depth: depth)
            return
        }
        let dimensions = videoDevice.map {
            CMVideoFormatDescriptionGetDimensions($0.activeFormat.formatDescription)
        }
        let configuration = LiveBlendRawController.Configuration(
            intervalSeconds: interval,
            blendDepth: depth,
            outputDirectory: directory,
            logURL: Self.liveBlendLogURL(),
            cameraName: videoDevice?.localizedName ?? "unknown camera",
            captureWidth: Int(dimensions?.width ?? 0),
            captureHeight: Int(dimensions?.height ?? 0),
            configuredFrameRate: selectedFrameRate,
            rawPixelFormat: rawFormat,
            burstScheduling: options.burstScheduling,
            bracketedRAW: options.bracketedRAW,
            responsiveCapture: responsiveApplied,
            maxBracketFrames: bracketMax,
            throttledFrameTarget: Self.throttledFrameTarget(pipeline: "dng", interval: interval),
            capabilityProfile: { [weak self] in self?.capabilityProfileHolder.profile },
            sceneExposure: sceneExposureProvider(),
            blendStrategy: BlendStrategyID.selected,
            // Only a ramped run supplies a target: plain runs keep AE-driven
            // brackets, and the guard/manual-bracket machinery stays inert.
            rampExposure: holyGrailRequestedForRun
                ? { [weak self] in self?.rampExposureForBracket() }
                : nil,
            rampState: holyGrailRequestedForRun
                ? { [weak self] in self?.holyGrailRecord.state ?? nil }
                : nil,
            sessionID: (self.runIdentity.current ?? UUID()).uuidString,
            deviceModel: LiveBlendController.deviceModelIdentifier(),
            gpsProvider: { [weak self] in
                guard let self, self.gpsTaggingEnabled,
                      let location = LocationService.shared.latestLocation else { return nil }
                return (location.coordinate.latitude, location.coordinate.longitude,
                        location.altitude, location.timestamp)
            },
            // Holy Grail owns the sidecar on ramped runs — the ramp appends
            // richer entries (scene EV) per window.
            writesFrameTimestamps: !holyGrailRequestedForRun,
            systemPressure: systemPressureProvider(),
            conditions: captureConditions(format: "dng", shapeSearch: blendRunLabel.shapeSearch),
            captureModeName: blendRunLabel.captureModeName)
        LLog("liveblend-dng: \(configuration.captureModeName ?? "interval") — \(configuration.conditions?.summary ?? "")")
        let controller = LiveBlendRawController(
            configuration: configuration,
            photoOutput: photoOutput,
            captureExecutor: { [weak self] block in self?.sessionQueue.async(execute: block) })
        controller.onLearningSample = Self.learningRecorder(pipeline: "dng", interval: interval)
        if holyGrailRequestedForRun {
            controller.onWindowOpened = { [weak self] index, scene in
                guard let self else { return }
                self.sessionQueue.async {
                    self.rampHolyGrailBlendWindow(index: index, scene: scene)
                }
            }
            beginHolyGrailForBlendRun(
                interval: interval, directory: directory,
                autoInterval: holyGrailAutoRequestedForRun,
                rawPipeline: true)
            // Every frame of this run is Bayer RAW by construction.
            holyGrailRawPixelFormat = rawFormat
            publishHolyGrailState()
        }
        controller.onDiagnostics = { [weak self] snapshot in
            guard let self else { return }
            self.publishLiveExposure()
            if self.liveBlendDiagnostics != snapshot { self.liveBlendDiagnostics = snapshot }
            if self.liveBlendOutputCount != snapshot.outputCount {
                self.liveBlendOutputCount = snapshot.outputCount
            }
            self.noteBankedOutput(snapshot.lastOutputURL)
        }
        controller.onFinished = { [weak self] result in
            guard let self else { return }
            self.isLiveBlendRunning = false
            self.sessionQueue.async {
                self.stopCapabilityReprofiling()
                self.removeRunThermalGuard()
                self.capabilityProfiler = nil
                self.capabilityProfileHolder.set(nil)
                let ramped = self.holyGrailRequestedForRun
                self.endHolyGrailIfActive()
                self.trimRampSidecarAfterTooHotStop(result, ramped: ramped)
                self.restoreAfterDNGRun()
                self.restoreVideoFrameDuration()
                self.releaseRunFocusLock()
            }
            if let result {
                self.onFinishLiveBlend?(result)
            }
        }
        liveBlendRawController = controller
        // Last thing before the first RAW frame is asked for, and after both
        // the constituent swap above and the photo-preset switch — either would
        // have handed focus back to auto under the pin.
        lockFocusForRun(deviceChanged: videoDevice !== deviceBeforeSwap)
        installRunThermalGuard()
        if depth == .auto {
            // Auto is the one depth whose first window needs a number before it
            // opens, so the capability probe runs ahead of the shoot rather than
            // alongside it. It is bounded (ten frames, hard timeout), it only
            // costs Auto runs, and the alternative — starting blind and
            // correcting from window two — bakes a wrong depth into the first
            // frame of every shoot.
            let started = ProcessInfo.processInfo.systemUptime
            runCapabilityProbe(rawPixelFormat: rawFormat, interval: interval) { [weak self] _ in
                guard let self else { return }
                self.sessionQueue.async {
                    guard self.liveBlendRawController === controller else { return }
                    LLog(String(format: "liveblend-dng: auto profiling took %.2fs",
                                ProcessInfo.processInfo.systemUptime - started))
                    self.startCapabilityReprofiling(rawPixelFormat: rawFormat, interval: interval)
                    // The probe shot ten frames after the seed was written, so
                    // it has long outlasted any settle — drop the hold, but
                    // still go through the helper so a refused seed gets its
                    // retry and the delay cannot be inherited by the next run.
                    self.holyGrailSeedSettleSeconds = 0
                    self.afterHolyGrailSeedSettles { [weak self] in
                        guard let self, self.liveBlendRawController === controller else { return }
                        controller.start()
                    }
                }
            }
        } else {
            afterHolyGrailSeedSettles { [weak self] in
                guard let self, self.liveBlendRawController === controller else { return }
                controller.start()
            }
        }
        DispatchQueue.main.async {
            self.captureRunStartedAt = Date()
            self.isLiveBlendRunning = true
            self.liveBlendOutputCount = 0
            var snapshot = LiveBlendDiagnosticsSnapshot(
                requestedIntervalSeconds: interval,
                requestedFramesPerBlend: configuration.initialDisplayFrames)
            snapshot.outputFormatLabel = "DNG"
            self.liveBlendDiagnostics = snapshot
        }
    }

    /// sessionQueue-confined: undo the photo-configuration switch after a
    /// DNG run so preview and the other modes get their pinned format back.
    private func restoreAfterDNGRun() {
        guard let previousPreset = dngRunPreviousPreset else { return }
        dngRunPreviousPreset = nil
        if #available(iOS 17.0, *), let previous = dngRunPreviousFastCapture {
            dngRunPreviousFastCapture = nil
            session.beginConfiguration()
            // Reverse of the enable order: fast prioritization depends on
            // responsive capture, which depends on zero shutter lag.
            if photoOutput.isFastCapturePrioritizationSupported {
                photoOutput.isFastCapturePrioritizationEnabled = previous.fast
            }
            if photoOutput.isResponsiveCaptureSupported {
                photoOutput.isResponsiveCaptureEnabled = previous.responsive
            }
            if photoOutput.isZeroShutterLagSupported {
                photoOutput.isZeroShutterLagEnabled = previous.zsl
            }
            session.commitConfiguration()
        }
        session.beginConfiguration()
        session.sessionPreset = previousPreset
        session.commitConfiguration()
        // While the photo-aspect preview is armed the run started from (and
        // returns to) the photo configuration — re-pinning the video format
        // (or restoring the optics input) would snap the viewfinder back to
        // 16:9 after every DNG shoot.
        if photoAspectPreviousPreset == nil {
            restoreStandardCaptureFormat()
            deriveStops()
        }
        publishFormat()
    }
    #endif

    /// Graceful stop: the partial window is kept when it has frames (unless
    /// `keepPartial` is false — a scheduled "stop at N" wants exactly N),
    /// then the finish handler fires with everything completed so far.
    func stopLiveBlend(keepPartial: Bool = true, source: CaptureSessionLogger.StopSource = .phone) {
        CaptureSessionLogger.shared.log("stop_requested", [
            "source": source.rawValue, "kind": "liveBlend", "keepPartial": keepPartial,
        ])
        cancelScheduledStop()
        sessionQueue.async {
            #if os(iOS)
            if let rawController = self.liveBlendRawController, rawController.isActive {
                rawController.requestStop(discard: false, keepPartial: keepPartial)
                return
            }
            #endif
            guard let controller = self.liveBlendController, controller.isActive else { return }
            self.liveBlendOutput?.setSampleBufferDelegate(nil, queue: nil)
            controller.requestStop(discard: false, keepPartial: keepPartial)
        }
    }

    /// Too hot to start: the readout (and any remote reading it) says so.
    private func publishLiveBlendRefusal(interval: Double, depth: BlendDepth) {
        DispatchQueue.main.async {
            var snapshot = LiveBlendDiagnosticsSnapshot(
                requestedIntervalSeconds: interval,
                requestedFramesPerBlend: depth.fixedFrames ?? 0)
            snapshot.status = .tooHot
            self.liveBlendDiagnostics = snapshot
        }
    }

    private func publishLiveBlendStartFailure(interval: Double, depth: BlendDepth) {
        DispatchQueue.main.async {
            var snapshot = LiveBlendDiagnosticsSnapshot(
                requestedIntervalSeconds: interval,
                requestedFramesPerBlend: depth.fixedFrames ?? 0)
            snapshot.status = .captureFailed
            self.liveBlendDiagnostics = snapshot
        }
    }

    /// One log file per run in Application Support/LetsLapse/Logs — outside
    /// the project so experiment data survives discarded captures.
    private static func liveBlendLogURL() -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let logsDirectory = StorageRoot.logsURL
        try? FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)
        return logsDirectory.appendingPathComponent("liveblend-\(formatter.string(from: Date())).json")
    }
}

#if os(iOS)
/// The foreground scene's interface orientation — which way the chrome is
/// drawn, rotation lock included; portrait only when no scene is in front at
/// all. The shutter cluster pins itself to the home-indicator edge with it,
/// and the level draws its reference by it until a rotation coordinator is
/// answering. Layout only: nothing that turns a camera connection reads this
/// any more — that is `CaptureRotation` (#44).
///
/// An *inactive* foreground scene counts: it is still drawn in its own
/// orientation. The scene is inactive while the app launches (the capture
/// screen can open itself before activation), under Control Center or a
/// notification pulled over it, and behind a system alert; answering
/// portrait there put a landscape launch's orientation state, its shutter
/// cluster's edge and the level a quarter turn wrong until something else
/// happened to ask again.
func currentInterfaceOrientation() -> UIInterfaceOrientation {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let scene = scenes.first { $0.activationState == .foregroundActive }
        ?? scenes.first { $0.activationState == .foregroundInactive }
    return scene?.interfaceOrientation ?? .portrait
}
#endif

extension CameraController: AVCaptureFileOutputRecordingDelegate {
    /// Video "Capture Flat" when Apple Log did NOT engage: grade the recorded
    /// movie on save instead. Asked of the device's actual colour space, not
    /// of capability — the old gate (`!supportsAppleLog`, device-wide) assumed
    /// a Log-capable phone always flattens at the sensor, but Log is a
    /// per-format fact: on a format without it the capture stayed sRGB *and*
    /// this stayed false, so Capture Flat silently did nothing at all
    /// (verified against a 2026-08-14 shoot: bt709 tags, unlifted blacks).
    private var shouldSoftwareFlattenVideo: Bool {
        guard FlatCapture.isEnabled(.video) else { return false }
        return !(videoDevice.map(activeColorSpaceIsAppleLog) ?? false)
    }

    /// The writer's first frame just landed — the honest start of this file,
    /// where `startNextSegment`'s wall stamp runs ~0.27s early (writer
    /// spin-up). Stamped before the queue hop; the callback is the event.
    func fileOutput(
        _ output: AVCaptureFileOutput,
        didStartRecordingTo fileURL: URL,
        from connections: [AVCaptureConnection]
    ) {
        let stampedAt = Date()
        sessionQueue.async {
            guard fileURL == self.activeSegmentURL else { return }
            // First segment of the run: stamp what the run is actually
            // shooting — Capture Flat as requested, Apple Log as engaged
            // (read off the device, after the lens pin and format work are
            // done deciding). Deliberately not at sequence creation, which
            // runs before both.
            if self.activeSequence != nil, self.activeSequence?.appleLog == nil,
               let device = self.videoDevice {
                self.activeSequence?.captureFlat = FlatCapture.isEnabled(.video)
                self.activeSequence?.appleLog = self.activeColorSpaceIsAppleLog(device)
            }
            self.activeSegmentRecordedStartAt = stampedAt
            if let startedAt = self.activeSegmentStartedAt {
                LLog(String(
                    format: "segment writer rolling %.3fs after startRecording",
                    stampedAt.timeIntervalSince(startedAt)))
            }
            // The new segment is demonstrably delivering frames — the switch
            // hold has done its job once this segment is a base-rate one.
            self.scheduleSwitchExposureHoldRelease()
        }
    }

    func fileOutput(
        _ output: AVCaptureFileOutput,
        didFinishRecordingTo outputFileURL: URL,
        from connections: [AVCaptureConnection],
        error: Error?
    ) {
        // A recording that dies uninvited surfaces ONLY here — without this
        // line the failure is silent (the 2026-08-11 instant-death hunt had
        // to be diagnosed from file sizes). Note: a successful stop also
        // passes an error on some paths (e.g. "recording stopped" markers),
        // so log, don't react.
        if let error {
            LLog("didFinishRecording \(outputFileURL.lastPathComponent) error: \(error)")
        }
        sessionQueue.async {
            let fileExists = FileManager.default.fileExists(atPath: outputFileURL.path)
            if fileExists {
                // Flatten in place before hand-off so downstream (segment list,
                // onFinishVideo) sees the graded file at the same URL.
                if self.shouldSoftwareFlattenVideo, !self.isDiscardingSequence {
                    _ = VideoFlatten.flattenInPlace(outputFileURL)
                }
                // Geotag the segment last: the flatten above re-encodes the
                // file and wouldn't carry the location atom through. Written
                // into the movie's own header because a `.gpx` sidecar doesn't
                // follow the clip into its project folder — and because the
                // movie's own metadata is where Photos looks for a clip's place.
                if self.gpsTaggingEnabled, !self.isDiscardingSequence,
                   let location = LocationService.shared.recordingLocation {
                    MovieLocation.inject(location, into: outputFileURL)
                }
                self.finishSegment(outputFileURL: outputFileURL)
            }

            if self.isDiscardingSequence {
                self.resetLiveCaptureState()
                DispatchQueue.main.async {
                    self.isRecording = false
                    self.recordingStartedAt = nil
                }
                return
            }

            // The user's Stop wins over a switch still in flight: with both
            // flags set, honouring pendingRampFrameRate first would spawn a
            // segment nobody can stop. (Reachable when Stop lands inside the
            // toggle→finalize window; the exposure-latch wait widens it.)
            if self.isFinishingSequence {
                self.completeLiveCapture()
                return
            }

            if let nextFrameRate = self.pendingRampFrameRate {
                let nextResolution = self.pendingRampResolution ?? self.selectedResolution
                self.pendingRampFrameRate = nil
                self.pendingRampResolution = nil
                self.startNextSegment(resolution: nextResolution, frameRate: nextFrameRate)
                return
            }

            DispatchQueue.main.async {
                self.isRecording = false
                self.recordingStartedAt = nil
                if fileExists {
                    self.onFinishVideo?(outputFileURL)
                }
            }
        }
    }
}

extension CameraController {
    /// Writes a captured still to disk. When GPS tagging is on and a fix is
    /// available, the JPEG or HEIC is copied through ImageIO with a GPS
    /// dictionary added (pixels untouched — the original encoded image is
    /// preserved). Any failure falls back to writing the raw data unmodified.
    fileprivate func writeCapturedPhoto(_ data: Data, to url: URL) -> Bool {
        #if os(iOS)
        // A guided frame also says which way the camera faced and how far the
        // fix can be trusted (#131). Every other shoot's EXIF is as it was.
        let guided = guideRunActive
        #else
        let guided = false
        #endif
        let gpsDictionary: Any? = (gpsTaggingEnabled
            ? LocationService.shared.latestLocation?.exifGPSDictionary(
                heading: guided ? LocationService.shared.latestHeading : nil,
                withAccuracy: guided)
            : nil)
        // "Capture Flat": bake a low-contrast, desaturated grade into the JPEG
        // at save time (GPS carried along). On failure, fall through to writing
        // the original encoded bytes unmodified.
        // Written in the file's own format: until 2026-09-27 the flat
        // re-encode was always JPEG, which put JPEG bytes in a Scanner
        // sibling named `.heic`.
        if FlatCapture.isEnabled(.stills),
           FlatCapture.write(jpegData: data, to: url, gps: gpsDictionary,
                             as: url.pathExtension.lowercased() == "heic" ? .heic : .jpeg) {
            return true
        }
        guard let gpsDictionary else {
            return (try? data.write(to: url)) != nil
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let uti = CGImageSourceGetType(source),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, uti, 1, nil) else {
            return (try? data.write(to: url)) != nil
        }
        let properties: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: gpsDictionary
        ]
        CGImageDestinationAddImageFromSource(destination, source, 0, properties as CFDictionary)
        if CGImageDestinationFinalize(destination) {
            return true
        }
        return (try? data.write(to: url)) != nil
    }
}

extension CameraController: AVCapturePhotoCaptureDelegate {
    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        // Everything below is sessionQueue-confined state (including the Holy
        // Grail flags), and these callbacks arrive on AVFoundation's own
        // queue — so hop first and decide there.
        sessionQueue.async {
            guard error == nil else { return }
            #if os(iOS)
            // A Scanner run writes RAW and its processed sibling under a pose
            // index assigned at request time, so it takes its own path rather
            // than this one's "next slot in photoURLs" naming.
            if self.isScannerActive {
                self.handleScannerPhoto(photo)
                return
            }
            #endif
            guard let data = photo.fileDataRepresentation() else { return }
            // The camera's half of fire → recorded ends here; what follows —
            // the write, the finish, registration — is the app's.
            LLPerf.event("photo delivered", "\(data.count) bytes")
            LLog("capture: still delivered — \(data.count) bytes")
            guard let directory = self.photoDirectory else { return }
            let url = directory.appendingPathComponent(
                String(format: "frame-%05d.%@", self.photoURLs.count, self.runStillsHEIC ? "heic" : "jpg"))
            if self.writeCapturedPhoto(data, to: url) {
                self.photoURLs.append(url)
                self.checkDeliveredStill(photo, data: data)
                // One sidecar line per still that exists. macOS AVFoundation
                // has no exposure introspection — the stamp still carries the
                // clock, which is what the axis is built from.
                #if os(iOS)
                let shutter = self.videoDevice?.exposureDuration.seconds ?? 0
                let iso = Double(self.videoDevice?.iso ?? 0)
                #else
                let shutter = 0.0
                let iso = 0.0
                #endif
                self.intervalWriter?.append(FrameTimestamps.Entry(
                    frame: self.photoURLs.count - 1,
                    captureTime: Date(),
                    shutter: shutter,
                    iso: iso))
                // The session document's line: the camera's own EXIF for
                // this still (what the file carries — or carried, before
                // the flat grade re-encoded it).
                #if os(iOS)
                let stillMetadata = photo.metadata   // AVCapturePhoto.metadata is iOS-only
                #else
                let stillMetadata: [String: Any] = [:]
                #endif
                self.plainRunLog?.entries.append(CaptureExposureLog.Entry(
                    frameIndex: self.photoURLs.count - 1,
                    exposure: DNGAuthor.DNGExposure(photoMetadata: stillMetadata, capturedAt: Date())))
                let count = self.photoURLs.count
                self.publishLiveExposure()
                let bankedAt = Date()
                DispatchQueue.main.async {
                    self.photoCount = count
                    self.latestFrame = BankedFrame(url: url, at: bankedAt)
                }
                // Photo-mode frame cap: the timer stops scheduling once the
                // burst is requested (intervalTimer == nil); finalize when the
                // last requested still has landed.
                if let cap = self.intervalFrameCap, count >= cap, self.intervalTimer == nil {
                    self.finishIntervalOnQueue()
                }
            }
        }
    }

    #if os(iOS)
    /// The end of a whole capture request, RAW and processed sibling included.
    /// Scanner releases its one-pose-at-a-time gate here rather than in
    /// `didFinishProcessingPhoto`, which fires once per part — releasing on the
    /// first part would let a re-settle fire a second shot of the same pose
    /// while the sibling was still being written.
    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: Error?
    ) {
        sessionQueue.async {
            guard self.isScannerActive else { return }
            if let error {
                LLog("scanner: capture failed — \(error.localizedDescription)")
            }
            self.finishScannerCapture(uniqueID: resolvedSettings.uniqueID)
        }
    }
    #endif
}

// MARK: - Remembered recording settings

/// The last-used capture setup — mode (Video/Interval) plus each mode's
/// dials (lens, resolution, frame rate, stabilization, burst rate, interval
/// spacing, blend frames) — persisted so the next shoot starts where the
/// previous one left off. Gated by the "Remember recording settings"
/// toggle in Settings.
/// UserDefaults is thread-safe, so saves may run on the session queue.
enum RecordingSettingsStore {
    static let isEnabledKey = "letslapse.rememberRecordingSettings"

    private static let modeKey = "letslapse.capture.mode"
    private static let lensKey = "letslapse.capture.lens"
    private static let stopFactorKey = "letslapse.capture.stopDisplayFactor"
    private static let resolutionWidthKey = "letslapse.capture.resolutionWidth"
    private static let resolutionHeightKey = "letslapse.capture.resolutionHeight"
    private static let frameRateKey = "letslapse.capture.frameRate"
    private static let rampFrameRateKey = "letslapse.capture.rampFrameRate"
    private static let rampResolutionWidthKey = "letslapse.capture.rampResolutionWidth"
    private static let rampResolutionHeightKey = "letslapse.capture.rampResolutionHeight"
    /// The ProRes flag of the remembered resolution. Stored separately from
    /// width/height because it was added later, and because `CaptureResolution`
    /// treats it as part of the resolution's identity — the capability matrix
    /// keys on it, so losing it across a launch silently changed which formats
    /// the burst menu offered.
    private static let resolutionProResKey = "letslapse.capture.resolutionProRes"
    private static let stabilizationKey = "letslapse.capture.stabilization"
    private static let intervalSecondsKey = "letslapse.capture.intervalSeconds"
    /// Pre-merge key from when Live Blend was its own mode with its own
    /// spacing; read as a fallback so an upgrade keeps the user's spacing,
    /// never written anymore.
    private static let liveBlendIntervalSecondsKey = "letslapse.capture.liveBlendIntervalSeconds"
    private static let liveBlendFramesPerBlendKey = "letslapse.capture.liveBlendFramesPerBlend"
    private static let blendDepthKey = "letslapse.capture.blendDepth"
    /// Photo mode's dials — its blend-frame count and whether Bulb (hold-open)
    /// is armed. Kept separate from Interval's `blendDepth` (which carries the
    /// adaptive Psycho/Safe cases Photo doesn't offer).
    private static let photoBlendDepthKey = "letslapse.capture.photoBlendDepth"
    private static let photoBulbModeKey = "letslapse.capture.photoBulbMode"
    /// Interval's Ladder MODE: the selected Light Ladder's id. The built-in
    /// is the fallback whenever this is absent or no longer resolves.
    private static let ladderIDKey = "letslapse.capture.ladderID"

    // Settings-owned values, not part of the remembered-shoot snapshot: they
    // apply regardless of `isEnabled` and survive `clear()`.
    private static let customFrameRateKey = "letslapse.capture.customFrameRate"
    private static let recordAudioKey = "letslapse.capture.recordAudio"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: isEnabledKey) as? Bool ?? true
    }

    static var customFrameRate: Int? {
        let value = UserDefaults.standard.integer(forKey: customFrameRateKey)
        return (1...240).contains(value) ? value : nil
    }

    static func save(customFrameRate: Int?) {
        if let customFrameRate, (1...240).contains(customFrameRate) {
            UserDefaults.standard.set(customFrameRate, forKey: customFrameRateKey)
        } else {
            UserDefaults.standard.removeObject(forKey: customFrameRateKey)
        }
    }

    static var isAudioEnabled: Bool {
        UserDefaults.standard.bool(forKey: recordAudioKey)
    }

    static func save(isAudioEnabled: Bool) {
        UserDefaults.standard.set(isAudioEnabled, forKey: recordAudioKey)
    }

    static var captureMode: CaptureMode? {
        // token-tolerant: a remembered "Live Blend" from before the mode
        // merge resolves to Interval.
        UserDefaults.standard.string(forKey: modeKey)
            .flatMap(CaptureMode.init(token:))
    }

    static func save(captureMode: CaptureMode) {
        guard isEnabled else { return }
        UserDefaults.standard.set(captureMode.rawValue, forKey: modeKey)
    }

    /// Video has no interval spacing; asking for it returns nil and saving
    /// it is a no-op. Interval falls back to the retired Live Blend mode's
    /// spacing so an upgrade keeps a habitual Live Blend shooter's setup.
    static func intervalSeconds(for mode: CaptureMode) -> Double? {
        guard let key = intervalKey(for: mode) else { return nil }
        let stored = UserDefaults.standard.object(forKey: key) as? Double
            ?? UserDefaults.standard.object(forKey: liveBlendIntervalSecondsKey) as? Double
        guard let value = stored, (0.1...3600).contains(value) else { return nil }
        return value
    }

    static func save(intervalSeconds: Double, for mode: CaptureMode) {
        guard isEnabled, let key = intervalKey(for: mode) else { return }
        UserDefaults.standard.set(intervalSeconds, forKey: key)
    }

    private static func intervalKey(for mode: CaptureMode) -> String? {
        switch mode {
        // Video has no spacing, and Photo drives its own fixed burst rate —
        // neither remembers a user interval.
        case .video, .photo: return nil
        case .interval: return intervalSecondsKey
        }
    }

    /// Falls back to the pre-adaptive numeric key so an upgrade keeps the
    /// remembered fixed count.
    static var blendDepth: BlendDepth? {
        if let token = UserDefaults.standard.string(forKey: blendDepthKey),
           let depth = BlendDepth(token: token) {
            return depth
        }
        let legacy = UserDefaults.standard.integer(forKey: liveBlendFramesPerBlendKey)
        return (1...60).contains(legacy) ? .fixed(legacy) : nil
    }

    static func save(blendDepth: BlendDepth) {
        guard isEnabled else { return }
        UserDefaults.standard.set(blendDepth.token, forKey: blendDepthKey)
    }

    /// Photo mode's blend-frame count (1 = Off). Same 1...240 sanity bound the
    /// custom frame rate uses; out-of-range or unset returns nil so the caller
    /// keeps its default.
    static var photoBlendDepth: Int? {
        let value = UserDefaults.standard.integer(forKey: photoBlendDepthKey)
        return (1...240).contains(value) ? value : nil
    }

    static func save(photoBlendDepth: Int) {
        guard isEnabled else { return }
        UserDefaults.standard.set(photoBlendDepth, forKey: photoBlendDepthKey)
    }

    static var photoBulbMode: Bool? {
        UserDefaults.standard.object(forKey: photoBulbModeKey) as? Bool
    }

    static func save(photoBulbMode: Bool) {
        guard isEnabled else { return }
        UserDefaults.standard.set(photoBulbMode, forKey: photoBulbModeKey)
    }

    static var ladderID: UUID? {
        UserDefaults.standard.string(forKey: ladderIDKey).flatMap(UUID.init(uuidString:))
    }

    static func save(ladderID: UUID?) {
        guard isEnabled else { return }
        if let ladderID {
            UserDefaults.standard.set(ladderID.uuidString, forKey: ladderIDKey)
        } else {
            UserDefaults.standard.removeObject(forKey: ladderIDKey)
        }
    }

    /// Remembered lens stop as its user-facing display factor. Falls back to
    /// the retired Lens-enum key so an upgrade keeps the user's lens — the
    /// old telephoto token maps to 4.0, which nearest-stop selection
    /// resolves to the device's tele stop (5× on a 16 Pro, 3× on a 15 Pro).
    static var stopDisplayFactor: Double? {
        #if DEBUG
        // Bench: `LL_STOP=1` at launch pins the lens stop for a scripted run
        // (the remote has no zoom command). Not a hook key: no screenshot mode.
        if let raw = ProcessInfo.processInfo.environment["LL_STOP"],
           let factor = Double(raw), factor > 0 {
            return factor
        }
        #endif
        if let value = UserDefaults.standard.object(forKey: stopFactorKey) as? Double,
           value > 0 {
            return value
        }
        switch UserDefaults.standard.string(forKey: lensKey) {
        case "ultraWide": return 0.5
        case "wide": return 1.0
        case "telephoto": return 4.0
        default: return nil
        }
    }

    static func save(stopFactor: Double) {
        guard isEnabled else { return }
        UserDefaults.standard.set(stopFactor, forKey: stopFactorKey)
    }

    static var resolution: CameraController.CaptureResolution? {
        guard let width = UserDefaults.standard.object(forKey: resolutionWidthKey) as? Int,
              let height = UserDefaults.standard.object(forKey: resolutionHeightKey) as? Int,
              width > 0, height > 0
        else { return nil }
        return CameraController.CaptureResolution(
            width: Int32(width),
            height: Int32(height),
            // Absent for anyone upgrading, which reads as false — the same
            // answer the flag-less version always gave.
            isProRes: UserDefaults.standard.bool(forKey: resolutionProResKey))
    }

    /// The remembered burst resolution. Nil when the store predates the
    /// per-segment burst resolution, which the caller reads as "follow the
    /// base" — the behaviour every shoot had before it existed.
    static var rampResolution: CameraController.CaptureResolution? {
        guard let width = UserDefaults.standard.object(forKey: rampResolutionWidthKey) as? Int,
              let height = UserDefaults.standard.object(forKey: rampResolutionHeightKey) as? Int,
              width > 0, height > 0
        else { return nil }
        return CameraController.CaptureResolution(
            width: Int32(width),
            height: Int32(height),
            isProRes: UserDefaults.standard.bool(forKey: resolutionProResKey))
    }

    /// The last base rate applied anywhere. Still the value a launch seeds
    /// itself from — `restoreRememberedSettings()` runs before the session has
    /// configured, so no lens is known yet — and the value a lens that has
    /// never been visited inherits. Written only when the hardware honoured
    /// the ask; see `save(frameRate:)`'s note.
    static var frameRate: Int? {
        UserDefaults.standard.object(forKey: frameRateKey) as? Int
    }

    // MARK: Per-lens settings

    /// The scope a lens's own settings are remembered under.
    ///
    /// A base frame rate is a property of the *lens*, not of the app: on a
    /// 16 Pro the wide shoots 4K120 and the 5× tele tops out at 60, and the
    /// tele's limit is not a statement about what the user wants from the wide.
    ///
    /// `deviceKey` separates the physical cameras (and, on macOS, whole
    /// webcams, which is where "lens" means "camera"). The stop id separates
    /// the stops that share one camera — 1× and the 2× sensor crop are both the
    /// wide, and they do not advertise the same formats.
    static func lensScope(deviceKey: String, stop: DerivedOpticsStop?) -> String {
        "\(deviceKey)~\(stop?.id ?? "default")"
    }

    /// Registry of every scope written, so `clear()` can reach them. Scoped
    /// keys are open-ended by construction (a new device brings new lenses),
    /// which is the one thing a fixed key list can't handle.
    private static let lensScopesKey = "captureSettings.lensScopes"

    private static func lensFrameRateKey(_ scope: String) -> String {
        "captureSettings.\(scope).frameRate"
    }

    /// This lens's remembered base rate, falling back to the pre-scope global.
    ///
    /// That fallback *is* the migration: rather than trying to enumerate
    /// lenses that only exist once a session has configured, an unwritten scope
    /// simply answers with the last honoured rate — so an upgrading user finds
    /// every lens set to what the single key held, and nothing is lost.
    static func frameRate(forLens scope: String) -> Int? {
        // "Remember recording settings" off means off on the way in as well as
        // on the way out — `clear()` empties these keys, but a read that
        // outlives a stale one shouldn't quietly reinstate it either.
        guard isEnabled else { return nil }
        return UserDefaults.standard.object(forKey: lensFrameRateKey(scope)) as? Int ?? frameRate
    }

    /// Remember `frameRate` for one lens.
    ///
    /// Callers must only pass a rate the hardware actually honoured. A rate
    /// that had to be clamped down describes this lens's *limits*, not the
    /// user's preference, and persisting it is precisely the bug this scoping
    /// exists to kill — writing the clamp back to a shared key is how a 60 fps
    /// telephoto used to overwrite the wide's 120 (2026-08-23).
    static func save(frameRate: Int, forLens scope: String) {
        guard isEnabled else { return }
        let defaults = UserDefaults.standard
        defaults.set(frameRate, forKey: lensFrameRateKey(scope))
        var scopes = defaults.stringArray(forKey: lensScopesKey) ?? []
        if !scopes.contains(scope) {
            scopes.append(scope)
            defaults.set(scopes.sorted(), forKey: lensScopesKey)
        }
    }

    static var rampFrameRate: Int? {
        UserDefaults.standard.object(forKey: rampFrameRateKey) as? Int
    }

    static var stabilization: Bool? {
        UserDefaults.standard.object(forKey: stabilizationKey) as? Bool
    }

    static func save(
        resolution: CameraController.CaptureResolution? = nil,
        frameRate: Int? = nil,
        rampFrameRate: Int? = nil,
        rampResolution: CameraController.CaptureResolution? = nil,
        stabilization: Bool? = nil
    ) {
        guard isEnabled else { return }
        let defaults = UserDefaults.standard
        if let resolution {
            defaults.set(Int(resolution.width), forKey: resolutionWidthKey)
            defaults.set(Int(resolution.height), forKey: resolutionHeightKey)
            defaults.set(resolution.isProRes, forKey: resolutionProResKey)
        }
        if let frameRate { defaults.set(frameRate, forKey: frameRateKey) }
        if let rampFrameRate { defaults.set(rampFrameRate, forKey: rampFrameRateKey) }
        if let rampResolution {
            defaults.set(Int(rampResolution.width), forKey: rampResolutionWidthKey)
            defaults.set(Int(rampResolution.height), forKey: rampResolutionHeightKey)
        }
        if let stabilization { defaults.set(stabilization, forKey: stabilizationKey) }
    }

    /// Drop the snapshot when the user turns the setting off, so re-enabling
    /// starts from the app defaults rather than a stale setup.
    static func clear() {
        let defaults = UserDefaults.standard
        for key in [
            modeKey, lensKey, stopFactorKey, resolutionWidthKey, resolutionHeightKey,
            resolutionProResKey, frameRateKey, rampFrameRateKey,
            rampResolutionWidthKey, rampResolutionHeightKey, stabilizationKey,
            intervalSecondsKey, liveBlendIntervalSecondsKey, liveBlendFramesPerBlendKey,
            blendDepthKey, photoBlendDepthKey, photoBulbModeKey, ladderIDKey,
        ] {
            defaults.removeObject(forKey: key)
        }
        // The per-lens rates are part of the same remembered snapshot, so they
        // go with it — otherwise turning the setting off and on again would
        // resurrect the old lens rates the flat keys had just been cleared of.
        for scope in defaults.stringArray(forKey: lensScopesKey) ?? [] {
            defaults.removeObject(forKey: lensFrameRateKey(scope))
        }
        defaults.removeObject(forKey: lensScopesKey)
    }
}
