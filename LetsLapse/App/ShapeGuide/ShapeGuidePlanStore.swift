import Foundation
import LetsLapseKit

/// The Shape guide plans this library holds (#131): shoots walked before they
/// are shot. One file per plan under `<library>/ShapeGuidePlans/`, each whole
/// in itself — the waypoint pictures ride inside the plan — so a plan is
/// copied into a shoot's folder, never referenced from it.
@MainActor
final class ShapeGuidePlanStore: ObservableObject {
    /// Replaced between models by a library switch, as the ladder store is.
    static private(set) var shared = ShapeGuidePlanStore()
    static func reroot() { shared = ShapeGuidePlanStore() }
    static let folderName = "ShapeGuidePlans"

    /// Newest first.
    @Published private(set) var plans: [ShapeGuidePlan] = []
    /// Set when a plan could not be written or removed, so the screen can say
    /// so instead of quietly losing a walk round a landmark.
    @Published var lastError: String?

    private let folder: URL

    init(folder: URL? = nil) {
        self.folder = folder ?? StorageRoot.current.appendingPathComponent(Self.folderName, isDirectory: true)
        load()
    }

    func plan(id: UUID?) -> ShapeGuidePlan? {
        guard let id else { return nil }
        return plans.first { $0.id == id }
    }

    private func url(for id: UUID) -> URL {
        folder.appendingPathComponent("\(id.uuidString).json")
    }

    private func load() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var loaded: [ShapeGuidePlan] = []
        for name in names where name.hasSuffix(".json") {
            do {
                loaded.append(try ShapeGuidePlan.load(from: folder.appendingPathComponent(name)))
            } catch {
                // One unreadable plan must not hide the others.
                LLog("guide plans: could not read \(name) — \(error.localizedDescription)")
            }
        }
        plans = loaded.sorted { $0.createdAt > $1.createdAt }
        if !plans.isEmpty { LLog("guide plans: \(plans.count) plan(s) at \(folder.path)") }
    }

    /// Writes a plan, new or changed. Returns whether it reached the disk.
    @discardableResult
    func save(_ plan: ShapeGuidePlan) -> Bool {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try plan.write(to: url(for: plan.id))
        } catch {
            lastError = "Couldn't save the plan: \(error.localizedDescription)"
            LLog("guide plans: save failed — \(error.localizedDescription)")
            return false
        }
        if let index = plans.firstIndex(where: { $0.id == plan.id }) {
            plans[index] = plan
        } else {
            plans.insert(plan, at: 0)
        }
        return true
    }

    func delete(_ plan: ShapeGuidePlan) {
        do {
            let file = url(for: plan.id)
            if FileManager.default.fileExists(atPath: file.path) {
                try FileManager.default.removeItem(at: file)
            }
            plans.removeAll { $0.id == plan.id }
        } catch {
            lastError = "Couldn't delete the plan: \(error.localizedDescription)"
            LLog("guide plans: delete failed — \(error.localizedDescription)")
        }
    }

    #if DEBUG
    /// `LL_SHAPEGUIDE=sheet`: plans to draw, in memory only — never written.
    func stage(_ staged: [ShapeGuidePlan]) { plans = staged }
    #endif

    /// "Plan 3" — the next unused number.
    func nextName() -> String {
        var number = plans.count + 1
        while plans.contains(where: { $0.name == "Plan \(number)" }) { number += 1 }
        return "Plan \(number)"
    }
}
