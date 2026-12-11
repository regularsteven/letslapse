import SwiftUI
import LetsLapseKit

// MARK: - Gallery (main container)

/// The Gallery tab: a searchable, filterable grid of all projects, with a
/// toggleable sidebar (Library / Tags / Collections / Shapes), a preview panel that
/// slides in on selection, and a Hero view reachable by double-clicking a tile.
///
/// Layout strategy
/// ───────────────
/// macOS and wide iPad (regular width):   sidebar | grid | preview panel  (HStack)
/// iPhone and narrow iPad (compact width): just the grid; the sidebar is a
///   sheet, and a tap on a tile opens the project's editor outright.
///
/// The item view (macOS, 2026-09-13 — see GalleryItemView.swift): with a
/// project in `focus` the same three columns change mode instead of pushing a
/// screen — Library → inspector on the left, grid + pane → editor with its own
/// rail in the middle and right — and a filmstrip runs under them. Open, Edit,
/// Text and Shapes all lead here; the Mac's editor windows are no longer the
/// Gallery's door to the editor.
///
/// The pager (iOS, 2026-09-21 — see EditorPager.swift): the same doors on
/// the phone and the iPad open the editor as a cover that swipes through
/// the grid's current result set, and Back lands the grid on the project
/// the swipe ended on. The project's panel rides along as the editor's ⓘ
/// sheet; the project screen keeps one door, the tile menu's Project
/// details.
struct GalleryView: View {
    @EnvironmentObject var model: AppModel
    /// Owned by ContentView so the tab bar can pop to the list.
    @Binding var path: [UUID]
    /// The item view's project — owned by ContentView too, for the same
    /// reason: the tab's view is rebuilt on every tab switch.
    @Binding var focus: GalleryFocus?

    // MARK: Persistent state
    @AppStorage("gallery.showSidebar")   private var showSidebar   = true
    @AppStorage("gallery.sortKey")       private var sortKeyRaw    = ProjectSort.capture.rawValue
    @AppStorage("gallery.sortAscending") private var sortAscending = false
    @AppStorage("gallery.columnCount")   private var columnCount   = 3
    @AppStorage("gallery.timelineMode")  private var timelineMode  = false
    /// The nearby-devices switch, bound through the sync pill in the header
    /// (Settings ▸ Advanced writes the same key).
    @AppStorage(ProjectTransferServer.enabledKey) private var sharingEnabled = false

    // MARK: Ephemeral state
    @State private var query       = SceneQuery.empty
    @State private var filter      = CaptureFilter.all
    @State private var shapeSelection = GalleryView.initialShapeSelection  // sidebar Shapes rows
    /// The sidebar's PicPlace section (connected libraries only).
    @State private var picplaceFilter = PicPlaceFilter.all
    /// The sidebar's Approved row: the grid shows approved outputs, one
    /// tile each, of what the other sections leave (docs/approved-assets.md).
    @State private var approvedOnly = false
    /// Follows `statusStore.revision`, so the grid re-filters as the status
    /// sweep lands and as PicPlace moves.
    @State private var statusRevision = 0
    /// One tile → the preview panel; more → batch mode (GallerySelection).
    @State private var selection = GallerySelection()
    @State private var showSidebarSheet  = false  // iPhone/compact only
    @State private var showBatchSheet    = false  // iPhone/compact only
    /// Clone and compress… over the selection — from the action bar or the
    /// long-press menu (the grid used to own it; 2026-12-04).
    @State private var batchClone: [AppModel.CaptureProject]?
    @StateObject private var batchCloneJob = DNGArchiveJob()
    #if DEBUG
    @State private var itemHookConsumed = false
    #endif
    #if os(iOS)
    /// The editor pager (2026-09-21): a tap on a tile, the pane's Open /
    /// Edit / Text / Shapes, the tile menu's Edit — every door to the
    /// editor on iOS opens it as one page of a swipe through the grid's
    /// current result set. Presented as a cover over the tab.
    @State private var pagerRequest: EditorPagerRequest?
    #endif
    /// The wide layout's own size — what `paneAtFoot` and the drawer read.
    @State private var wideLayoutSize: CGSize = .zero
    @State private var deleteFailure: String?
    /// A tile the keyboard moved the selection to, for the grid to scroll to.
    @State private var scrollTarget: UUID?
    /// The item view's way out: the editor is asked to leave (so its exit path
    /// runs — the debounced writes, the library flush, the Back button's
    /// preset offer), and `itemTransition` says where to go once it has.
    @State private var exitRequest: EditorExitRequest?
    @State private var itemTransition: ItemTransition?
    /// Auto rename & tag over the selection (2026-09-16): while set, the
    /// grid column shows the review list and the pane its panel. The
    /// selection is left as it was, so the grid comes back to it.
    @State private var review: AutoRenameReviewSession?
    /// One line the review had to say on its way out — the selection cap,
    /// or that nothing could be analysed.
    @State private var reviewNotice: String?

    /// Where the editor goes once it has left: back to the grid, or on to the
    /// project the filmstrip (or an arrow) named.
    private enum ItemTransition: Equatable {
        case back
        case move(GalleryFocus)
    }
    #if os(macOS)
    /// The Gallery's keys — see `installKeyboardShortcuts`.
    @State private var keyMonitor: Any?
    @State private var hostWindow: NSWindow?
    #endif

    @Environment(\.horizontalSizeClass) private var hSizeClass
    #if os(iOS)
    @Environment(\.verticalSizeClass) private var vSizeClass
    #endif

    private var isWide: Bool {
        #if os(macOS)
        return true
        #else
        return hSizeClass == .regular
        #endif
    }

    /// An iPhone held upright — the one width the full header row cannot fit.
    ///
    /// Idiom + vertical size class rather than the horizontal class alone: a
    /// Max/Plus iPhone in landscape reports regular width and takes the wide
    /// three-pane branch, a narrow iPad split reports compact width but has
    /// the height of a tablet, and neither is the 361pt column this decides for.
    /// The horizontal class is required as well (#45): the iPhone Duo's inner
    /// display is a phone idiom with regular height in BOTH orientations, and
    /// without it the wide three-pane layout came up under the phone's header
    /// — no search field, zoom or Timeline.
    private var isPhonePortrait: Bool {
        #if os(iOS)
        return UIDevice.current.userInterfaceIdiom == .phone
            && hSizeClass == .compact && vSizeClass == .regular
        #else
        return false
        #endif
    }

    /// `LL_SHAPES=ellipse,rectangle,square,empty` — Shapes rows lit from launch,
    /// for screenshots.
    private static var initialShapeSelection: Set<ShapeFilter> {
        #if DEBUG
        let raw = ProcessInfo.processInfo.environment["LL_SHAPES"] ?? ""
        return Set(raw.split(separator: ",").compactMap {
            ShapeFilter(rawValue: $0.trimmingCharacters(in: .whitespaces))
        })
        #else
        return []
        #endif
    }

    private var sortKey: ProjectSort {
        ProjectSort(rawValue: sortKeyRaw) ?? .capture
    }

    /// `LL_SELECT=latest|all|multiple|<capture-uuid>[,…]` — selects on appear,
    /// for screenshots: the preview panel is otherwise only reachable by a
    /// click no headless run can make. `latest` is the first tile in the
    /// current sort; `all` selects every visible tile (batch mode, as ⌘A
    /// does); `multiple` enters selection mode with nothing selected (the
    /// tile menu's Select Multiple); a UUID selects that tile, and a comma
    /// list of them a batch. Pair with `LL_TAB=gallery`; `LL_PANEL=presets`
    /// opens the panel's Presets row.
    private func consumeSelectHook() {
        #if DEBUG
        guard selection.isEmpty, !selection.isSelecting,
              let raw = ProcessInfo.processInfo.environment["LL_SELECT"] else { return }
        let visible = sortedIDs
        for token in raw.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            switch token {
            case "all": selection.selectAll(visible)
            case "multiple": selection.isSelecting = true
            case "latest": if let id = visible.first { selection.toggle(id) }
            default:
                if let id = UUID(uuidString: token), visible.contains(id) { selection.toggle(id) }
            }
        }
        #endif
    }

    /// Where the Save to Photos banner sits: over the phone's action bar
    /// while it shows, else clear of the floating tab bar (the Mac's tab
    /// content already stops above its own).
    private var photosBannerInset: CGFloat {
        #if os(macOS)
        return 12
        #else
        let bar = !isWide && selection.showsSelectionHeader && review == nil
        return (bar ? GallerySelectionActions.barHeight : GallerySelectionActions.tabBarClearance) + 8
        #endif
    }

    /// `LL_SAVE_PHOTOS=selection|latest|<uuid>[,<uuid>…][@<seconds>]` —
    /// presses Save to Photos (2 s after the Gallery appears, or that many):
    /// `selection` on what `LL_SELECT` selected, the action bar's press;
    /// `latest` on the first tile; ids on those projects. The log's
    /// `save-photos:` lines, and in DEBUG a `check —` line per asset read
    /// back from Photos, say what happened.
    private func consumeSavePhotosHook() {
        #if DEBUG
        guard let raw = ProcessInfo.processInfo.environment["LL_SAVE_PHOTOS"] else { return }
        let parts = raw.split(separator: "@", maxSplits: 1).map(String.init)
        let delay = parts.count > 1 ? (Double(parts[1]) ?? 2) : 2
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            let ids: [UUID]
            switch parts[0] {
            case "selection": ids = sortedIDs.filter { selection.ids.contains($0) }
            case "latest": ids = Array(sortedIDs.prefix(1))
            default: ids = parts[0].split(separator: ",").compactMap { UUID(uuidString: String($0)) }
            }
            LLog("save-photos: hook — \(ids.count) project(s)")
            model.saveToPhotos(ids.compactMap { model.capture(id: $0) })
        }
        // `LL_SAVE_PHOTOS_ACT=cancel@<s>|retry@<s>[;…]` — the banner's
        // Cancel and Retry, that many seconds after the Gallery appears.
        for step in (ProcessInfo.processInfo.environment["LL_SAVE_PHOTOS_ACT"] ?? "").split(separator: ";") {
            let bits = step.split(separator: "@", maxSplits: 1).map(String.init)
            guard bits.count == 2, let at = Double(bits[1]) else { continue }
            DispatchQueue.main.asyncAfter(deadline: .now() + at) {
                LLog("save-photos: hook — \(bits[0])")
                switch bits[0] {
                case "cancel": model.cancelPhotosSave()
                case "retry": model.retryFailedPhotosSaves()
                default: break
                }
            }
        }
        #endif
    }

    // MARK: Body

    var body: some View {
        NavigationStack(path: $path) {
            ZStack(alignment: .bottom) {
                mainLayout
                    .background(LL.screenBackground)
            }
            // Save to Photos (2026-12-04): the run's banner, the access and
            // space questions, and out of select mode once all is saved.
            .modifier(PhotosSaveHost(
                run: model.photosSave,
                bottomInset: photosBannerInset,
                onCleanFinish: {
                    if selection.showsSelectionHeader {
                        withAnimation(.easeInOut(duration: 0.2)) { selection.clear() }
                    }
                }))
            .sheet(isPresented: Binding(get: { batchClone != nil }, set: { if !$0 { batchClone = nil } })) {
                if let batchClone {
                    DNGArchiveSheet(captures: batchClone, job: batchCloneJob)
                        .environmentObject(model)
                }
            }
            .onAppear { consumeSavePhotosHook() }
            .alert("Couldn't delete",
                   isPresented: Binding(
                       get: { deleteFailure != nil },
                       set: { if !$0 { deleteFailure = nil } }
                   )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(deleteFailure ?? "")
            }
            .alert("Auto rename & tag",
                   isPresented: Binding(
                       get: { reviewNotice != nil },
                       set: { if !$0 { reviewNotice = nil } }
                   )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(reviewNotice ?? "")
            }
            .onAppear { consumeAutoRenameHook() }
            #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            #else
            .navigationTitle(focusedCapture?.displayTitle ?? "Gallery")
            #endif
            .navigationDestination(for: UUID.self) { captureID in
                ProjectDetailView(captureID: captureID)
            }
            // External navigation requests (from Settings or other tabs).
            .onAppear   { consumeDetailRequest(model.requestedProjectDetailID) }
            .onReceive(model.$requestedProjectDetailID) { consumeDetailRequest($0) }
            // The Shapes rows read each project's `shapes.json`; re-check on every visit.
            .onAppear   { model.refreshShapeSummaries() }
            // The PicPlace section's numbers and filters need every
            // project's state: the sweep walks what it has not seen, or what
            // moved, off the main actor (a connected library only).
            .task(id: picplaceConnected) {
                if picplaceConnected { model.startStatusSweep() } else { picplaceFilter = .all }
            }
            .onReceive(model.statusStore.$revision) { statusRevision = $0 }
            // The sync pill in this header opens the same panel as the
            // Projects one: this tab arms the nearby-device server too.
            .armsProjectSharing(model.transferServer, isEnabled: sharingEnabled)
            .onAppear   { consumeSelectHook() }
            .onAppear   { consumeItemHook() }
            .onChange(of: sortedIDs.count) { _, _ in consumeItemHook() }
            #if DEBUG
            .onAppear {
                if let hooked = ListDebugHooks.filter { filter = hooked }
                if let text = ListDebugHooks.queryText { query.text = text }
                if let chips = ListDebugHooks.chips { query.tags = chips }
                // `LL_PICPLACE_FILTER=<onDevice|downloadAvailable|…>` — the
                // sidebar's PicPlace section, pressed from launch.
                if let raw = ProcessInfo.processInfo.environment["LL_PICPLACE_FILTER"],
                   let hooked = PicPlaceFilter(rawValue: raw) { picplaceFilter = hooked }
                // `LL_APPROVED=1` — the sidebar's Approved row, lit from launch.
                if ProcessInfo.processInfo.environment["LL_APPROVED"] == "1" { approvedOnly = true }
                // `LL_SIDEBAR=1` — the phone's library sheet (Library, PicPlace,
                // Tags, Shapes) up from launch, a beat late: a sheet raised in
                // the tab's first pass is dropped on iOS.
                if ProcessInfo.processInfo.environment["LL_SIDEBAR"] == "1", !isWide {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { showSidebarSheet = true }
                }
            }
            .onChange(of: sortedIDs, initial: true) { _, ids in
                ListDebugHooks.dump(screen: "gallery", sort: sortKey.rawValue, ascending: sortAscending, filter: filter, query: query, ids: ids)
            }
            #endif
            // A focused project that leaves the library (deleted here, or
            // from another tab) takes the item view with it — there is no
            // editor left to ask.
            .onChange(of: model.indexRevision) { _, _ in
                if let focus, model.capture(id: focus.captureID) == nil { self.focus = nil }
            }
            // A filter or search that hides a selected tile drops it from the
            // selection, so "N selected" only ever counts what is on screen.
            .onChange(of: sortedIDs) { _, visible in
                selection.keepOnly(visible)
            }
            #if os(macOS)
            .background(WindowReader(window: $hostWindow))
            .onAppear { installKeyboardShortcuts() }
            .onDisappear { removeKeyboardShortcuts() }
            #endif
        }
        // iPhone/compact: sidebar sheet
        .sheet(isPresented: $showSidebarSheet) {
            NavigationStack {
                GallerySidebar(
                    filter: $filter,
                    tagSelection: $query.tags,
                    shapeSelection: $shapeSelection,
                    presentTags: presentTags,
                    approvedOnly: $approvedOnly,
                    approvedCount: approvedCount,
                    // The phone's only Timeline switch since the header glyph
                    // was retired (2026-09-15); the wide layouts keep the button.
                    timelineMode: $timelineMode,
                    picplaceFilter: picplaceConnected ? $picplaceFilter : nil,
                    picplaceCounts: picplaceCounts,
                    picplaceProgress: model.statusStore.sweeping
                )
                .navigationTitle("Library")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showSidebarSheet = false }
                    }
                }
            }
        }
        // iPhone/compact: the batch panel, raised by the selection row's Edit
        .sheet(isPresented: $showBatchSheet) {
            NavigationStack {
                GalleryBatchPanel(captures: batchCaptures, onAutoRename: {
                    // The list takes the grid's place under the sheet, so the
                    // sheet goes first.
                    showBatchSheet = false
                    startAutoRename()
                })
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") { showBatchSheet = false }
                        }
                    }
            }
        }
        #if os(iOS)
        // The editor pager. On its way out the grid lands on the project
        // the swipe ended on — selected and scrolled to — so Back reads as
        // a true back from wherever the person got to.
        .fullScreenCover(item: $pagerRequest) { request in
            EditorPager(
                request: request,
                onMove: { id in
                    selection.select(only: id)
                    scrollTarget = id
                },
                onClose: { outcome in
                    switch outcome {
                    case .back(let landing):
                        if let landing {
                            selection.select(only: landing)
                            scrollTarget = landing
                        } else {
                            selection.deselectAll()
                        }
                    case .newClip(let id):
                        // The flow rises over the tabs once the cover is
                        // down — left up, the cover would hide it.
                        if let capture = model.capture(id: id) {
                            selection.select(only: id)
                            model.openCapture(capture)
                        }
                    }
                })
                .environmentObject(model)
        }
        #endif
    }

    // MARK: Layout

    @ViewBuilder
    private var mainLayout: some View {
        if isWide {
            wideLayout
        } else {
            // Compact: just the grid + header — or the review list with its
            // bar under it, while Auto rename & tag runs over the selection.
            VStack(spacing: 0) {
                galleryHeader
                Divider()
                if let review {
                    AutoRenameReviewList(session: review, compact: true)
                    Divider()
                    AutoRenameReviewPanel(session: review, asBar: true)
                } else {
                    // A plain tap opens the project's editor (the pager);
                    // in selection mode taps toggle, as ever. The project
                    // screen keeps one door: the tile menu's Project details.
                    GalleryGridContent(
                        rows:         sortedRows,
                        approvedAssets: approvedAssets,
                        columnCount:  columnCount,
                        timelineMode: timelineMode,
                        selection:    $selection,
                        scrollTarget: $scrollTarget,
                        onOpen: { open($0) },
                        onEdit: gridEditHandler,
                        onDetails: { path.append($0) },
                        onRefresh: refreshAction,
                        tapOpens: true,
                        onBatchClone: { batchClone = $0 },
                        batchCloneRunning: batchCloneJob.isRunning
                    )
                    // The selection's actions along the bottom (2026-12-04):
                    // an inset, so the grid scrolls clear of them.
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if selection.showsSelectionHeader {
                            GallerySelectionActions(
                                run: model.photosSave,
                                captures: batchCaptures,
                                style: .bar,
                                cloneRunning: batchCloneJob.isRunning,
                                onClone: { batchClone = $0 })
                        }
                    }
                }
            }
        }
    }

    /// The selected projects in the grid's order — what the batch panel
    /// edits and what its preset tiles are previewed on (the first).
    private var batchCaptures: [AppModel.CaptureProject] {
        sortedIDs.filter { selection.ids.contains($0) }.compactMap { model.capture(id: $0) }
    }

    // MARK: Wide layout (grid mode and the item view)

    /// The Gallery's column widths. The pane and the editor's rail share one
    /// width (the rail's 330, `railWidth(in:)` in both editors) so the
    /// right-hand divider never moves between the grid and the item view; the
    /// left column widens from the Library's 200 to the inspector's 330 on
    /// the way in. Set `sidebar` to 330 to try the version where nothing
    /// moves at all.
    private enum GalleryColumns {
        static let sidebar: CGFloat = 200
        static let inspector: CGFloat = 330
        static let pane: CGFloat = 330
    }

    /// The project the item view is showing — `focus` resolved against the
    /// library, nil once it is gone.
    private var focusedCapture: AppModel.CaptureProject? {
        guard let focus else { return nil }
        return model.capture(id: focus.captureID)
    }

    /// One `HStack` for both modes, so the columns swap content in place: the
    /// left column is the Library or the inspector, the rest of the row is
    /// the grid with its pane or the editor with its rail. The filmstrip is
    /// a row under the whole thing, full width.
    private var wideLayout: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if showSidebar {
                    leftColumn
                        .frame(width: focusedCapture == nil
                               ? GalleryColumns.sidebar : GalleryColumns.inspector)
                    Divider()
                }

                if let focus, let capture = focusedCapture {
                    itemColumn(focus: focus, capture: capture)
                        .transition(.opacity)
                } else if paneAtFoot {
                    VStack(spacing: 0) {
                        gridColumn
                        paneDrawer
                    }
                    .transition(.opacity)
                } else {
                    gridColumn
                        .transition(.opacity)
                    paneColumn
                        .transition(.opacity)
                }
            }

            if let focus, focusedCapture != nil {
                Divider()
                GalleryFilmstrip(
                    rows: sortedRows,
                    focusedID: focus.captureID,
                    onSelect: { move(to: $0) })
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        // The space OFFERED, not the content's own size (#45): a frame with
        // both bounds adopts the proposal unconditionally, so a row that
        // overflows cannot read as "wider than tall" and flip the pane into
        // a column that overflows further — seen on the iPhone Duo. iOS
        // only: on the Mac a zero minimum would also drop the window's
        // content-derived minimum size, and `paneAtFoot` is never true there.
        #if os(iOS)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        #endif
        .onGeometryChange(for: CGSize.self) { $0.size } action: { wideLayoutSize = $0 }
    }

    /// Library in grid mode, the project's inspector in the item view — the
    /// preview panel in its `.inspector` dress: what the project is and what
    /// came of it, with the editor doing the rest beside it.
    @ViewBuilder
    private var leftColumn: some View {
        if let capture = focusedCapture {
            GalleryPreviewPanel(
                capture: capture,
                onOpen:    {},
                onNewClip: { model.openCapture(capture) },
                onDelete:  { delete(capture) },
                style: .inspector
            )
            .transition(.opacity)
        } else {
            GallerySidebar(
                filter: $filter,
                tagSelection: $query.tags,
                shapeSelection: $shapeSelection,
                presentTags: presentTags,
                approvedOnly: $approvedOnly,
                approvedCount: approvedCount,
                picplaceFilter: picplaceConnected ? $picplaceFilter : nil,
                picplaceCounts: picplaceCounts,
                picplaceProgress: model.statusStore.sweeping
            )
            .transition(.opacity)
        }
    }

    /// The grid under its header — or, while a review runs, the Auto rename
    /// & tag list in the grid's place, under the same selection header.
    private var gridColumn: some View {
        VStack(spacing: 0) {
            galleryHeader
            Divider()
            #if os(macOS)
            // An import in flight, and what a drop just brought in.
            GalleryImportStrip()
            #endif
            if let review {
                AutoRenameReviewList(session: review)
                    .transition(.opacity)
            } else {
                GalleryGridContent(
                    rows:         sortedRows,
                    approvedAssets: approvedAssets,
                    columnCount:  columnCount,
                    timelineMode: timelineMode,
                    selection:    $selection,
                    scrollTarget: $scrollTarget,
                    onOpen: { open($0) },
                    onEdit: gridEditHandler,
                    onDetails: detailsHandler,
                    onRefresh: refreshAction,
                    onBatchClone: { batchClone = $0 },
                    batchCloneRunning: batchCloneJob.isRunning
                )
                .transition(.opacity)
            }
        }
        #if os(macOS)
        // Photos and videos dragged from the Finder become projects here
        // (GalleryDropImport.swift) — the header and the grid are one target.
        .modifier(GalleryDropTarget(isEnabled: review == nil))
        .onChange(of: model.galleryImportLanding) { _, landing in
            if let landing { showImported(landing) }
        }
        #endif
    }

    #if os(macOS)
    /// A drop's projects, shown where they landed. The grid scrolls to the
    /// first of them; one project alone is selected, so the pane says what
    /// came in — several are not, because a selection of several is batch
    /// mode, and a drop is not a request to edit anything. A filter or a
    /// search that hides everything just dropped is cleared: what was dropped
    /// on the grid ends on the grid.
    private func showImported(_ landing: AppModel.GalleryImportLanding) {
        let ids = landing.captureIDs
        if focus == nil, review == nil, let first = ids.first {
            let visible = Set(sortedIDs)
            if !ids.contains(where: visible.contains) {
                filter = .all
                picplaceFilter = .all
                approvedOnly = false
                shapeSelection = []
                query = .empty
            }
            if ids.count == 1, !selection.showsSelectionHeader {
                selection.select(only: first)
            }
            // A turn late: the grid has to have drawn the tile to scroll to.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { scrollTarget = first }
        }
    }
    #endif

    /// The tile menu's Edit: the item view on the Mac (2026-09-13), the
    /// pager on iOS (2026-09-21).
    private var gridEditHandler: ((UUID) -> Void)? {
        return { id in
            guard let capture = model.capture(id: id) else { return }
            #if os(macOS)
            enterItem(capture, page: .editor)
            #else
            openPager(capture, page: .editor)
            #endif
        }
    }

    /// The tile menu's Project details — the project screen, which on iOS
    /// no longer opens from a tap (2026-09-21) and keeps this one door from
    /// the Gallery. The Mac reaches it from the Projects tab.
    private var detailsHandler: ((UUID) -> Void)? {
        #if os(macOS)
        return nil
        #else
        return { path.append($0) }
        #endif
    }

    /// The pane: the batch panel over more than one project, the preview
    /// panel over exactly one, nothing over none.
    @ViewBuilder
    private var paneColumn: some View {
        if hasPane {
            Divider()
            paneContent()
                .frame(width: GalleryColumns.pane)
        }
    }

    /// The pane as a drawer over the lower half (#45 Screen 3): the wide
    /// layout held upright — the iPhone Duo's inner screen and iPad in
    /// portrait — where a 330 pt column would squeeze the grid. Same content
    /// and doors as the column; only the placement changes, so turning the
    /// device with a project selected moves the pane and keeps the selection.
    @ViewBuilder
    private var paneDrawer: some View {
        if hasPane {
            Divider()
            let height = (wideLayoutSize.height * 0.5).rounded()
            // The picture keeps to the drawer's top 40 %, whole, so the
            // title and Open stand above the tab bar at rest.
            paneContent(pictureMaxHeight: (height * 0.4).rounded())
                .frame(maxWidth: .infinity)
                .frame(height: height)
        }
    }

    /// Whether the selection (or a running review) has a pane to show.
    private var hasPane: Bool {
        review != nil || selection.isBatch
            || selection.single.flatMap { model.capture(id: $0) } != nil
    }

    /// The pane: the review panel while Auto rename & tag runs, the batch
    /// panel over more than one project, the preview panel over exactly one,
    /// nothing over none. Placed by `paneColumn` or `paneDrawer`; the drawer
    /// caps the preview's picture (`pictureMaxHeight`).
    @ViewBuilder
    private func paneContent(pictureMaxHeight: CGFloat? = nil) -> some View {
        if let review {
            AutoRenameReviewPanel(session: review)
        } else if selection.isBatch {
            GalleryBatchPanel(captures: batchCaptures, onAutoRename: startAutoRename)
        } else if let id = selection.single,
                  let capture = model.capture(id: id) {
            GalleryPreviewPanel(
                capture: capture,
                onOpen:    { open(capture.id) },
                onNewClip: { model.openCapture(capture) },
                onDelete:  { delete(capture) },
                pictureMaxHeight: pictureMaxHeight
            )
        }
    }

    /// The pane sits under the grid rather than beside it while the wide
    /// layout is taller than wide — iOS only; a Mac window keeps its column
    /// whatever its shape.
    private var paneAtFoot: Bool {
        #if os(iOS)
        return wideLayoutSize.height > wideLayoutSize.width
        #else
        return false
        #endif
    }

    /// The item view's middle and right: its header where the grid's was,
    /// then the editor — media beside its own rail.
    private func itemColumn(focus: GalleryFocus, capture: AppModel.CaptureProject) -> some View {
        VStack(spacing: 0) {
            itemHeader(capture)
            Divider()
            GalleryItemEditor(
                focus: focus,
                exitRequest: exitRequest,
                onExit: completeItemTransition)
        }
    }

    /// The grid header's row, in the item view: the library toggle keeps its
    /// seat (it now collapses the inspector), Back beside it, the project's
    /// name where "Gallery" was, and its place in the filmstrip trailing.
    private func itemHeader(_ capture: AppModel.CaptureProject) -> some View {
        HStack(spacing: 10) {
            libraryButton

            Button {
                leaveItem()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 12, weight: .semibold))
                    Text("Gallery")
                        .font(.system(size: 13, weight: .medium))
                }
                .foregroundStyle(LL.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.06), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Back to the gallery")

            Spacer(minLength: 0)

            Text(capture.displayTitle)
                .font(.system(size: 16, weight: .bold))
                .lineLimit(1)

            Spacer(minLength: 0)

            if let position = filmstripPosition {
                Text("\(position.index) of \(position.count)")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 52)
    }

    /// "3 of 48": where the focused project sits in the grid's order.
    private var filmstripPosition: (index: Int, count: Int)? {
        guard let focus,
              let index = sortedIDs.firstIndex(of: focus.captureID)
        else { return nil }
        return (index + 1, sortedIDs.count)
    }

    // MARK: Header

    /// Two forms of one header. The full row — library toggle, title, search,
    /// sort, zoom slider, Timeline — is about 691pt wide and has nothing that
    /// collapses, so on an upright iPhone SwiftUI crushed the title to zero
    /// width (it wrapped one glyph per line, which is where the ~180pt blank
    /// band came from) and laid the whole column out wider than the screen,
    /// grid included. iPhone portrait gets the compact row instead.
    @ViewBuilder
    private var galleryHeader: some View {
        if selection.showsSelectionHeader {
            selectionHeader
        } else if isPhonePortrait {
            compactHeader
        } else {
            fullHeader
        }
    }

    // MARK: Selection header

    /// The row that stands in for the header while the Gallery is selecting
    /// (2026-09-13): Done leading, "N selected" as the title, Select All /
    /// Deselect All trailing — and on the phone, where there is no pane, the
    /// Edit button that raises the batch sheet. Search, sort, zoom and
    /// Timeline are not here on purpose: a selection is a set of tiles in
    /// one order, and re-sorting or re-filtering under it would change what
    /// "N selected" means.
    private var selectionHeader: some View {
        let all = sortedIDs
        let allSelected = !all.isEmpty && selection.ids.count == all.count
        return HStack(spacing: 10) {
            Button("Done") {
                // Mid-review, Done is Cancel first: nothing written, then out
                // of selection mode as ever.
                review?.cancel()
                withAnimation(.easeInOut(duration: 0.2)) { selection.clear() }
            }
            .buttonStyle(.plain)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(LL.accent)

            Spacer(minLength: 0)

            Text(selection.ids.isEmpty ? "Select projects" : "\(selection.ids.count) selected")
                .font(.system(size: isPhonePortrait ? 17 : 20, weight: .bold))
                .lineLimit(1)

            Spacer(minLength: 0)

            // The iPad and the Mac carry the selection's actions here; the
            // phone has its bar under the grid (2026-12-04).
            if isWide, review == nil {
                GallerySelectionActions(
                    run: model.photosSave,
                    captures: batchCaptures,
                    style: .header,
                    cloneRunning: batchCloneJob.isRunning,
                    onClone: { batchClone = $0 })
            }

            Button(allSelected ? "Deselect All" : "Select All") {
                if allSelected { selection.deselectAll() } else { selection.selectAll(all) }
            }
            .buttonStyle(.plain)
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(review == nil ? LL.accent : Color.secondary)
            // The review's rows are the selection as it was entered: not a
            // moment to change what "N selected" means under it.
            .disabled(all.isEmpty || review != nil)

            if !isWide {
                Button {
                    showBatchSheet = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(selection.isBatch ? LL.accent : .secondary)
                        .frame(width: 32, height: 32)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
                }
                .buttonStyle(.plain)
                .disabled(!selection.isBatch)
                .accessibilityLabel("Edit selected projects")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, isPhonePortrait ? 12 : 10)
        .frame(minHeight: isPhonePortrait ? 0 : 52)
    }

    /// iPhone portrait: the tab's large title, with the three controls that
    /// earn a seat on a 361pt row opposite it — library (the sheet that holds
    /// the kind and tag filters, and since 2026-09-15 the Timeline switch),
    /// sort, and the sync pill (Steven, 2026-09-15: the Timeline glyph is
    /// retired from this row; the pill takes its seat, and the Library sheet
    /// carries the switch so the remembered mode is never out of reach).
    ///
    /// No search field here by decision (Steven, 2026-09-08): the row is for
    /// filter · order · sync, and search on a phone was costing the whole
    /// header. No zoom slider either — the grid already takes a pinch over
    /// the same 2–6 columns, through the same `gallery.columnCount` key.
    /// Rhythm matches the Projects tab: 34pt title 15pt down and 20pt in,
    /// controls centred 6pt above its baseline like the sharing chip there.
    private var compactHeader: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Gallery")
                .font(.system(size: 34, weight: .bold))
            Spacer(minLength: 8)
            HStack(spacing: 8) {
                libraryButton
                sortControl
                syncChip
            }
            .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 6 }
        }
        .padding(.leading, 20)
        .padding(.trailing, 16)
        .padding(.top, 15)
        .padding(.bottom, 10)
    }

    /// Mac, iPad and iPhone landscape: the single toolbar row. The search
    /// field yields down to 120pt before anything else gives, which is what
    /// keeps a small iPhone's landscape row (an SE has 635pt to work in) from
    /// overflowing the way portrait did.
    ///
    /// Two rows since the sync pill joined (2026-09-15): the full one — search
    /// at its ideal width, sort, the zoom slider, *Timeline* with its label,
    /// the pill — where it fits, else a tighter one with no zoom slider (the
    /// grid takes a pinch over the same columns) and Timeline as its glyph.
    /// An iPad held upright with the sidebar open (a 534pt column) and an
    /// SE in landscape take the second; everything wider takes the first.
    private var fullHeader: some View {
        ViewThatFits(in: .horizontal) {
            fullHeaderRow(tight: false)
            fullHeaderRow(tight: true)
            // #45: the last resort, the tight row without its search field —
            // the iPhone Duo's inner display gives the grid a 400–470 pt
            // column beside the sidebar and pane, which neither row above
            // fits. Chosen by the space, never the device: the phone-portrait
            // header has no search either, by decision (2026-09-08).
            fullHeaderRow(tight: true, search: false)
            // …and without the title, which the lit Gallery tab already
            // says: the Duo held sideways leaves the grid ~340 pt.
            fullHeaderRow(tight: true, search: false, title: false)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func fullHeaderRow(tight: Bool, search: Bool = true, title: Bool = true) -> some View {
        HStack(spacing: 10) {
            libraryButton

            Spacer(minLength: 0)

            if title {
                // One line, so ViewThatFits measures it whole rather than
                // letting a squeezed row wrap it letter by letter.
                Text("Gallery")
                    .font(.system(size: 20, weight: .bold))
                    .lineLimit(1)
                    .fixedSize()
            }

            Spacer(minLength: 0)

            // Search
            if search {
                SceneSearchField(text: $query.text, placeholder: "Search titles, tags, in frame")
                    .frame(minWidth: 120, idealWidth: tight ? 120 : 190, maxWidth: 190)
            }

            // Sort menu
            sortControl

            // Zoom slider
            if !tight {
                HStack(spacing: 4) {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Slider(
                        value: Binding(
                            get: { Double(columnCount) },
                            set: { columnCount = Int($0.rounded()) }
                        ),
                        in: 2...6,
                        step: 1
                    )
                    .frame(width: 80)
                    Image(systemName: "square.grid.3x3")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            // Timeline toggle
            if tight {
                timelineGlyphToggle
            } else {
                Toggle(isOn: $timelineMode) {
                    Label("Timeline", systemImage: "calendar")
                        .font(.system(size: 13))
                        .lineLimit(1)
                        .fixedSize()
                }
                .toggleStyle(.button)
                .tint(LL.accent)
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            // The sync pill, to the right of Timeline (Steven, 2026-09-15):
            // the same one as the Projects header, opening the same panel.
            syncChip
        }
    }

    /// The Timeline toggle as a 32pt square, the library button's twin: accent
    /// glyph while timeline mode is on, secondary while the grid is plain.
    /// The tight full row's Timeline (it was the phone-portrait header's until
    /// the sync pill took that seat, 2026-09-15).
    private var timelineGlyphToggle: some View {
        Button {
            withAnimation(.easeInOut(duration: 0.2)) { timelineMode.toggle() }
        } label: {
            Image(systemName: "calendar")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(timelineMode ? LL.accent : .secondary)
                .frame(width: 32, height: 32)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Timeline")
        .accessibilityValue(timelineMode ? "On" : "Off")
        .accessibilityAddTraits(timelineMode ? .isSelected : [])
    }

    /// A deliberate pull on the grid is "Check PicPlace now" — touch only;
    /// what the check brings, updates or trashes reaches both lists through
    /// the index.
    private var refreshAction: (() async -> Void)? {
        #if os(iOS)
        return { await model.picplace.checkNow() }
        #else
        return nil
        #endif
    }

    /// The Projects header's pill, here too: PicPlace and nearby devices
    /// behind one glyph, over the model's one server.
    private var syncChip: some View {
        ProjectSharingChip(server: model.transferServer, picplace: model.picplace, nearby: model.nearby, isEnabled: $sharingEnabled)
    }

    /// ▤ Library — collapses the sidebar where it is inline, opens it as a
    /// sheet where it is not.
    ///
    /// The accent glyph means "the pane is open" on the wide layout and "the
    /// library is narrowed" on the compact one: `showSidebar` is a Mac pane
    /// state, and reading it on an iPhone lit the button permanently.
    private var libraryButton: some View {
        let isLit = isWide ? showSidebar : (filter != .all || !query.tags.isEmpty || !shapeSelection.isEmpty || picplaceFilter != .all || approvedOnly)
        return Button {
            if isWide {
                withAnimation(.easeInOut(duration: 0.22)) { showSidebar.toggle() }
            } else {
                showSidebarSheet = true
            }
        } label: {
            Image(systemName: "sidebar.left")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(isLit ? LL.accent : .secondary)
                .frame(width: 32, height: 32)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isWide ? (showSidebar ? "Hide library sidebar" : "Show library sidebar") : "Library")
        .accessibilityValue(isWide ? "" : (isLit ? "Filtered" : "All projects"))
    }

    // MARK: Sort control

    private var sortControl: some View {
        HStack(spacing: 4) {
            Menu {
                Picker("Sort by", selection: $sortKeyRaw) {
                    ForEach(ProjectSort.allCases) { key in
                        Text(key.label).tag(key.rawValue)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(sortKey.label)
                        .font(.system(size: 13, weight: .medium))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(LL.accent)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.06), in: Capsule())
            }
            .menuStyle(.borderlessButton)
            .fixedSize()

            Button {
                sortAscending.toggle()
            } label: {
                Image(systemName: sortAscending ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(LL.accent)
                    .frame(width: 28, height: 28)
                    .background(Color.primary.opacity(0.06), in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(sortAscending ? "Ascending" : "Descending")
        }
    }

    // MARK: Data pipeline

    /// The grid's whole question, for the index (M2): the Gallery never
    /// lists scans, and its sidebar's Shapes rows ride along.
    private var listQuery: ProjectListQuery {
        ProjectListQuery(sort: sortKey, ascending: sortAscending, filter: filter, query: query,
                         listsScans: false, shapes: shapeSelection, approved: approvedOnly)
    }

    /// The Approved view's tiles: every approved output of the projects the
    /// grid's question leaves, in the grid's order — nil while the row is
    /// not lit, and the grid draws projects.
    private var approvedAssets: [ApprovedAsset]? {
        guard approvedOnly else { return nil }
        return sortedRows.flatMap { row in
            model.capture(id: row.id).map { model.approvedAssets(for: $0) } ?? []
        }
    }

    /// The Approved row's number: the approved outputs lighting it shows,
    /// under the kind, the tags, the words and the shapes.
    private var approvedCount: Int {
        model.approvedTotal(for: listQuery)
    }

    /// The library after filtering by type, search and the sidebar's Shapes
    /// rows — the index's rows, in the grid's order (M2; a library with no
    /// index shows nothing, M3). A tile reads its own record.
    private var sortedRows: [LibraryIndex.ProjectRow] {
        guard picplaceConnected, picplaceFilter != .all else { return model.listRows(for: listQuery) ?? [] }
        return model.listRows(for: listQuery, picplace: picplaceFilter, revision: statusRevision) ?? []
    }

    /// The library is connected to PicPlace: the sidebar's PicPlace section
    /// shows, and its filter narrows the grid (a standalone device has
    /// neither — the brief).
    private var picplaceConnected: Bool { model.picplace.binding != nil }

    /// The section's numbers, over what the kind, tags, words and shapes
    /// leave.
    private var picplaceCounts: [PicPlaceFilter: Int] {
        guard picplaceConnected else { return [:] }
        return model.picplaceCounts(for: listQuery, revision: statusRevision)
    }

    /// The ids as drawn.
    private var sortedIDs: [UUID] { sortedRows.map(\.id) }

    /// The chips the sidebar offers: the tags among what the grid shows.
    private var presentTags: [String] {
        model.tagChips(for: listQuery) ?? []
    }

    // MARK: Actions

    private func delete(_ capture: AppModel.CaptureProject) {
        do {
            try withAnimation { try model.deleteCapture(capture) }
            selection.remove(capture.id)
            if focus?.captureID == capture.id { focus = nil }
        } catch {
            deleteFailure = error.localizedDescription
        }
    }

    /// Open — a double-click, the panel's Open, ⏎, the tile menu, and on
    /// iOS a plain tap: the item view on the Mac, the pager on iOS — for
    /// every project, a preview-only one included, which opens on the
    /// editor's preview page (2026-09-25: it went to the project screen, a
    /// second UI for the same project).
    private func open(_ id: UUID) {
        guard let capture = model.capture(id: id) else { return }
        #if os(macOS)
        if enterItem(capture, page: .editor) { return }
        #else
        if openPager(capture, page: .editor) { return }
        #endif
        path.append(id)
    }

    #if os(iOS)
    /// Opens the pager on `capture`, over the grid's current result set —
    /// any project: one whose picture is not here pages as the editor's
    /// preview page.
    @discardableResult
    private func openPager(_ capture: AppModel.CaptureProject, page: RailTab) -> Bool {
        selection.select(only: capture.id)
        scrollTarget = capture.id
        var startsClear = false
        #if DEBUG
        startsClear = ProcessInfo.processInfo.environment["LL_CLEAR"] == "1"
        #endif
        pagerRequest = EditorPagerRequest(
            ids: sortedIDs, current: capture.id, page: page, startsClear: startsClear)
        return true
    }
    #endif

    // MARK: Auto rename & tag

    /// The batch panel's action over more than one project: the review list
    /// in the grid's place. Refused above the cap with a line that names it.
    private func startAutoRename() {
        guard review == nil else { return }
        let captures = batchCaptures
        guard captures.count > 1 else { return }
        guard captures.count <= AutoRenameReviewSession.selectionCap else {
            reviewNotice = "Auto rename & tag reviews up to \(AutoRenameReviewSession.selectionCap) projects at a time. \(captures.count) are selected — narrow the selection and try again."
            return
        }
        let session = AutoRenameReviewSession(captures: captures, model: model)
        session.onFinish = { outcome in
            withAnimation(.easeInOut(duration: 0.25)) { review = nil }
            if case .allFailed(let message) = outcome { reviewNotice = message }
        }
        withAnimation(.easeInOut(duration: 0.25)) { review = session }
        #if DEBUG
        if ProcessInfo.processInfo.environment["LL_AUTORENAME"] == "demo" {
            session.stageDemo()
            return
        }
        #endif
        session.start()
    }

    /// `LL_AUTORENAME=1|demo` — with `LL_SELECT=<uuid>,<uuid>[,…]` (or
    /// `all`), enters the review list from launch: `1` runs the real
    /// engine, `demo` stages the three drawn row states without a model.
    /// Pair with `LL_TAB=gallery`.
    private func consumeAutoRenameHook() {
        #if DEBUG
        guard review == nil, let raw = ProcessInfo.processInfo.environment["LL_AUTORENAME"],
              raw != "0" else { return }
        // The selection hook runs in the same appear pass; give it the turn.
        DispatchQueue.main.async { startAutoRename() }
        #endif
    }

    // MARK: Item view

    /// Enters the item view on `capture`, the editor on `page` — or its
    /// preview page when the picture is not on this Mac. The tile is
    /// selected too, so the grid is on it on the way back.
    @discardableResult
    private func enterItem(_ capture: AppModel.CaptureProject, page: RailTab) -> Bool {
        guard let request = model.stageEditor(for: capture, page: page, allowsPreview: true) else { return false }
        selection.select(only: capture.id)
        scrollTarget = capture.id
        withAnimation(.easeInOut(duration: 0.25)) {
            focus = GalleryFocus(request: request, page: page)
        }
        EditorLookAheadRunner.warm(around: capture.id, in: sortedIDs, direction: 1, model: model)
        return true
    }

    /// Back: through the editor's own exit, so its writes land.
    private func leaveItem() {
        guard focus != nil else { return }
        itemTransition = .back
        exitRequest = EditorExitRequest()
    }

    /// The filmstrip (or an arrow): the current editor leaves — writes made,
    /// no offer in the way — and the next project's editor takes its place.
    /// The page carries over where the next editor has it; a video has no
    /// Masks page, so that one falls back to Editor.
    private func move(to id: UUID) {
        guard let focus, id != focus.captureID, itemTransition == nil,
              sortedIDs.contains(id), let capture = model.capture(id: id) else { return }
        let page: RailTab = (capture.kind == .video && focus.page == .masks) ? .editor : focus.page
        // A preview walks like any other project (it stalled the filmstrip
        // and ←/→ until 2026-09-25).
        guard let request = model.stageEditor(for: capture, page: page, allowsPreview: true) else { return }
        // Timed like the phone's page turns (`PageTurnTrace`): the editor
        // closes the trace when its picture is up.
        PageTurnTrace.begin(capture.displayTitle)
        itemTransition = .move(GalleryFocus(request: request, page: page))
        exitRequest = EditorExitRequest()
    }

    /// ← / → in the item view: the neighbour in the grid's order.
    private func step(_ delta: Int) {
        guard let focus,
              let index = sortedIDs.firstIndex(of: focus.captureID)
        else { return }
        let next = index + delta
        guard sortedIDs.indices.contains(next) else { return }
        move(to: sortedIDs[next])
    }

    /// The editor has left. Go where the transition said.
    private func completeItemTransition() {
        let transition = itemTransition
        itemTransition = nil
        exitRequest = nil
        switch transition {
        case .move(let next):
            PageTurnTrace.mark("exit")
            // The way the walk went: its side is made first.
            let from = focus.flatMap { sortedIDs.firstIndex(of: $0.captureID) }
            let to = sortedIDs.firstIndex(of: next.captureID)
            let direction = (from.flatMap { f in to.map { $0 - f } } ?? 1) >= 0 ? 1 : -1
            selection.select(only: next.captureID)
            scrollTarget = next.captureID
            withAnimation(.easeInOut(duration: 0.2)) { focus = next }
            EditorLookAheadRunner.warm(around: next.captureID, in: sortedIDs, direction: direction, model: model)
        case .back, nil:
            withAnimation(.easeInOut(duration: 0.25)) { focus = nil }
        }
    }

    /// `LL_ITEM=latest|<capture-uuid>[:editor|text|frames|masks]` — the item
    /// view (Mac) or the pager (iOS) open from launch, for screenshots.
    /// `latest` is the first tile in the current sort. Pair with
    /// `LL_TAB=gallery`; on iOS `LL_CLEAR=1` opens it in clear preview and
    /// `LL_PAGE=next|previous[@<seconds>]` turns one page without a finger.
    private func consumeItemHook() {
        #if DEBUG
        // Once: on iOS a cover's dismissal re-appears the grid, and the
        // hook would open the pager again after every Back.
        guard !itemHookConsumed, let raw = ProcessInfo.processInfo.environment["LL_ITEM"] else { return }
        // The grid's rows arrive a beat after the tab (the library walk):
        // a hook that fired on the empty grid was spent without opening
        // anything (2026-10-03). Wait for the rows.
        guard !sortedIDs.isEmpty else { return }
        itemHookConsumed = true
        #if os(macOS)
        guard focus == nil else { return }
        #else
        guard pagerRequest == nil else { return }
        #endif
        let parts = raw.split(separator: ":", maxSplits: 1).map(String.init)
        let page = parts.count > 1 ? (RailTab(hook: parts[1]) ?? .editor) : .editor
        let capture: AppModel.CaptureProject?
        if parts[0] == "latest" {
            capture = sortedIDs.first.flatMap { model.capture(id: $0) }
        } else {
            capture = UUID(uuidString: parts[0]).flatMap { id in sortedIDs.contains(id) ? model.capture(id: id) : nil }
        }
        guard let capture else { LLog("LL_ITEM: \(parts[0]) is not in the grid (\(sortedIDs.count) rows)"); return }
        LLog("LL_ITEM: opening \(capture.displayTitle) on \(page.rawValue)")
        #if os(macOS)
        if !enterItem(capture, page: page) { LLog("LL_ITEM: the editor could not be staged for \(capture.displayTitle)") }
        #else
        // A cover raised in the same pass as the tab's appearance is
        // dropped on iOS (see `LL_SYNC_PANEL`); give the screen the turn.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            openPager(capture, page: page)
        }
        #endif
        #endif
    }

    #if os(macOS)
    /// The Gallery's keyboard (2026-09-13): ⌘A selects every tile the sidebar
    /// and the search field leave visible, ⌘D selects none, the arrows move
    /// the selection to the neighbouring tile (⇧ grows the run by it instead),
    /// and 0–5 set the star rating on every selected project — 0 clears it.
    /// A local key monitor rather than `keyboardShortcut` buttons, because
    /// those would take ⌘A and the digits away from a focused text field
    /// (the search field, a metadata row); this steps aside while the first
    /// responder is text, and answers only in the window the Gallery is in —
    /// an editor window's keys are not this one.
    private func installKeyboardShortcuts() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard let window = event.window,
                  !(window.firstResponder is NSTextView) else { return event }
            // The arrows report `.numericPad` and `.function` on a real
            // keyboard (AppKit counts them as keypad and function keys), and
            // neither is a modifier anyone holds — drop them so a plain arrow
            // reads as plain.
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                .subtracting([.numericPad, .function])
            let key = event.charactersIgnoringModifiers ?? ""
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard window === hostWindow else { return false }
                // The item view: ← → walk the filmstrip, ⎋ leaves. The rest
                // of the Gallery's keys are the grid's.
                if focus != nil {
                    guard flags.isEmpty else { return false }
                    if event.keyCode == 53 { leaveItem(); return true }   // ⎋
                    switch Self.arrow(for: event) {
                    case .left?:  step(-1); return true
                    case .right?: step(1);  return true
                    default: return false
                    }
                }
                // ⌘Z / ⇧⌘Z: Auto rename & tag's writes register on the
                // window's undo manager (one action per accept or Apply all),
                // and the Edit menu's Undo does not reach it — nothing in a
                // SwiftUI window's responder chain answers `undo:` unless a
                // text field is being edited (measured 2026-09-16) — so the
                // Gallery answers the keys itself, for its own actions only.
                if flags.subtracting(.shift) == .command, key == "z",
                   let manager = window.undoManager {
                    let redo = flags.contains(.shift)
                    let name = redo ? manager.redoActionName : manager.undoActionName
                    guard name.hasPrefix("Auto rename & tag"), redo ? manager.canRedo : manager.canUndo else { return false }
                    if redo { manager.redo() } else { manager.undo() }
                    return true
                }
                // The review list: ⎋ cancels it (nothing written); the
                // grid's keys are not its own.
                if let review {
                    if flags.isEmpty, event.keyCode == 53 { review.cancel(); return true }
                    return false
                }
                // ⏎ on one selected tile opens it.
                if flags.isEmpty, event.keyCode == 36 || event.keyCode == 76,
                   !selection.isSelecting, let id = selection.single {
                    open(id)
                    return true
                }
                if flags == .command, key == "a" {
                    selection.selectAll(sortedIDs)
                    return true
                }
                if flags == .command, key == "d" {
                    selection.deselectAll()
                    return true
                }
                if let arrow = Self.arrow(for: event), flags.subtracting(.shift).isEmpty {
                    moveSelection(arrow, extending: flags.contains(.shift))
                    return true
                }
                if flags.isEmpty, key.count == 1, let digit = Int(key), (0...5).contains(digit),
                   !selection.isEmpty {
                    rateSelection(digit)
                    return true
                }
                return false
            }
            return handled ? nil : event
        }
    }

    /// By key code first: the arrows' codes are the same on every layout,
    /// and a posted event (the run skill's `hid key right`) carries the code
    /// but not always the function-key character `specialKey` is read from.
    private static func arrow(for event: NSEvent) -> GalleryArrow? {
        switch event.keyCode {
        case 123: return .left
        case 124: return .right
        case 126: return .up
        case 125: return .down
        default: break
        }
        switch event.specialKey {
        case .leftArrow?: return .left
        case .rightArrow?: return .right
        case .upArrow?: return .up
        case .downArrow?: return .down
        default: return nil
        }
    }

    /// The grid as rows, the way it is drawn — the standard grid by its
    /// column count, the timeline by its day groups five across.
    private var gridRows: [[UUID]] {
        if timelineMode {
            return timelineGroups(sortedRows).flatMap {
                GallerySelection.rows($0.rows.map(\.id), columns: timelineColumnCount)
            }
        }
        return GallerySelection.rows(sortedIDs, columns: max(2, columnCount))
    }

    /// An arrow: from the anchor (or the first tile, with nothing selected)
    /// to its neighbour, selecting that alone — or, with ⇧, adding it.
    private func moveSelection(_ arrow: GalleryArrow, extending: Bool) {
        let rows = gridRows
        guard let first = rows.first?.first else { return }
        let from = selection.anchor ?? selection.ids.first
        let target: UUID
        if let from, let next = GallerySelection.neighbour(of: from, in: rows, arrow) {
            target = next
        } else if from == nil {
            target = first
        } else {
            return
        }
        if extending { selection.add(target) } else { selection.select(only: target) }
        scrollTarget = target
    }

    /// 1–5 stars on every selected project, 0 none — the same write the
    /// panels' star rows make, project scope.
    private func rateSelection(_ stars: Int) {
        for capture in batchCaptures {
            model.setMetadata(.integer(stars), for: .rating, on: capture, scope: .project)
        }
    }

    private func removeKeyboardShortcuts() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }
    #endif

    private func consumeDetailRequest(_ requested: UUID?) {
        guard let requested else { return }
        guard model.capture(id: requested) != nil else { return }
        path = [requested]
        DispatchQueue.main.async {
            if model.requestedProjectDetailID == requested {
                model.requestedProjectDetailID = nil
            }
        }
    }
}

#if os(macOS)
/// Hands the NSWindow a SwiftUI view ends up in to its owner — the ⌘A monitor
/// needs to know which window's events are its own.
private struct WindowReader: NSViewRepresentable {
    @Binding var window: NSWindow?

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { window = view.window }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        if window !== view.window { DispatchQueue.main.async { window = view.window } }
    }
}
#endif
