import CoreLocation
import Combine
import LetsLapseKit

/// Single owner of Core Location for capture geotagging: a live `currentLocation`
/// for baking GPS into photo EXIF, and a ~6 s-cadence point log for writing a GPX
/// sidecar alongside internally captured video. Since #131 (Shape guide) it
/// also reads the compass, while a shoot or a plan asks for it.
@MainActor
final class LocationService: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = LocationService()

    @Published var currentLocation: CLLocation?
    @Published var authorizationStatus: CLAuthorizationStatus = .notDetermined

    private let manager = CLLocationManager()
    private var gpxPoints: [(timestamp: Date, location: CLLocation)] = []
    private(set) var isPollingForVideo = false

    /// Thread-safe snapshot of the most recent fix, readable from any queue.
    /// The camera writes stills on its own session queue and can't touch
    /// main-actor state, so it reads the location through this lock-guarded
    /// accessor. Updated in the nonisolated delegate callback below.
    private let snapshotLock = NSLock()
    nonisolated(unsafe) private var _latestLocation: CLLocation?
    nonisolated var latestLocation: CLLocation? {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return _latestLocation
    }

    /// The take's first fix good enough to trust — see
    /// `MovieLocation.accuracyThreshold`. Seeded at record-start with the fix
    /// already in hand, then filled by the first accurate update to arrive
    /// during the take. Behind the same lock as `latestLocation`: the camera
    /// reads it on the session queue as each segment finishes.
    nonisolated(unsafe) private var _recordingFix: CLLocation?
    /// The take's first fix at any accuracy — the same point the GPX sidecar
    /// would open with. Stands in when nothing ever cleared the threshold,
    /// since a coarse pin beats no pin at all.
    nonisolated(unsafe) private var _recordingFallbackFix: CLLocation?

    /// Where the recording in progress (or the one that just finished) started,
    /// for baking into the movie file and stamping on its Photos asset.
    ///
    /// For a moving shot — a car timelapse — this is deliberately the position
    /// the take began at, not a track: one clip carries one place.
    nonisolated var recordingLocation: CLLocation? {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return _recordingFix ?? _recordingFallbackFix
    }

    /// The most recent compass reading, readable from any queue — the camera
    /// stamps it on each Shape guide frame from its session queue. Nil until
    /// `startHeadingUpdates()` has produced one, and always nil on the Mac,
    /// which has no compass.
    ///
    /// Not `@Published`: the compass reports several times a second while the
    /// phone turns, and this object is watched by a screen with forty-odd
    /// observers on it.
    nonisolated(unsafe) private var _latestHeading: HeadingFix?
    nonisolated var latestHeading: HeadingFix? {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return _latestHeading
    }

    /// The most recent fix as the Kit's value, accuracy included — what a
    /// Shape guide frame and a plan's waypoint record.
    nonisolated var latestFix: GeoFix? {
        latestLocation.map(GeoFix.init)
    }

    /// Opens fix tracking for a new take, discarding the previous take's. A fix
    /// already in hand is used immediately when it's accurate enough; otherwise
    /// the first accurate update during recording wins.
    nonisolated func beginRecordingFix() {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        let current = _latestLocation
        _recordingFix = current.flatMap { MovieLocation.isAccurate($0) ? $0 : nil }
        _recordingFallbackFix = current
    }

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        authorizationStatus = manager.authorizationStatus
    }

    func requestPermission() {
        manager.requestWhenInUseAuthorization()
    }

    func startUpdates() {
        manager.startUpdatingLocation()
    }

    func stopUpdates() {
        manager.stopUpdatingLocation()
    }

    // MARK: - Compass (Shape guide)

    /// Starts the compass. iOS only: `CLLocationManager` has no heading on
    /// macOS. Held in portrait terms — the heading is the way the back camera
    /// faces with the phone upright, whichever way the interface is turned.
    func startHeadingUpdates() {
        #if os(iOS)
        guard CLLocationManager.headingAvailable() else {
            LLog("location: no compass on this device — headings will not be recorded")
            return
        }
        manager.headingFilter = 1
        manager.startUpdatingHeading()
        #endif
    }

    func stopHeadingUpdates() {
        #if os(iOS)
        manager.stopUpdatingHeading()
        #endif
        snapshotLock.lock()
        _latestHeading = nil
        snapshotLock.unlock()
    }

    // MARK: - GPX polling for video
    func startGPXPolling() {
        gpxPoints = []
        isPollingForVideo = true
        manager.startUpdatingLocation()
    }

    func stopGPXPolling() -> [(timestamp: Date, location: CLLocation)] {
        isPollingForVideo = false
        manager.stopUpdatingLocation()
        return gpxPoints
    }

    // MARK: - CLLocationManagerDelegate
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        snapshotLock.lock()
        _latestLocation = loc
        if _recordingFix == nil, MovieLocation.isAccurate(loc) { _recordingFix = loc }
        if _recordingFallbackFix == nil { _recordingFallbackFix = loc }
        snapshotLock.unlock()
        Task { @MainActor in
            self.currentLocation = loc
            if self.isPollingForVideo {
                // ~6 s cadence: only append if 6+ seconds since last point
                if let last = self.gpxPoints.last {
                    if loc.timestamp.timeIntervalSince(last.timestamp) >= 6 {
                        self.gpxPoints.append((timestamp: loc.timestamp, location: loc))
                    }
                } else {
                    self.gpxPoints.append((timestamp: loc.timestamp, location: loc))
                }
            }
        }
    }

    #if os(iOS)
    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        let fix = HeadingFix(newHeading)
        snapshotLock.lock()
        _latestHeading = fix
        snapshotLock.unlock()
    }

    /// The figure-of-eight calibration sheet would land in the middle of a
    /// shoot, over the viewfinder. The reading's own accuracy is recorded
    /// with it instead, so a poor one is known for what it is.
    nonisolated func locationManagerShouldDisplayHeadingCalibration(_ manager: CLLocationManager) -> Bool {
        false
    }
    #endif

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            self.authorizationStatus = manager.authorizationStatus
        }
    }
}

// MARK: - Kit values

extension GeoFix {
    /// A Core Location fix as the Kit's value. The accuracies come across as
    /// Core Location reports them, negative meaning "not valid".
    init(_ location: CLLocation) {
        self.init(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            altitude: location.verticalAccuracy >= 0 ? location.altitude : nil,
            horizontalAccuracy: location.horizontalAccuracy,
            verticalAccuracy: location.verticalAccuracy >= 0 ? location.verticalAccuracy : nil,
            timestamp: location.timestamp)
    }
}

#if os(iOS)
extension HeadingFix {
    /// A compass reading as the Kit's value. Core Location reports a true
    /// heading below zero when it has no location to work the declination
    /// out from; that becomes nil here rather than a number that looks real.
    init(_ heading: CLHeading) {
        self.init(
            magnetic: heading.magneticHeading,
            trueNorth: heading.trueHeading >= 0 ? heading.trueHeading : nil,
            accuracy: heading.headingAccuracy,
            timestamp: heading.timestamp)
    }
}
#endif
