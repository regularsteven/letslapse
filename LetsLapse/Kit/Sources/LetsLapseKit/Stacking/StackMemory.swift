import Foundation
#if os(iOS)
import os
#endif

/// What a stack run costs in memory, measured: `phys_footprint` — the figure
/// iOS kills on — sampled every few milliseconds and kept per phase. The
/// phases ride in the run's report, so a device run brings its own numbers
/// back (docs/burst-stacking.md › Memory).
public final class StackMemoryMeter: @unchecked Sendable {
    public struct Phase: Codable, Equatable, Sendable {
        public var name: String
        /// Highest footprint seen during the phase, and where it ended.
        public var peakMB: Double
        public var endMB: Double
        public var seconds: Double
    }

    private let lock = NSLock()
    private var peak: UInt64 = 0
    private var began = Date()
    private var finished: [Phase] = []
    private let timer: DispatchSourceTimer

    public init() {
        timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "stack.memory", qos: .userInitiated))
        peak = Self.footprint()
        timer.schedule(deadline: .now(), repeating: .milliseconds(4))
        timer.setEventHandler { [weak self] in self?.sample() }
        timer.resume()
    }

    deinit { timer.cancel() }

    private func sample() {
        let now = Self.footprint()
        lock.lock()
        if now > peak { peak = now }
        lock.unlock()
    }

    /// Closes the phase that just ran under `name` and starts the next.
    public func mark(_ name: String) {
        let now = Self.footprint()
        lock.lock()
        finished.append(Phase(
            name: name, peakMB: Double(max(peak, now)) / 1e6, endMB: Double(now) / 1e6,
            seconds: Date().timeIntervalSince(began)))
        peak = now
        began = Date()
        lock.unlock()
    }

    public var phases: [Phase] {
        lock.lock(); defer { lock.unlock() }
        return finished
    }

    public var summary: String {
        phases.map { String(format: "%@ %.0f MB", $0.name, $0.peakMB) }.joined(separator: " · ")
    }

    /// This process's physical footprint, bytes.
    public static func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info.phys_footprint : 0
    }

    /// How much more this process may use before iOS kills it; nil where the
    /// system doesn't say (the Mac).
    public static func available() -> UInt64? {
        #if os(iOS)
        let bytes = os_proc_available_memory()
        return bytes > 0 ? UInt64(bytes) : nil
        #else
        return nil
        #endif
    }
}

/// Whether a stack fits before it starts. iOS kills an app that outgrows its
/// allowance without a word, so a run that can't fit says so, with the
/// numbers, instead of finding out half way.
public enum StackBudget {
    /// What a run needs, from the peaks measured on 2026-11-24 with a phone's
    /// two workers (12 MP raw 1.2–1.4 GB, 33 MP raw 1.8 GB, 48 MP JPEG
    /// 1.6 GB — docs/burst-stacking.md › Memory), rounded up.
    public static func memoryNeeded(pixels: Int, raw: Bool) -> UInt64 {
        raw ? 1_000_000_000 + UInt64(pixels) * 40 : 700_000_000 + UInt64(pixels) * 30
    }

    /// The aligned frames' scratch files: three half floats a pixel.
    public static func diskNeeded(pixels: Int, frames: Int) -> UInt64 {
        UInt64(pixels) * 6 * UInt64(frames)
    }

    /// Throws when `frames` stills like `first` can't be stacked here.
    public static func check(first: URL, frames: Int, scratch: URL, log: ((String) -> Void)?) throws {
        guard let size = StackFrameDecoder.pixelSize(of: first) else { return }
        let pixels = size.width * size.height
        let memory = memoryNeeded(pixels: pixels, raw: ImportedStills.isRaw(first))
        let disk = diskNeeded(pixels: pixels, frames: frames)
        func gb(_ bytes: UInt64) -> String { String(format: "%.1f GB", Double(bytes) / 1e9) }
        let free = (try? scratch.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?
            .volumeAvailableCapacityForImportantUsage.map { UInt64(max($0, 0)) }
        let available = StackMemoryMeter.available()
        log?("stack: needs about \(gb(memory)) memory (\(available.map { gb($0) + " available" } ?? "no limit reported")), "
            + "\(gb(disk)) scratch (\(free.map { gb($0) + " free" } ?? "unknown"))")
        if let available, available < memory {
            throw LapseError.writerFailed("not enough memory to stack \(size.width)×\(size.height) here: needs about \(gb(memory)), \(gb(available)) available")
        }
        if let free, free < disk + 500_000_000 {
            throw LapseError.writerFailed("not enough free storage to stack \(frames) frames: needs \(gb(disk)), \(gb(free)) free")
        }
    }

    /// Scratch folders a killed run left behind (1–3 GB each).
    public static func sweepAbandonedScratch(in folder: URL = FileManager.default.temporaryDirectory, olderThan seconds: Double = 6 * 3600) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix("LetsLapse-stack-") {
            let url = folder.appendingPathComponent(name)
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
            if Date().timeIntervalSince(modified) > seconds { try? FileManager.default.removeItem(at: url) }
        }
    }
}
