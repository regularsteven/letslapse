import SwiftUI
import LetsLapseKit

// MARK: - Gallery grid

/// The main content area of the Gallery tab.
///
/// Two modes:
/// - **Default**: adaptive-column grid of 4:3 tiles (column density controlled
///   by `columnCount`, shared with the photo-browser grid through the
///   `gallery.columnCount` AppStorage key).
/// - **Timeline**: tiles grouped by shoot day under date headers, with a
///   month scrubber rail on the trailing edge.
struct GalleryGridContent: View {
    @EnvironmentObject var model: AppModel
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    /// The index's rows for the grid's question, in order (M3): a tile
    /// reads its own record as it comes on screen.
    var rows: [LibraryIndex.ProjectRow]
    /// The Approved view (2026-11-05): the approved outputs of `rows`'
    /// projects, one tile each, in the rows' order — nil in every other
    /// view. A project with two approved renders is two tiles; an interval
    /// shoot is its approved clip.
    var approvedAssets: [ApprovedAsset]? = nil
    var columnCount: Int
    var timelineMode: Bool
    @Binding var selection: GallerySelection
    /// A tile the keyboard moved the selection to; the grid scrolls it into
    /// view and clears the request.
    @Binding var scrollTarget: UUID?
    var onOpen: (UUID) -> Void    // double-click or "Open" action
    /// The tile menu's Edit, when the host has a place of its own for the
    /// editor (the Gallery's item view on the Mac); nil opens the editor the
    /// way the menu always did — a window on the Mac, a cover on iOS.
    var onEdit: ((UUID) -> Void)? = nil
    /// The tile menu's Project details — the project screen, on iOS, where
    /// a tap no longer leads there (2026-09-21). nil draws no row.
    var onDetails: ((UUID) -> Void)? = nil
    /// A deliberate pull on either grid (touch only; nil draws no control):
    /// the Gallery hands it "Check PicPlace now". Set on the scroll views
    /// themselves, never on this view — the month rail and the editor cover
    /// must not inherit a refresh they have no meaning for.
    var onRefresh: (() async -> Void)? = nil
    /// True on the compact layouts (2026-09-21): a plain tap selects the
    /// tile AND opens it, the way a photo app's grid does — there is no
    /// pane beside the grid for a selection to show in. Selection mode's
    /// taps toggle, as ever.
    var tapOpens: Bool = false

    // Shared zoom-level key — pinch on either grid keeps them in sync.
    @AppStorage("gallery.columnCount") private var storedColumnCount = 3
    #if os(iOS)
    /// The editor the tile menu's Edit presents (a window on the Mac).
    @State private var editorRequest: EditorOpenRequest?
    #endif
    /// A menu item that needs files this device does not hold, asking
    /// whether to fetch them (FetchPrompt.swift).
    @State private var fetchRequest: FetchPromptRequest?
    /// A Delete waiting for its confirm — the multi-selection's Delete N
    /// Projects…, or one tile's Delete… (one id; it confirms too since
    /// 2026-09-28).
    @State private var pendingBatchDelete: [UUID]?
    /// The multi-selection's Clone and compress… — the host owns the sheet
    /// and its job (2026-12-04), so the selection's action bar opens the same
    /// one.
    var onBatchClone: ([AppModel.CaptureProject]) -> Void = { _ in }
    var batchCloneRunning = false

    var body: some View {
        Group {
            if let approvedAssets {
                if approvedAssets.isEmpty { approvedEmptyState } else { approvedGrid(approvedAssets) }
            } else if rows.isEmpty {
                emptyState
            } else if timelineMode {
                TimelineGalleryGrid(
                    rows: rows,
                    selection: $selection,
                    scrollTarget: $scrollTarget,
                    onTap: { capture, order in tap(capture, order: order) },
                    onOpen: onOpen,
                    onRefresh: onRefresh,
                    menu: { capture in tileContextMenu(for: capture) }
                )
            } else {
                standardGrid
            }
        }
        #if os(iOS)
        .editorCover($editorRequest)
        #endif
        .fetchPrompt($fetchRequest)
        .confirmationDialog(
            batchDeleteTitle,
            isPresented: Binding(get: { pendingBatchDelete != nil }, set: { if !$0 { pendingBatchDelete = nil } }),
            titleVisibility: .visible
        ) {
            Button((pendingBatchDelete?.count ?? 0) == 1 ? "Delete Project" : "Delete \(pendingBatchDelete?.count ?? 0) Projects",
                   role: .destructive) {
                deleteBatch(pendingBatchDelete ?? [])
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(batchDeleteMessage)
        }
    }

    // MARK: Standard grid

    private var standardGrid: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    LazyVGrid(
                        columns: columns,
                        spacing: 12
                    ) {
                        ForEach(rows) { row in
                            if let capture = model.capture(id: row.id) {
                                GalleryTile(
                                    capture: capture,
                                    isSelected: selection.ids.contains(capture.id),
                                    showsCircle: selection.showsCircles,
                                    isApproved: row.approvedCount > 0,
                                    onTap:       { tap(capture, order: rows.map(\.id)) },
                                    onToggle:    { selection.toggle(capture.id) },
                                    onOpen:      { onOpen(capture.id) },
                                    onOutsideTap: { deselectAllFromBackground() }
                                )
                                .id(capture.id)
                                .contextMenu { tileContextMenu(for: capture) }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 14)
                    // Clearance for the floating tab bar.
                    Color.clear.frame(height: 82)
                }
            }
            // The margins, the gaps between tiles and the empty space under a
            // short grid: a click there selects none. On the scroll view, not
            // the content, so it covers the whole pane; the tiles' own
            // gestures take the clicks on them.
            .contentShape(Rectangle())
            .onTapGesture { deselectAllFromBackground() }
            .onChange(of: scrollTarget) { _, id in
                guard let id else { return }
                withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(id) }
                scrollTarget = nil
            }
            .pullsToRefresh(onRefresh)
        }
        .scrollContentBackground(.hidden)
        .gesture(
            MagnificationGesture()
                .onEnded { scale in
                    let next = scale < 1
                        ? min(storedColumnCount + 1, 6)
                        : max(storedColumnCount - 1, 2)
                    withAnimation(.easeInOut(duration: 0.2)) { storedColumnCount = next }
                }
        )
    }

    private var columns: [GridItem] {
        Array(
            repeating: GridItem(.flexible(), spacing: 12),
            count: max(2, columnCount)
        )
    }

    // MARK: Approved view

    /// The standard grid's layout over approved outputs instead of
    /// projects. A click selects the output's project — the pane beside the
    /// grid is a project's — and a double click opens it; the tile's menu
    /// takes the approval away.
    private func approvedGrid(_ assets: [ApprovedAsset]) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(assets) { asset in
                        if let capture = model.capture(id: asset.captureID) {
                            ApprovedAssetTile(
                                asset: asset,
                                capture: capture,
                                isSelected: selection.ids.contains(capture.id),
                                onTap: {
                                    if tapOpens { onOpen(capture.id) } else { selection.select(only: capture.id) }
                                },
                                onOpen: { onOpen(capture.id) },
                                onOutsideTap: { deselectAllFromBackground() }
                            )
                            .contextMenu {
                                Button("Open") { onOpen(capture.id) }
                                Divider()
                                Button("Remove Approval") { model.setApproved(false, for: asset) }
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 14)
                // Clearance for the floating tab bar.
                Color.clear.frame(height: 82)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { deselectAllFromBackground() }
        .pullsToRefresh(onRefresh)
        .scrollContentBackground(.hidden)
    }

    private var approvedEmptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.seal")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("Nothing approved")
                .font(.headline)
            Text("Approve a photo, a clip or a blended clip from its Output section, and it shows here — ready for use.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    // MARK: Selection

    /// A click in the gaps or the margins: nothing selected. Selection mode
    /// (Select Multiple) stays on; the circles just empty.
    private func deselectAllFromBackground() {
        guard !selection.isEmpty else { return }
        withAnimation(.easeInOut(duration: 0.15)) { selection.deselectAll() }
    }

    /// A tap on a tile. On the Mac the modifiers decide first — ⌘ toggles the
    /// tile, ⇧ selects the run from the anchor to it in `order` (the grid's
    /// own order, so a timeline run follows its day groups). In selection
    /// mode a tap toggles; otherwise it selects this tile alone, which is
    /// what raises the preview panel.
    private func tap(_ capture: AppModel.CaptureProject, order: [UUID]) {
        #if os(macOS)
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            selection.toggle(capture.id)
            return
        }
        if flags.contains(.shift) {
            selection.extend(to: capture.id, in: order)
            return
        }
        #endif
        if selection.isSelecting {
            selection.toggle(capture.id)
        } else {
            selection.select(only: capture.id)
            if tapOpens { onOpen(capture.id) }
        }
    }

    // MARK: Empty state

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
            Text("No projects")
                .font(.headline)
            Text("Adjust the filter or search to see your library.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
    }

    // MARK: Context menu

    /// The multi-selection's menu takes over when the pressed tile is one of
    /// two or more selected (2026-09-28); a tile outside the selection keeps
    /// its own menu, the way Finder and Photos behave.
    @ViewBuilder
    private func tileContextMenu(for capture: AppModel.CaptureProject) -> some View {
        if selection.isBatch, selection.ids.contains(capture.id) {
            batchContextMenu
        } else {
            singleContextMenu(for: capture)
        }
    }

    /// The selected projects, in the grid's order.
    private var selectedCaptures: [AppModel.CaptureProject] {
        rows.compactMap { selection.ids.contains($0.id) ? model.capture(id: $0.id) : nil }
    }

    /// Only what applies to all of them at once (Steven, 2026-09-28): no
    /// Open / Project details / Edit (one project each), no Done Selecting /
    /// Select All (the selection header has both). Add to Collection and
    /// Export / Share are left out until they can take several projects —
    /// docs/TODO.md.
    @ViewBuilder
    private var batchContextMenu: some View {
        let captures = selectedCaptures
        // Save to Photos (2026-12-04): the finished picture or clip of each,
        // into the LetsLapse album — the action bar's first button too.
        Button {
            model.saveToPhotos(captures)
        } label: {
            Label("Save \(captures.count) to Photos", systemImage: "square.and.arrow.down")
        }
        .disabled(model.photosSave.isBusy)

        // Clone and compress takes stills projects whose frames are here; the
        // rest are left out of the run, and the row says how many go.
        let clonable = captures.filter { model.canCloneAndCompress($0) && model.isAvailable(.frames, for: $0) }
        if !clonable.isEmpty {
            Button {
                onBatchClone(clonable)
            } label: {
                Label(clonable.count == captures.count
                      ? "Clone and compress\u{2026}"
                      : "Clone and compress \(clonable.count) of \(captures.count)\u{2026}",
                      systemImage: "doc.zipper")
            }
            .disabled(batchCloneRunning)
        }

        if model.picplace.canSync {
            Button {
                // The Settings button's path: a job per project, one at a
                // time, each a row in Project Syncing.
                model.picplace.queueUploadJobs(for: captures)
            } label: {
                Label("Upload to PicPlace", systemImage: "icloud.and.arrow.up")
            }
        }

        Divider()

        Button(role: .destructive) {
            pendingBatchDelete = captures.map(\.id)
        } label: {
            Label("Delete \(captures.count) Projects\u{2026}", systemImage: "trash")
        }
    }

    /// Where the projects go, and — the single delete's warning, counted —
    /// how many hold files only PicPlace has, which the delete destroys.
    private var batchDeleteMessage: String {
        let captures = (pendingBatchDelete ?? []).compactMap { model.capture(id: $0) }
        if captures.count == 1, let capture = captures.first {
            // One project: the single delete's own warning, word for word.
            return "It moves to the trash on this device, and the delete reaches PicPlace at the next check."
                + (model.picplace.deletionWarning(for: capture).map { " " + $0 } ?? "")
        }
        var text = "They move to the trash on this device, and the delete reaches PicPlace at the next check."
        let onlyThere = captures.filter { model.picplace.deletionWarning(for: $0) != nil }.count
        if onlyThere > 0 {
            text += " \(onlyThere) of them hold\(onlyThere == 1 ? "s" : "") originals or blends only on PicPlace — deleting removes those from PicPlace too, for good."
        }
        return text
    }

    private var batchDeleteTitle: String {
        let ids = pendingBatchDelete ?? []
        if ids.count == 1, let capture = ids.first.flatMap({ model.capture(id: $0) }) {
            return "Delete \u{201C}\(capture.displayTitle)\u{201D}?"
        }
        return "Delete \(ids.count) projects?"
    }

    private func deleteBatch(_ ids: [UUID]) {
        for id in ids {
            guard let capture = model.capture(id: id) else { continue }
            do {
                try model.deleteCapture(capture)
                selection.remove(id)
            } catch {
                LLog("gallery: could not delete \(capture.displayTitle): \(error)")
            }
        }
        if selection.isEmpty { selection.clear() }
    }

    /// One project's menu — unchanged by the multi-selection work.
    @ViewBuilder
    private func singleContextMenu(for capture: AppModel.CaptureProject) -> some View {
        Button {
            onOpen(capture.id)
        } label: {
            Label("Open", systemImage: "arrow.up.forward.square")
        }

        if let onDetails {
            Button {
                onDetails(capture.id)
            } label: {
                Label("Project details", systemImage: "info.circle")
            }
        }

        if !capture.isPhotoCapture {
            Button {
                // A blend is made from the originals (rule 1): without them
                // the flow opened on an error; now the question comes first.
                fetchRequest = model.request(.newBlend, for: capture, subject: "A new blended clip") {
                    model.openCapture(capture)
                }
            } label: {
                Label("New blended clip", systemImage: "plus")
            }
        }

        Divider()

        // Selection (2026-09-13): Select Multiple puts the empty circle on
        // every tile — tap, and tap, and tap — and Select All ticks the whole
        // filtered grid; either way the header becomes the selection row.
        if selection.isSelecting {
            Button {
                selection.clear()
            } label: {
                Label("Done Selecting", systemImage: "checkmark.circle")
            }
        } else {
            Button {
                selection.isSelecting = true
            } label: {
                Label("Select Multiple", systemImage: "checkmark.circle")
            }
        }
        Button {
            selection.selectAll(rows.map(\.id))
        } label: {
            Label("Select All", systemImage: "checkmark.circle.fill")
        }
        .disabled(selection.ids.count == rows.count)

        Divider()

        Button {
            // The editor itself — the same door as the preview panel's Edit
            // button (EditorLaunch.swift); this used to start the New clip
            // flow instead.
            if let onEdit { onEdit(capture.id); return }
            guard let request = model.stageEditor(for: capture) else { return }
            #if os(macOS)
            request.open(with: openWindow)
            #else
            editorRequest = request
            #endif
        } label: {
            Label("Edit", systemImage: "pencil")
        }

        // The single project's Save to Photos — the batch's engine, so it
        // lands in the LetsLapse album with its date too.
        Button {
            model.saveToPhotos([capture])
        } label: {
            Label("Save to Photos", systemImage: "square.and.arrow.down")
        }
        .disabled(model.photosSave.isBusy)

        #if os(macOS)
        Button {
            if let url = model.heroImageURL(for: capture) {
                NSWorkspace.shared.selectFile(url.path, inFileViewerRootedAtPath: "")
            } else {
                // A preview-only project has no hero file; its folder holds
                // the poster and the records.
                NSWorkspace.shared.activateFileViewerSelecting([model.projectFolderURL(for: capture)])
            }
        } label: {
            Label("Show in Finder", systemImage: "folder")
        }
        #endif

        Divider()

        Button(role: .destructive) {
            // Confirmed first, as the ellipsis promises (2026-09-28) — the
            // same dialog as the multi-selection's, worded for one.
            pendingBatchDelete = [capture.id]
        } label: {
            Label("Delete\u{2026}", systemImage: "trash")
        }
    }
}

// MARK: - Timeline grid

/// The Gallery's timeline mode: captures grouped by shoot day, with a
/// month-scrubber rail on the trailing edge.
private struct TimelineGalleryGrid<Menu: View>: View {
    @EnvironmentObject var model: AppModel
    var rows: [LibraryIndex.ProjectRow]
    @Binding var selection: GallerySelection
    @Binding var scrollTarget: UUID?
    /// The tap, with the timeline's own order for a ⇧-click run.
    var onTap: (AppModel.CaptureProject, [UUID]) -> Void
    var onOpen: (UUID) -> Void
    var onRefresh: (() async -> Void)?
    @ViewBuilder var menu: (AppModel.CaptureProject) -> Menu

    @State private var scrollProxy: ScrollViewProxy?

    // Group rows by calendar day (in user's timezone).
    private var groups: [(day: Date, rows: [LibraryIndex.ProjectRow])] {
        timelineGroups(rows)
    }

    /// The tiles as drawn, top to bottom — what a ⇧-click run walks.
    private var order: [UUID] { groups.flatMap { $0.rows.map(\.id) } }

    private func deselectAll() {
        guard !selection.isEmpty else { return }
        withAnimation(.easeInOut(duration: 0.15)) { selection.deselectAll() }
    }

    // Unique months present, for the scrubber.
    private var months: [Date] {
        let cal = Calendar.current
        let monthStarts = groups.map { cal.date(from: cal.dateComponents([.year, .month], from: $0.day))! }
        return Array(OrderedSet(monthStarts))
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            ScrollView {
                ScrollViewReader { proxy in
                    LazyVStack(alignment: .leading, spacing: 20, pinnedViews: .sectionHeaders) {
                        ForEach(groups, id: \.day) { group in
                            Section {
                                LazyVGrid(
                                    columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: timelineColumnCount),
                                    spacing: 10
                                ) {
                                    ForEach(group.rows) { row in
                                        if let capture = model.capture(id: row.id) {
                                            GalleryTile(
                                                capture: capture,
                                                isSelected: selection.ids.contains(capture.id),
                                                showsCircle: selection.showsCircles,
                                                // As the standard grid's tiles: the seal on a
                                                // project that holds an approval (it was left
                                                // out here until 2026-11-06).
                                                isApproved: row.approvedCount > 0,
                                                onTap:  { onTap(capture, order) },
                                                onToggle: { selection.toggle(capture.id) },
                                                onOpen: { onOpen(capture.id) },
                                                onOutsideTap: { deselectAll() }
                                            )
                                            .id(capture.id)
                                            .contextMenu { menu(capture) }
                                        }
                                    }
                                }
                            } header: {
                                TimelineDayHeader(day: group.day, count: group.rows.count)
                                    .id(group.day)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 14)
                    .onAppear { scrollProxy = proxy }
                    .onChange(of: scrollTarget) { _, id in
                        guard let id else { return }
                        withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(id) }
                        scrollTarget = nil
                    }
                }
                Color.clear.frame(height: 82)
            }
            .pullsToRefresh(onRefresh)
            .scrollContentBackground(.hidden)
            // The gaps and the margins select none, as on the standard grid.
            .contentShape(Rectangle())
            .onTapGesture { deselectAll() }

            // Month scrubber rail (56pt wide, right edge)
            MonthScrubberRail(months: months) { month in
                let target = groups.first { Calendar.current.isDate($0.day, equalTo: month, toGranularity: .month) }?.day
                if let t = target { withAnimation { scrollProxy?.scrollTo(t, anchor: .top) } }
            }
            .frame(width: 56)
        }
    }
}

/// The timeline's grouping — by shoot day, newest day first, newest capture
/// first within a day — shared with the keyboard's row geometry so an arrow
/// walks the tiles as they are drawn.
func timelineGroups(_ rows: [LibraryIndex.ProjectRow]) -> [(day: Date, rows: [LibraryIndex.ProjectRow])] {
    let cal = Calendar.current
    let dict = Dictionary(grouping: rows) { row in
        cal.startOfDay(for: row.createdAt)
    }
    return dict.keys.sorted(by: >).map { day in
        (day: day, rows: dict[day]!.sorted { $0.createdAt > $1.createdAt })
    }
}

/// The timeline grid's column count — fixed, whatever the zoom slider says.
let timelineColumnCount = 5

// MARK: Day header

private struct TimelineDayHeader: View {
    var day: Date
    var count: Int

    var body: some View {
        HStack(spacing: 6) {
            Text(day.formatted(.dateTime.weekday(.wide).month().day().year()))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
            Text("\(count)")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.07), in: Capsule())
            Spacer(minLength: 0)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 2)
        .background(LL.screenBackground)
    }
}

// MARK: Month scrubber

private struct MonthScrubberRail: View {
    var months: [Date]
    var onSelect: (Date) -> Void

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {
                ForEach(months, id: \.self) { month in
                    Button { onSelect(month) } label: {
                        scrubberLabel(for: month)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 8)
        }
        .background(LL.screenBackground)
    }

    @ViewBuilder
    private func scrubberLabel(for month: Date) -> some View {
        let cal = Calendar.current
        let components = cal.dateComponents([.month, .year], from: month)
        let isJanuary = components.month == 1

        VStack(spacing: 1) {
            if isJanuary {
                Text(month.formatted(.dateTime.year()))
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            Text(month.formatted(.dateTime.month(.abbreviated)))
                .font(.system(size: 11, weight: isJanuary ? .bold : .regular))
                .foregroundStyle(isJanuary ? .primary : .secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 5)
        .contentShape(Rectangle())
    }
}

// MARK: - Ordered set helper (lightweight, value-type)

private struct OrderedSet<T: Hashable>: Sequence {
    private var order: [T] = []
    private var set: Set<T> = []

    mutating func append(_ element: T) {
        guard !set.contains(element) else { return }
        set.insert(element)
        order.append(element)
    }

    init<S: Sequence>(_ sequence: S) where S.Element == T {
        for element in sequence { append(element) }
    }

    func makeIterator() -> IndexingIterator<[T]> { order.makeIterator() }
}

private extension View {
    /// `.refreshable` only when there is an action — a `nil` leaves the
    /// scroll view exactly as it was, no control and no gesture.
    @ViewBuilder
    func pullsToRefresh(_ action: (() async -> Void)?) -> some View {
        if let action {
            refreshable { await action() }
        } else {
            self
        }
    }
}
