#if os(iOS)
import CoreLocation
import SwiftUI
import LetsLapseKit

/// **Plan a shoot** (#131): the plans this library holds, the one the next
/// shoot will follow, and the door to walking a new one.
///
/// A plan is made on the viewfinder, not here — walking a route needs the
/// camera — so *Walk a new plan* closes this sheet and puts the capture
/// screen into its planning state. What this sheet is for is everything
/// either side of the walk: choosing a plan, and deciding how many frames
/// each of its legs gets.
struct ShapeGuidePlanSheet: View {
    let session: ShapeGuideSession
    @ObservedObject var store: ShapeGuidePlanStore
    /// Whether frames and waypoints can record a position: the geotag setting
    /// and the permission together.
    let locationAvailable: Bool
    /// Open on the plan in use rather than on the list — after a walk.
    var openOnCurrentPlan = false
    let onWalkNewPlan: () -> Void

    @Environment(\.dismiss) private var dismiss
    /// The plan being looked at, by id: a plan is not `Hashable` (it carries
    /// its waypoint pictures), and the list is the source of truth anyway.
    @State private var editingID: UUID?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        dismiss()
                        onWalkNewPlan()
                    } label: {
                        Label("Walk a new plan", systemImage: "figure.walk")
                            .font(.body.weight(.semibold))
                    }
                } footer: {
                    Text("Walk your route and add a waypoint at each turn: the picture from there, where you stood, which way you faced, and where your subject should sit. Three or four are plenty. During the shoot the guide moves smoothly from one to the next.")
                }

                if !locationAvailable {
                    Section {
                        Label("Location is off, so waypoints are saved without a position or a heading. The plan still works: only the distance to the next waypoint is missing.",
                              systemImage: "location.slash")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("Plans") {
                    if store.plans.isEmpty {
                        Text("No plans yet.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(store.plans) { plan in
                        planRow(plan)
                    }
                    .onDelete { offsets in
                        for index in offsets {
                            let plan = store.plans[index]
                            if session.plan?.id == plan.id { session.plan = nil }
                            store.delete(plan)
                        }
                    }
                }

                if session.plan != nil {
                    Section {
                        Button("Shoot without a plan", role: .destructive) {
                            session.plan = nil
                            dismiss()
                        }
                    }
                }

                if let error = store.lastError {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Plan a shoot")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationDestination(item: $editingID) { id in
                if let plan = store.plan(id: id) {
                    ShapeGuidePlanEditor(plan: plan, store: store) { saved in
                        // The session holds the plan by value: a change to
                        // the one in use has to reach it.
                        if session.plan?.id == saved.id { session.plan = saved }
                    } onUse: { saved in
                        session.plan = saved
                        dismiss()
                    }
                }
            }
            .onAppear {
                // Straight to the plan in use: after a walk, the next thing
                // to decide is how long it runs.
                if openOnCurrentPlan, editingID == nil,
                   let current = session.plan, store.plan(id: current.id) != nil {
                    editingID = current.id
                }
            }
        }
    }

    private func planRow(_ plan: ShapeGuidePlan) -> some View {
        let inUse = session.plan?.id == plan.id
        return Button {
            editingID = plan.id
        } label: {
            HStack(spacing: 12) {
                thumbnail(plan.waypoints.first?.thumbnail)
                VStack(alignment: .leading, spacing: 2) {
                    Text(plan.name)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("\(plan.waypoints.count) waypoints · \(plan.totalFrames) frames")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if inUse {
                    Text("In use")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(LL.accent)
                }
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .accessibilityLabel("\(plan.name), \(plan.waypoints.count) waypoints, \(plan.totalFrames) frames\(inUse ? ", in use" : "")")
    }

    @ViewBuilder
    private func thumbnail(_ data: Data?) -> some View {
        if let data, let image = UIImage(data: data) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(LL.controlFill)
                .frame(width: 44, height: 44)
                .overlay(Image(systemName: "mappin").foregroundStyle(.secondary))
        }
    }
}

/// One plan: its waypoints in order, how many frames each leg gets, and what
/// is worth a second look before the shoot.
struct ShapeGuidePlanEditor: View {
    @State var plan: ShapeGuidePlan
    @ObservedObject var store: ShapeGuidePlanStore
    let onSave: (ShapeGuidePlan) -> Void
    let onUse: (ShapeGuidePlan) -> Void

    var body: some View {
        List {
            Section("Name") {
                TextField("Plan name", text: $plan.name)
                    .onSubmit(save)
            }

            Section {
                Stepper(value: totalFrames, in: minimumTotal...maximumTotal) {
                    HStack {
                        Text("Frames")
                        Spacer()
                        Text("\(plan.totalFrames)")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                }
                Button("Spread evenly by size change") {
                    plan.spreadFrames(total: plan.totalFrames)
                    save()
                }
            } header: {
                Text("Length")
            } footer: {
                Text("Spreading gives a leg more frames where your subject changes size most, so it grows by about the same amount every frame. At 30 frames a second this plan plays for \(String(format: "%.1f", Double(plan.totalFrames) / 30)) s.")
            }

            Section("Route") {
                ForEach(Array(plan.waypoints.enumerated()), id: \.element.id) { index, waypoint in
                    waypointRow(index: index, waypoint: waypoint)
                    if index < plan.waypoints.count - 1 {
                        legRow(index: index)
                    }
                }
            }

            Section {
                Button {
                    save()
                    onUse(plan)
                } label: {
                    Label("Shoot this plan", systemImage: "camera.aperture")
                        .font(.body.weight(.semibold))
                }
                .disabled(!plan.isShootable)
            } footer: {
                if !plan.isShootable {
                    Text("A plan needs at least two waypoints.")
                }
            }
        }
        .navigationTitle(plan.name)
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear(perform: save)
    }

    private var minimumTotal: Int {
        max(2, (plan.waypoints.count - 1) * ShapeGuidePlan.framesPerLegRange.lowerBound + 1)
    }

    private var maximumTotal: Int {
        max(minimumTotal, (plan.waypoints.count - 1) * ShapeGuidePlan.framesPerLegRange.upperBound + 1)
    }

    /// The whole shoot's length as one number: changing it re-shares the
    /// frames between the legs.
    private var totalFrames: Binding<Int> {
        Binding(
            get: { plan.totalFrames },
            set: { total in
                plan.spreadFrames(total: total)
                save()
            })
    }

    private func save() {
        guard store.save(plan) else { return }
        onSave(plan)
    }

    private func waypointRow(index: Int, waypoint: ShapeGuidePlan.Waypoint) -> some View {
        HStack(spacing: 12) {
            ZStack {
                if let data = waypoint.thumbnail, let image = UIImage(data: data) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .overlay(GeometryReader { proxy in
                            // The guide, drawn where it sits on this picture.
                            let rect = waypoint.guide.rect
                            RoundedRectangle(cornerRadius: 2)
                                .stroke(LL.amber, lineWidth: 1.5)
                                .frame(width: rect.width * proxy.size.width, height: rect.height * proxy.size.height)
                                .position(x: rect.midX * proxy.size.width, y: rect.midY * proxy.size.height)
                        })
                } else {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(LL.controlFill)
                        .overlay(Image(systemName: "mappin").foregroundStyle(.secondary))
                }
            }
            .frame(width: 64, height: 84)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text("Waypoint \(index + 1)")
                    .font(.body.weight(.semibold))
                Text(String(format: "Subject %.0f%% of the frame high", waypoint.guide.height * 100))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text(Self.fixLine(waypoint))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func legRow(index: Int) -> some View {
        let notes = plan.legNotes().filter { $0.leg == index }
        return VStack(alignment: .leading, spacing: 4) {
            Stepper(value: Binding(
                get: { plan.waypoints[index].framesToNext },
                set: { value in
                    plan.waypoints[index].framesToNext = value
                    save()
                }), in: ShapeGuidePlan.framesPerLegRange) {
                Label("\(plan.waypoints[index].framesToNext) frames to waypoint \(index + 2)",
                      systemImage: "arrow.down")
                    .font(.subheadline)
                    .monospacedDigit()
            }
            ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                Label(Self.noteLine(note), systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(LL.levelOff)
            }
        }
    }

    private static func fixLine(_ waypoint: ShapeGuidePlan.Waypoint) -> String {
        var parts: [String] = []
        if let location = waypoint.location, location.isValid {
            parts.append(String(format: "Position ±%.0f m", location.horizontalAccuracy))
        } else {
            parts.append("No position")
        }
        if let heading = waypoint.heading, heading.isValid {
            parts.append(String(format: "facing %.0f° ±%.0f°", heading.degrees, heading.accuracy))
        }
        return parts.joined(separator: " · ")
    }

    private static func noteLine(_ note: ShapeGuidePlan.LegNote) -> String {
        switch note.kind {
        case .largeGrowth:
            return String(format: "Your subject changes size %.0f%% every frame here. More frames would smooth it.",
                          (note.amount - 1) * 100)
        case .largeTurn:
            return String(format: "The camera turns %.0f° between these two. A waypoint between them would bridge the jump.",
                          note.amount)
        }
    }
}
#endif
