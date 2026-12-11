import AVFoundation
import CoreLocation
import Foundation
import Photos
import SwiftUI
import UniformTypeIdentifiers
import LetsLapseKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif

// MARK: - Save to Photos (2026-12-04, docs/gallery-save-to-photos.md)
//
// The Gallery's Save to Photos: the finished, edited version of each selected
// project, flattened into a share-ready file — a JPEG for a still, an MP4 for
// a video or an interval shoot's clip — and saved into a "LetsLapse" album in
// Photos with the capture's date and place. One project at a time; the
// originals and the edit records are never touched.

/// One project's line in a Save to Photos run.
struct PhotosSaveItem: Identifiable, Equatable {
    enum State: Equatable {
        case waiting
        case rendering(Double)
        case saving
        case saved
        case failed(String)
        /// Nothing a retry would change: no clip yet, not on this device.
        case skipped(String)

        var isDone: Bool {
            switch self {
            case .saved, .failed, .skipped: return true
            default: return false
            }
        }
    }

    /// The project.
    var id: UUID
    var title: String
    var state: State = .waiting
}

/// The run in flight or just finished — what the Gallery's banner draws.
@MainActor
final class PhotosSaveRun: ObservableObject {
    #if DEBUG
    /// Saves begun in this process — what `LL_SAVE_PHOTOS_FAULT` counts.
    static var debugSaves = 0
    #endif

    enum Phase: Equatable {
        case idle
        /// Asking for access, measuring space: no banner yet.
        case preparing
        case running
        case finished
        case cancelled
    }

    /// Saving these would leave the device short: the host asks first.
    struct SpaceWarning: Identifiable {
        let id = UUID()
        var captureIDs: [UUID]
        var neededBytes: Int64
        var freeBytes: Int64
    }

    @Published fileprivate(set) var items: [PhotosSaveItem] = []
    @Published fileprivate(set) var phase: Phase = .idle
    /// Photos access is denied or restricted: the host shows the way to Settings.
    @Published var denied = false
    @Published var spaceWarning: SpaceWarning?
    /// Bumped when a run ends with everything saved or skipped and nothing
    /// failed — the Gallery leaves select mode on it.
    @Published fileprivate(set) var cleanFinishes = 0
    /// Cancel was pressed and the item in flight is winding down — a clip's
    /// encoder finishes the frames it holds first.
    @Published fileprivate(set) var isStopping = false
    fileprivate var task: Task<Void, Never>?
    /// Times the app has gone to the background during this run — a render
    /// that fails across one is retried in front, never counted a failure.
    fileprivate var backgroundEntries = 0
    #if os(iOS)
    private var observer: NSObjectProtocol?
    #endif

    var isBusy: Bool { phase == .preparing || phase == .running }
    var total: Int { items.count }
    var savedCount: Int { items.filter { $0.state == .saved }.count }
    var failed: [PhotosSaveItem] { items.filter { if case .failed = $0.state { return true }; return false } }
    var skipped: [PhotosSaveItem] { items.filter { if case .skipped = $0.state { return true }; return false } }
    /// The item being worked on, else the first still waiting.
    var current: PhotosSaveItem? {
        items.first { if case .rendering = $0.state { return true }; return $0.state == .saving }
            ?? items.first { $0.state == .waiting }
    }
    /// 1-based: "Saving 2 of 5".
    var currentNumber: Int {
        guard let current, let index = items.firstIndex(where: { $0.id == current.id }) else { return items.count }
        return index + 1
    }
    /// The whole run's progress, 0…1, the item in flight counted by its share.
    var fraction: Double {
        guard !items.isEmpty else { return 0 }
        let done = Double(items.filter { $0.state.isDone }.count)
        var partial = 0.0
        if case .rendering(let f)? = current?.state { partial = f * 0.9 }
        if current?.state == .saving { partial = 0.95 }
        return min(1, (done + partial) / Double(items.count))
    }

    fileprivate func begin(_ items: [PhotosSaveItem]) {
        self.items = items
        phase = .running
        isStopping = false
        backgroundEntries = 0
        #if os(iOS)
        observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.backgroundEntries += 1 }
        }
        #endif
    }

    fileprivate func end(cancelled: Bool) {
        #if os(iOS)
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        #endif
        task = nil
        isStopping = false
        phase = cancelled ? .cancelled : .finished
        if !cancelled, failed.isEmpty, savedCount > 0 { cleanFinishes += 1 }
    }

    fileprivate func set(_ id: UUID, _ state: PhotosSaveItem.State) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].state = state
    }

    /// Render progress, ignored once the item has moved on.
    fileprivate func progress(_ id: UUID, _ fraction: Double) {
        guard let index = items.firstIndex(where: { $0.id == id }),
              case .rendering(let old) = items[index].state,
              abs(fraction - old) >= 0.01 || fraction >= 1 else { return }
        items[index].state = .rendering(min(max(fraction, 0), 1))
    }

    /// Puts the finished banner away.
    func dismiss() {
        guard !isBusy else { return }
        phase = .idle
        items = []
    }
}

/// A project that cannot be saved, for a reason no retry would change.
struct PhotosSaveSkip: LocalizedError {
    var reason: String
    var errorDescription: String? { reason }
}

/// A project's finished picture or clip, ready for Photos.
struct ShareReadyFile {
    var url: URL
    var isImage: Bool
    /// A file made for this save, which Photos may move in rather than copy.
    var isTemporary: Bool
    /// The name the asset carries in Photos (its "original" file name).
    var originalFilename: String
    var location: CLLocation?
    var creationDate: Date
    /// What to delete once Photos has it — the file, or a folder holding it.
    var leftovers: [URL]

    func discard() {
        for url in leftovers { try? FileManager.default.removeItem(at: url) }
    }
}

// MARK: - Photos library

enum PhotosLibrary {
    /// Read/write access, asked at the press: an album can only be made and
    /// filled with it (add-only cannot). Limited access saves too.
    static func authorize() async -> Bool {
        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        LLog("save-photos: library access \(describe(status))")
        return status == .authorized || status == .limited
    }

    static func describe(_ status: PHAuthorizationStatus) -> String {
        switch status {
        case .authorized: return "full"
        case .limited: return "limited"
        case .denied: return "denied"
        case .restricted: return "restricted"
        case .notDetermined: return "not asked"
        @unknown default: return "unknown"
        }
    }

    /// Creates the asset from the file and adds it to `album`, in one change.
    /// Returns the new asset's local identifier.
    @discardableResult
    static func save(_ file: ShareReadyFile, into album: PHAssetCollection?) async throws -> String? {
        let made = IdentifierBox()
        let url = file.url
        let isImage = file.isImage
        let name = file.originalFilename
        let move = file.isTemporary
        let date = file.creationDate
        let location = file.location
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = name
            // A file made for this save goes in whole; a project's own file
            // is copied and left where it is.
            options.shouldMoveFile = move
            request.addResource(with: isImage ? .photo : .video, fileURL: url, options: options)
            request.creationDate = date
            request.location = location
            if let placeholder = request.placeholderForCreatedAsset {
                made.value = placeholder.localIdentifier
                if let album, let change = PHAssetCollectionChangeRequest(for: album) {
                    change.addAssets([placeholder] as NSArray)
                }
            }
        }
        return made.value
    }

    /// Opens Photos.
    @MainActor
    static func openPhotosApp() {
        #if os(iOS)
        if let url = URL(string: "photos-redirect://") { UIApplication.shared.open(url) }
        #else
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Photos") {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
        #endif
    }

    /// Opens the place where Photos access is turned on.
    @MainActor
    static func openPrivacySettings() {
        #if os(iOS)
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        #else
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") {
            NSWorkspace.shared.open(url)
        }
        #endif
    }
}

/// The "LetsLapse" album: made on the first save, found by its kept
/// identifier after that, by its title if the identifier has gone, and made
/// again if it was deleted. Kept per device — a Photos identifier means
/// nothing anywhere else, so it is a default, not a library record.
enum PhotosAlbum {
    static let title = "LetsLapse"
    private static let key = "letslapse.photos.albumIdentifier"

    static func ensure() async throws -> PHAssetCollection {
        if let id = UserDefaults.standard.string(forKey: key),
           let kept = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject {
            return kept
        }
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "title = %@", title)
        if let found = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject {
            UserDefaults.standard.set(found.localIdentifier, forKey: key)
            LLog("save-photos: album found by its title")
            return found
        }
        let made = IdentifierBox()
        let title = title
        try await PHPhotoLibrary.shared().performChanges {
            made.value = PHAssetCollectionChangeRequest
                .creationRequestForAssetCollection(withTitle: title)
                .placeholderForCreatedAssetCollection.localIdentifier
        }
        guard let id = made.value,
              let album = PHAssetCollection.fetchAssetCollections(withLocalIdentifiers: [id], options: nil).firstObject
        else { throw PhotosSaveSkip(reason: "the LetsLapse album couldn't be made") }
        UserDefaults.standard.set(id, forKey: key)
        LLog("save-photos: album made")
        return album
    }
}

/// A placeholder's identifier, out of a change block.
private final class IdentifierBox: @unchecked Sendable {
    var value: String?
}

// MARK: - The run

extension AppModel {
    /// Save to Photos for these projects (the Gallery's bar and menus). Asks
    /// for Photos access, checks the space, then saves each in turn. A second
    /// press while a run is going does nothing.
    func saveToPhotos(_ captures: [CaptureProject], skipSpaceCheck: Bool = false) {
        let run = photosSave
        guard !run.isBusy, !captures.isEmpty else { return }
        let previous = run.phase
        run.phase = .preparing
        Task { @MainActor in
            guard await PhotosLibrary.authorize() else {
                run.phase = previous
                run.denied = true
                return
            }
            if !skipSpaceCheck, let warning = photosSpaceWarning(for: captures) {
                run.phase = previous
                run.spaceWarning = warning
                LLog("save-photos: needs about \(Self.bytes(warning.neededBytes)), \(Self.bytes(warning.freeBytes)) free — asking first")
                return
            }
            startPhotosSave(captures.map { PhotosSaveItem(id: $0.id, title: $0.displayTitle) })
        }
    }

    /// The space warning's Save Anyway.
    func saveToPhotosAnyway(_ warning: PhotosSaveRun.SpaceWarning) {
        photosSave.spaceWarning = nil
        saveToPhotos(warning.captureIDs.compactMap { capture(id: $0) }, skipSpaceCheck: true)
    }

    /// Stops the run. What is saved stays saved.
    func cancelPhotosSave() {
        guard let task = photosSave.task, !photosSave.isStopping else { return }
        photosSave.isStopping = true
        task.cancel()
    }

    /// Runs the failed items again — only those.
    func retryFailedPhotosSaves() {
        let run = photosSave
        guard !run.isBusy else { return }
        let again = run.failed.map { PhotosSaveItem(id: $0.id, title: $0.title) }
        guard !again.isEmpty else { return }
        startPhotosSave(again)
    }

    private func startPhotosSave(_ items: [PhotosSaveItem]) {
        let run = photosSave
        run.begin(items)
        LLog("save-photos: \(items.count) project(s)")
        run.task = Task { @MainActor [weak self] in
            guard let self else { return }
            #if os(iOS)
            // A short trip to the background must not end the run: the
            // assertion keeps the process; the renders wait for the front.
            var assertion = UIBackgroundTaskIdentifier.invalid
            assertion = UIApplication.shared.beginBackgroundTask(withName: "Save to Photos") {
                UIApplication.shared.endBackgroundTask(assertion)
                assertion = .invalid
            }
            defer { if assertion != .invalid { UIApplication.shared.endBackgroundTask(assertion) } }
            #endif
            let album: PHAssetCollection?
            do {
                album = try await PhotosAlbum.ensure()
            } catch {
                // The assets still go in; only the album is missing.
                album = nil
                LLog("save-photos: no album — \(error.localizedDescription)")
            }
            var cancelled = false
            for item in items {
                if Task.isCancelled { cancelled = true; break }
                let outcome = await self.saveOne(item.id, album: album)
                if outcome == .cancelled { cancelled = true; break }
            }
            run.end(cancelled: cancelled)
            LLog("save-photos: done — \(run.savedCount) saved, \(run.failed.count) failed, \(run.skipped.count) skipped\(cancelled ? ", cancelled" : "")")
        }
    }

    private enum SaveOutcome { case done, cancelled }

    private func saveOne(_ id: UUID, album: PHAssetCollection?) async -> SaveOutcome {
        let run = photosSave
        guard let capture = capture(id: id) else {
            run.set(id, .skipped("It is no longer in the library."))
            return .done
        }
        var attempts = 0
        #if DEBUG
        // `LL_SAVE_PHOTOS_FAULT=<n>[,<n>…]`: the nth save of this process
        // fails its first try — the partial-failure and Retry bench.
        PhotosSaveRun.debugSaves += 1
        let staged = (ProcessInfo.processInfo.environment["LL_SAVE_PHOTOS_FAULT"] ?? "")
            .split(separator: ",").compactMap { Int($0) }.contains(PhotosSaveRun.debugSaves)
        #endif
        while true {
            attempts += 1
            await waitUntilInFront()
            if Task.isCancelled { return .cancelled }
            let entries = run.backgroundEntries
            run.set(id, .rendering(0))
            do {
                #if DEBUG
                if staged, attempts == 1 {
                    throw NSError(domain: "LetsLapse.SaveToPhotos", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: "a staged failure (LL_SAVE_PHOTOS_FAULT)"])
                }
                #endif
                let file = try await shareReadyFile(for: capture) { fraction in
                    Task { @MainActor in run.progress(id, fraction) }
                }
                defer { file.discard() }
                try Task.checkCancellation()
                run.set(id, .saving)
                let asset = try await PhotosLibrary.save(file, into: album)
                run.set(id, .saved)
                LLog("save-photos: \(capture.displayTitle) → \(file.originalFilename)\(album == nil ? " (no album)" : "")")
                #if DEBUG
                if let asset { Self.logSavedAsset(asset, album: album) }
                #endif
                return .done
            } catch is CancellationError {
                run.set(id, .waiting)
                return .cancelled
            } catch let skip as PhotosSaveSkip {
                run.set(id, .skipped(skip.reason))
                LLog("save-photos: \(capture.displayTitle) skipped — \(skip.reason)")
                return .done
            } catch {
                // iOS stops GPU work and the hardware encoder in the
                // background: a render that failed across a trip there is
                // done again in front, once.
                if run.backgroundEntries != entries, attempts < 3 {
                    LLog("save-photos: \(capture.displayTitle) stopped in the background — again in front")
                    continue
                }
                let reason = Self.photosSaveReason(error)
                run.set(id, .failed(reason))
                LLog("save-photos: \(capture.displayTitle) failed — \(reason) (\(error))")
                return .done
            }
        }
    }

    /// iOS: renders wait while the app is in the background.
    private func waitUntilInFront() async {
        #if os(iOS)
        while UIApplication.shared.applicationState == .background, !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        #endif
    }

    private static func photosSaveReason(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == PHPhotosErrorDomain, ns.code == PHPhotosError.Code.notEnoughSpace.rawValue {
            return "Not enough space."
        }
        if ns.domain == NSCocoaErrorDomain, ns.code == NSFileWriteOutOfSpaceError {
            return "Not enough space."
        }
        if ns.domain == PHPhotosErrorDomain, ns.code == PHPhotosError.Code.accessUserDenied.rawValue
            || ns.code == PHPhotosError.Code.accessRestricted.rawValue {
            return "Photos access was turned off."
        }
        let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        return "Couldn't render it: \(text)"
    }

    // MARK: The file

    /// The edited result as a share-ready file: a photo (its burst render or
    /// blend, else the source, else the working copy) as a JPEG with every
    /// edit in it; a video, or an interval shoot's clip (the approved one,
    /// else the newest), as an MP4 with the project's grade baked in.
    func shareReadyFile(
        for capture: CaptureProject,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> ShareReadyFile {
        let base = Self.shareFileName(capture.displayTitle)
        if capture.kind == .photos, capture.isPhotoCapture {
            return try await shareReadyStill(for: capture, base: base)
        }
        let source: URL
        var location: CLLocation?
        if capture.kind == .video {
            guard let url = mediaURL(for: capture), FileManager.default.fileExists(atPath: url.path) else {
                throw PhotosSaveSkip(reason: "The clip is not on this device.")
            }
            source = url
            location = await Self.fileLocation(of: url)
        } else {
            // An interval shoot leaves as a clip, never as its frames.
            let clips = blends(for: capture).filter { $0.kind == .video && !$0.isEditRender }
            guard !clips.isEmpty else {
                throw PhotosSaveSkip(reason: "No clip yet — make a blended clip first.")
            }
            let here = clips.filter { FileManager.default.fileExists(atPath: mediaURL(for: $0).path) }
            guard let clip = here.first(where: \.isApproved) ?? here.first else {
                throw PhotosSaveSkip(reason: "Its clip is not on this device.")
            }
            source = mediaURL(for: clip)
            if let frame = sourceFrameURLs(for: capture).first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                location = await Self.fileLocation(of: frame)
            }
        }
        let output = try await VideoGrader.shareReadyCopy(
            of: source, grade: shareReadyGrade(for: capture), progress: progress)
        if await Self.hasAudio(source), !(await Self.hasAudio(output)) {
            LLog("save-photos: ALARM \(capture.displayTitle) — the source has sound and the copy has none")
        }
        return ShareReadyFile(
            url: output, isImage: false, isTemporary: true,
            originalFilename: base + ".mp4", location: location,
            creationDate: capture.createdAt, leftovers: [output])
    }

    private func shareReadyStill(for capture: CaptureProject, base: String) async throws -> ShareReadyFile {
        var picture = heroImageURL(for: capture)
        if picture.map({ !FileManager.default.fileExists(atPath: $0.path) }) ?? true {
            picture = workingCopyURL(for: capture)
        }
        guard let picture else { throw PhotosSaveSkip(reason: "The photo is not on this device.") }
        // The place: the picture's own EXIF, else the first captured frame's
        // (a stack or a render may not carry it).
        var location = await Self.fileLocation(of: picture)
        if location == nil,
           let frame = sourceFrameURLs(for: capture).first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            location = await Self.fileLocation(of: frame)
        }
        let made = try await gradedExportCopy(of: picture, for: capture)
        var url = made.url
        var leftovers: [URL] = made.isTemporary ? [made.url] : []
        var isTemporary = made.isTemporary
        if !made.isTemporary {
            // Original with nothing drawn: a JPEG goes as it is (with the
            // project's turn written in, if it has one); any other format —
            // raw, HEIC, PNG — is developed to a JPEG as it stands.
            let isJPEG = UTType(filenameExtension: picture.pathExtension)?.conforms(to: .jpeg) ?? false
            if isJPEG {
                let handed = await TurnedMedia.shareableCopy(of: picture)
                url = handed
                if handed != picture {
                    isTemporary = true
                    leftovers = [handed.deletingLastPathComponent()]
                }
            } else {
                url = try await Task.detached(priority: .userInitiated) {
                    try PhotoGrader.renderJPEG(url: picture, preset: .original)
                }.value
                isTemporary = true
                leftovers = [url]
            }
        }
        return ShareReadyFile(
            url: url, isImage: true, isTemporary: isTemporary,
            originalFilename: base + ".jpg", location: location,
            creationDate: capture.createdAt, leftovers: leftovers)
    }

    /// The grade a clip leaves with: none for Original with no level or crop
    /// (gradedExportCopy's promise), else the project's.
    private func shareReadyGrade(for capture: CaptureProject) -> PhotoGrade? {
        let grade = photoGrade(for: capture)
        guard !presetState(for: capture).isOriginal || grade.hasRotation || grade.hasCrop else { return nil }
        return grade.isIdentity ? nil : grade
    }

    /// A file name for Photos from the project's title.
    static func shareFileName(_ title: String) -> String {
        let cleaned = title
            .components(separatedBy: CharacterSet(charactersIn: "/\\:?%*|\"<>\n\r\t"))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String((cleaned.isEmpty ? "LetsLapse" : cleaned).prefix(120))
    }

    nonisolated static func fileLocation(of url: URL) async -> CLLocation? {
        let isImage = UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) ?? false
        return await Task.detached(priority: .userInitiated) {
            isImage ? CLLocation.fromEXIF(of: url) : MovieLocation.locationForSaving(at: url)
        }.value
    }

    nonisolated private static func hasAudio(_ url: URL) async -> Bool {
        let tracks = try? await AVURLAsset(url: url).loadTracks(withMediaType: .audio)
        return !(tracks ?? []).isEmpty
    }

    // MARK: Space

    /// A warning when the batch's files would leave the device short: their
    /// estimated size, plus the largest of them once more (each is written
    /// here before Photos takes it), plus a 1 GB margin, against free space.
    func photosSpaceWarning(for captures: [CaptureProject]) -> PhotosSaveRun.SpaceWarning? {
        let sizes = captures.map { estimatedShareBytes(for: $0) }
        let needed = sizes.reduce(0, +) + (sizes.max() ?? 0)
        let folder = FileManager.default.temporaryDirectory
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let free = values?.volumeAvailableCapacityForImportantUsage, free > 0 else { return nil }
        guard needed + 1_000_000_000 > free else { return nil }
        return .init(captureIDs: captures.map(\.id), neededBytes: needed, freeBytes: free)
    }

    /// A rough size for one project's share-ready file: a JPEG at about half
    /// a byte a pixel, a clip at the HEVC policy's bitrate for its length.
    func estimatedShareBytes(for capture: CaptureProject) -> Int64 {
        if capture.kind == .photos, capture.isPhotoCapture {
            let pixels = Int64((capture.sourceWidth ?? 4032) * (capture.sourceHeight ?? 3024))
            return pixels / 2
        }
        var width = capture.sourceWidth ?? 1920
        var height = capture.sourceHeight ?? 1080
        var fps = capture.sourceFPS ?? 30
        var seconds = capture.sourceDurationSeconds ?? 10
        if capture.kind == .photos {
            let clips = blends(for: capture).filter { $0.kind == .video && !$0.isEditRender }
            guard let clip = clips.first(where: \.isApproved) ?? clips.first else { return 0 }
            width = clip.width ?? width
            height = clip.height ?? height
            fps = clip.outputFPS.map(Double.init) ?? fps
            seconds = Double(clip.outputFrames ?? Int(seconds * fps)) / max(fps, 1)
        }
        let policy = VideoEncodePolicy(profile: .hevcMain10, width: width, height: height, fps: fps)
        return Int64(Double(policy.averageBitRate) / 8 * seconds)
    }

    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .file)
    }

    #if DEBUG
    /// What Photos made of the save — read back, so a headless run can check
    /// the type, size, date, place and album without a hand on Photos.
    private static func logSavedAsset(_ id: String, album: PHAssetCollection?) {
        guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [id], options: nil).firstObject else {
            LLog("save-photos: check — asset \(id) not readable back")
            return
        }
        var inAlbum = "no album"
        if let album {
            let options = PHFetchOptions()
            options.predicate = NSPredicate(format: "localIdentifier = %@", id)
            inAlbum = PHAsset.fetchAssets(in: album, options: options).count > 0 ? "in album" : "NOT in album"
        }
        let kind = asset.mediaType == .video ? "video \(String(format: "%.1f", asset.duration)) s" : "photo"
        let place = asset.location.map { String(format: "%.4f,%.4f", $0.coordinate.latitude, $0.coordinate.longitude) } ?? "no place"
        let date = asset.creationDate.map { FrameTimestamps.string(from: $0) } ?? "no date"
        let resource = PHAssetResource.assetResources(for: asset).first
        LLog("save-photos: check — \(kind) \(asset.pixelWidth)×\(asset.pixelHeight), \(date), \(place), \(inAlbum), \(resource?.originalFilename ?? "?") (\(resource?.uniformTypeIdentifier ?? "?"))")
    }
    #endif
}
