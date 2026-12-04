import AVFoundation
import SwiftUI
import LetsLapseKit

/// The management layer the old app was missing: play the original, make new
/// versions, rename, see per-project storage, and delete safely.
struct ProjectDetailView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    let captureID: UUID

    /// What the fullscreen player is showing. Every in-app playback path on this
    /// screen — the hero's play button, a source clip row, a version row — goes
    /// through it.
    @State private var fullscreenMedia: FullscreenMediaRequest?
    /// The photo opened in the grading viewer (iOS sheet only — on macOS the
    /// viewer opens as its own window). Separate from `fullscreenMedia` because
    /// the viewer is the grading *editor*, not playback.
    @State private var gradingPhoto: GradingPhoto?
    @State private var isRenaming = false
    /// The tag editor, raised by the management card's **Tags** row.
    @State private var isEditingTags = false
    /// On-device naming: the run in flight and the proposal it produced.
    @StateObject private var autoName = AutoNameController()
    @ObservedObject private var models = ModelManager.shared

    private struct GradingPhoto: Identifiable {
        let url: URL
        var id: String { url.path }
    }
    /// The movie opened in the video editor (iOS sheet only — on macOS the
    /// editor opens as its own window, like the photo editor).
    @State private var editingVideo: GradingPhoto?
    @State private var renameText = ""
    @State private var confirmingProjectDelete = false
    @State private var versionPendingDelete: AppModel.BlendProject?
    @State private var deletionFailure: String?
    /// Read off the model rather than held here. An export owns the disk for
    /// minutes and a project-transfer server on the same device has to know
    /// about it — view-local `@State` was invisible to everything outside this
    /// screen, which is precisely the problem `LibraryActivity` exists to fix.
    private var isExportingArchive: Bool {
        guard let capture else { return false }
        return model.activeLibraryActivities.contains(.exportingArchive(capture.id))
    }
    /// See `App/ProjectArchiveShare.swift` — the produced `.lapse` and its sheet
    /// are shared with `ScanDetailView`.
    @State private var exportedArchive: ExportedArchive?
    @State private var exportFailure: String?
    @State private var storageBytes: Int64?
    @State private var confirmingPurge = false
    @State private var isPurging = false
    @State private var isRotating = false
    @State private var rotateFailure: String?
    /// A control tapped while what it needs is on PicPlace (FetchPrompt.swift).
    @State private var fetchRequest: FetchPromptRequest?
    @State private var isBrowsingOriginals = false
    /// The editor's preview page over a project whose picture is on
    /// PicPlace (iOS; a window on the Mac).
    @State private var previewPage: GradingPhoto?
    /// The framing review, presented as a sheet on iOS (a window on macOS —
    /// `FramingReviewWindowRequest`).
    @State private var framingReviewRequest: FramingReviewRequest?
    @ObservedObject private var framingStore = FramingReviewStore.shared
    /// Denoise, Remove crowd, Brighten and the stabilised long exposure —
    /// one job at a time, with progress in the row that started it.
    @ObservedObject private var stackJobs = StackJobStore.shared
    /// Field notes: the project's saved notes (newest first), the "+ Field
    /// note" flow sheet, inline audio playback, and the per-note delete
    /// confirmation.
    @State private var fieldNotes: [FieldNote] = []
    @State private var showFieldNoteFlow = false
    @StateObject private var notePlayer = FieldNotePlayer()
    @State private var showingDNGArchive = false
    @StateObject private var dngArchive = DNGArchiveJob()
    @State private var fieldNoteToDelete: FieldNote?
    /// Save-to-Photos progress, tracked separately for the photo asset and
    /// the originals row so one export doesn't repaint the other.
    private enum AssetSaveState: Equatable {
        case idle, saving, saved, failed(String)
    }
    @State private var photoSaveState: AssetSaveState = .idle
    @State private var originalsSaveState: AssetSaveState = .idle
    /// Collection confirmations ("Added to City set", refusals, creations).
    @State private var collectionToast: String?
    /// True while the hero's resize handle is being dragged, so the scroll
    /// view under it holds still (see `content(for:)`).
    @State private var isResizingHero = false
    /// The BLENDED CLIPS list's tick-chip filter — Blends/Slices/Image/Video,
    /// all ticked by default. Session-local: resets when the screen is
    /// re-opened, same as a search field would.
    @State private var blendFilter = BlendListFilter()

    private var capture: AppModel.CaptureProject? {
        model.capture(id: captureID)
    }

    var body: some View {
        Group {
            if let capture {
                content(for: capture)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "questionmark.folder")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("Project not found")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(LL.screenBackground)
            }
        }
        .fullscreenMedia($fullscreenMedia, model: model)
        .llToast($collectionToast)
        #if os(iOS)
        // Covers, not sheets: an editor wants the whole screen, and a page
        // sheet's card inset was costing the asset height on a phone.
        // macOS has no cover — `previewGradedPhoto` opens the viewer in its own
        // resizable window instead (see the scene in `LetsLapseApp`).
        .fullScreenCover(item: $gradingPhoto) { photo in
            PhotoViewerView(captureID: captureID, url: photo.url)
                .environmentObject(model)
        }
        .fullScreenCover(item: $editingVideo) { video in
            VideoEditorView(captureID: captureID, url: video.url)
                .environmentObject(model)
        }
        .fullScreenCover(item: $previewPage) { _ in
            EditorPreviewPage(captureID: captureID)
                .environmentObject(model)
        }
        #endif
        #if DEBUG
        // `LL_EDITOR=latest` (routed here by ContentView's hook): open the
        // grading editor on this project's first frame without a tap — the
        // perf bench and the screenshot hook for a screen that is otherwise
        // behind a button.
        .task {
            guard ProcessInfo.processInfo.environment["LL_EDITOR"] == "latest",
                  gradingPhoto == nil, let capture,
                  capture.kind == .photos, !capture.isPhotoCapture,
                  let url = model.sourceFrameURLs(for: capture).first else { return }
            // Let the detail screen settle before the cover slides over it.
            try? await Task.sleep(for: .milliseconds(600))
            previewGradedPhoto(capture, url: url)
        }
        #endif
        // The Auto rename & tag sheet and its failure alert — the presentation the Gallery's
        // preview panel shares (AutoNameSheet.swift).
        .autoNamePresentation(autoName, captureID: captureID)
        .sheet(isPresented: $isEditingTags) {
            if let capture {
                TagPickerSheet(tags: tagsBinding(for: capture), libraryTags: model.libraryTags)
            }
        }
        // No noun on the menu items or these dialogs — a menu opened inside a
        // project is already saying which project it acts on. The *destructive*
        // confirmation keeps its noun, because "Delete project?" and "Delete
        // blended clip 2?" are the two alerts this screen can raise and the
        // difference between them is the whole point of asking.
        .alert("Rename", isPresented: $isRenaming) {
            TextField("Project name", text: $renameText)
            Button("Save") {
                if let capture {
                    model.renameProject(capture, to: renameText)
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Delete project?", isPresented: $confirmingProjectDelete) {
            Button("Delete", role: .destructive) { deleteProject() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(deleteProjectMessage)
        }
        .alert(item: $versionPendingDelete) { blend in
            Alert(
                title: Text(blend.stack.map { "Delete this \($0.kind.title.lowercased())?" }
                            ?? "Delete blended clip \(model.versionNumber(for: blend))?"),
                message: Text(deleteVersionMessage(blend)),
                primaryButton: .destructive(Text("Delete")) { delete(blend) },
                secondaryButton: .cancel()
            )
        }
        .alert(
            "Couldn't delete",
            isPresented: Binding(
                get: { deletionFailure != nil },
                set: { if !$0 { deletionFailure = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(deletionFailure ?? "")
        }
        .alert(
            "Couldn't share project",
            isPresented: Binding(
                get: { exportFailure != nil },
                set: { if !$0 { exportFailure = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(exportFailure ?? "")
        }
        .fetchPrompt($fetchRequest)
        .alert(
            "Couldn't rotate",
            isPresented: Binding(
                get: { rotateFailure != nil },
                set: { if !$0 { rotateFailure = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("\(rotateFailure ?? "") Some files may already be rotated — tapping Rotate again completes the pass once the problem is fixed.")
        }
        .exportedArchiveSheet($exportedArchive)
        .alert("Convert all ProRes to H.264?", isPresented: $confirmingPurge) {
            Button("Convert & delete originals", role: .destructive) { purgeProRes() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every ProRes clip is re-encoded to H.264 and the ProRes original is deleted to reclaim space. This can't be undone.")
        }
        .sheet(isPresented: $isBrowsingOriginals) {
            if let capture {
                CapturePhotoGrid(
                    title: capture.displayTitle,
                    urls: model.sourceFrameURLs(for: capture),
                    captureID: capture.id
                )
                #if os(macOS)
                .frame(minWidth: 520, minHeight: 480)
                #endif
            }
        }
        .sheet(isPresented: $showingDNGArchive) {
            if let capture {
                DNGArchiveSheet(capture: capture, job: dngArchive) { clone in
                    model.openCapture(clone)
                }
                .environmentObject(model)
            }
        }
        .sheet(isPresented: $showFieldNoteFlow) {
            if let capture {
                FieldNoteFlowView(
                    capture: capture,
                    onClose: { showFieldNoteFlow = false },
                    onSaved: { fieldNotes = model.fieldNotes(for: capture) }
                )
                #if os(macOS)
                .frame(minWidth: 520, minHeight: 480)
                #endif
            }
        }
        .confirmationDialog(
            "Delete this field note?",
            isPresented: Binding(
                get: { fieldNoteToDelete != nil },
                set: { if !$0 { fieldNoteToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete note", role: .destructive) {
                guard let note = fieldNoteToDelete, let capture else { return }
                if notePlayer.playingNoteID == note.id { notePlayer.stop() }
                model.deleteFieldNote(note, from: capture)
                fieldNotes = model.fieldNotes(for: capture)
            }
            Button("Cancel", role: .cancel) { fieldNoteToDelete = nil }
        }
        .task(id: storageToken) {
            guard let capture else { return }
            if let bytes = await model.storageBytes(for: capture) {
                storageBytes = bytes
            }
            fieldNotes = model.fieldNotes(for: capture)
        }
        .onDisappear { notePlayer.stop() }
        #if DEBUG
        // `LL_VIEWER=1` opens the editor straight away and
        // `LL_VIEWER=expanded` opens it with the preview dragged down to its
        // floor, so both states can be screenshot-verified against their SVG
        // without tap automation — the same trick as the other LL_* hooks in
        // LetsLapseApp. Routes by kind: a movie opens the video editor, a photo
        // capture or an interval shoot's first frame opens the photo editor.
        .task {
            let hook = ProcessInfo.processInfo.environment["LL_VIEWER"]
            guard hook == "1" || hook == "expanded", let capture else { return }
            if capture.kind == .video {
                guard let url = model.sourceClipURLs(for: capture).first else { return }
                editVideo(capture, url: url)
            } else if capture.kind == .photos {
                guard let url = capture.isPhotoCapture
                    ? model.heroImageURL(for: capture)
                    : model.sourceFrameURLs(for: capture).first else { return }
                previewGradedPhoto(capture, url: url)
            }
        }
        #endif
    }

    /// Recompute storage whenever versions or per-clip encodings change.
    private var storageToken: Int {
        var hasher = Hasher()
        hasher.combine(capture.map { model.blends(for: $0).count } ?? 0)
        if let capture {
            hasher.combine(capture.sourceFileNames.count)
            hasher.combine(capture.clipEncodings?.count ?? 0)
            for list in (capture.clipEncodings ?? [:]).values {
                hasher.combine(list.count)
            }
        }
        return hasher.finalize()
    }

    // MARK: - Content

    /// The screen's two shapes, chosen by the width the window actually has
    /// rather than by which device it is — the same rule the editors use, and
    /// the same one a responsive web page would.
    ///
    /// Past `twoColumnWidth` the hero takes a column of its own with the
    /// presets, the blended clips and the actions beside it, and the source
    /// material sits beside the management card underneath. Below it — every
    /// iPhone, an iPad in portrait or Split View, a narrowed Mac window — the
    /// same sections stack in one column, in the same order.
    private struct DetailLayout {
        var container: CGSize

        /// Two columns have to leave a hero worth looking at *and* a readable
        /// list beside it. The number sits between the two widths that matter:
        /// iPad portrait (834pt) stays single-column deliberately — split
        /// there, neither column earns its width — while the Mac window's own
        /// default (900pt) opens in two.
        private let twoColumnWidth: CGFloat = 860
        let horizontalPadding: CGFloat = 16
        let columnSpacing: CGFloat = 18

        var isWide: Bool { container.width >= twoColumnWidth }

        var contentWidth: CGFloat { max(0, container.width - horizontalPadding * 2) }

        /// The hero's column: a little over half the page, capped so a very
        /// wide Mac window grows the list rather than the picture.
        var heroColumnWidth: CGFloat {
            guard isWide else { return contentWidth }
            return min(((contentWidth - columnSpacing) * 0.54).rounded(), 620)
        }

        /// The box the hero may fill — its column's width by the tallest it may
        /// ever be.
        ///
        /// The share of the height is lower than the editors' 0.8: this screen
        /// leads with the picture but is not *about* the picture, and the clips
        /// and actions under it have to be reachable without a scroll. Two
        /// columns take a hard ceiling on top of the share, because the only
        /// asset that can reach it is a portrait one — 60% of a 13-inch iPad in
        /// portrait is a 766pt-tall hero with an empty column beside it.
        var heroBox: CGSize {
            let share = (container.height * (isWide ? 0.60 : 0.46)).rounded()
            return CGSize(
                width: heroColumnWidth,
                height: isWide ? min(share, 560) : share)
        }

        /// How far the handle may shrink the hero, as a share of that box. The
        /// travel is worth having — a third of the screen back for the list —
        /// without letting a portrait asset become a postage stamp.
        var heroFloorFraction: CGFloat { 0.45 }
    }

    private func content(for capture: AppModel.CaptureProject) -> some View {
        GeometryReader { proxy in
            let layout = DetailLayout(container: proxy.size)
            ScrollViewReader { scroller in
            ScrollView {
                VStack(spacing: 14) {
                    // A blend that was paused and left for later — Resume
                    // Later, or Later on the launch offer — waits here.
                    if let job = model.pendingBlendJob(for: capture.id) {
                        BlendJobCard(job: job)
                    }
                    // A Scanner shoot is a set of frames for export, not
                    // material for a blend, so it gets its own body — leading
                    // with the frames and with Export, and keeping the blend
                    // path as one secondary button. Everything around it
                    // (title, the toolbar's rename/share/delete, the management
                    // card) is the same screen, because a Scanner set is still
                    // a project.
                    if model.isScannerProject(capture) {
                        ScannerProjectSections(capture: capture) {
                            model.openCapture(capture)
                        }
                        PicPlaceStatusCard(picplace: model.picplace, captureID: capture.id)
                        managementCard(for: capture)
                    } else if layout.isWide {
                        wideBody(for: capture, layout: layout)
                    } else {
                        narrowBody(for: capture, layout: layout)
                    }
                }
                .padding(.horizontal, layout.horizontalPadding)
                .padding(.top, 8)
                #if os(iOS)
                // Clearance for the floating tab bar, so the Delete row stays
                // visible and tappable at the end of the scroll.
                .padding(.bottom, 96)
                #else
                .padding(.bottom, 24)
                #endif
            }
            // Resizing the hero is a vertical drag inside a vertical scroll
            // view. The handle wins the gesture on touch-down, and the scroll
            // then holds still for the length of it rather than racing it for
            // the same pixels.
            .scrollDisabled(isResizingHero)
            #if DEBUG
            // `LL_SCROLL=picplace` lands the screen on its PICPLACE card, below
            // the fold on a phone — how a headless screenshot reaches the free
            // up space rows (2026-09-23) without a finger.
            .onAppear {
                // `LL_SCROLL=burst` lands on the Burst frames / Originals
                // section instead (docs/burst-stacking.md › In the app).
                let target: String
                switch ProcessInfo.processInfo.environment["LL_SCROLL"] {
                case "picplace": target = Self.picplaceAnchor
                case "burst", "originals": target = Self.originalsAnchor
                default: return
                }
                for delay in [0.8, 3.0] {
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { scroller.scrollTo(target, anchor: .top) }
                }
            }
            #endif
            }
        }
        .background(LL.screenBackground)
        .navigationTitle(capture.displayTitle)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button {
                        startRename(capture)
                    } label: {
                        Label("Rename", systemImage: "pencil")
                    }
                    Button {
                        startAutoName(capture)
                    } label: {
                        Label("Auto rename & tag", systemImage: "sparkles")
                    }
                    .disabled(!models.isReady || autoName.isRunning)
                    Button {
                        rotateProject()
                    } label: {
                        Label("Rotate 90°", systemImage: "rotate.right")
                    }
                    .disabled(isRotating || isPurging)
                    #if os(iOS)
                    if capture.kind == .video {
                        Button {
                            confirmingPurge = true
                        } label: {
                            Label("Convert ProRes → H.264, delete originals", systemImage: "arrow.down.circle")
                        }
                        .disabled(isPurging || isRotating)
                    }
                    #endif
                    Button {
                        // A `.lapse` carries every file: the originals and the
                        // blends must be here (it ended on an alert).
                        ask(.exportProject, "Sharing the project", for: capture) { exportArchive(capture) }
                    } label: {
                        Label("Share project", systemImage: "square.and.arrow.up")
                    }
                    .disabled(isExportingArchive)
                    if model.canCloneAndCompress(capture) {
                        Button {
                            // The clone is written from the original frames.
                            ask(.frames, "Clone and compress", for: capture) { showingDNGArchive = true }
                        } label: {
                            Label("Clone and compress…", systemImage: "doc.zipper")
                        }
                        .disabled(dngArchive.isRunning)
                    }
                    #if os(macOS)
                    Button {
                        revealInFinder(capture)
                    } label: {
                        Label("Show in Finder", systemImage: "folder")
                    }
                    #endif
                    Button(role: .destructive) {
                        confirmingProjectDelete = true
                    } label: {
                        Label("Delete…", systemImage: "trash")
                    }
                } label: {
                    if isPurging || isExportingArchive || isRotating {
                        ProgressView()
                    } else {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
        }
    }

    // MARK: - Bodies

    /// One column: hero, what it is graded with, what has been made from it,
    /// what it was made of, and what can be done to the project.
    @ViewBuilder
    private func narrowBody(for capture: AppModel.CaptureProject, layout: DetailLayout) -> some View {
        heroPane(for: capture, layout: layout)
        PresetStripSection(captureID: capture.id)
        // A Photo-mode capture is ONE photo — no clip list, no blended clips,
        // no re-processing. Just save, share, manage.
        if capture.isPhotoCapture {
            photoActions(for: capture)
        } else {
            blendedClipsSection(for: capture)
            makeSection(for: capture)
        }
        sourceMaterialSection(for: capture)
        // The project's copy on PicPlace: after the material, before the
        // management of it (picplace-sync-v1.md §3.7).
        PicPlaceStatusCard(picplace: model.picplace, captureID: capture.id)
            .id(Self.picplaceAnchor)
        managementCard(for: capture)
    }

    /// The PICPLACE card's scroll id (`LL_SCROLL=picplace`).
    static let picplaceAnchor = "picplace-card"
    /// The Burst frames / Originals section's (`LL_SCROLL=burst`).
    static let originalsAnchor = "originals-section"

    /// Two columns, twice: the picture beside what is made from it, then the
    /// material beside the management of it.
    @ViewBuilder
    private func wideBody(for capture: AppModel.CaptureProject, layout: DetailLayout) -> some View {
        HStack(alignment: .top, spacing: layout.columnSpacing) {
            heroPane(for: capture, layout: layout)
                .frame(width: layout.heroColumnWidth)

            VStack(alignment: .leading, spacing: 14) {
                PresetStripSection(captureID: capture.id)
                if capture.isPhotoCapture {
                    photoActions(for: capture)
                } else {
                    blendedClipsSection(for: capture)
                    makeSection(for: capture)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        HStack(alignment: .top, spacing: layout.columnSpacing) {
            // With no material to list — a single-frame Photo shot — the
            // management card takes the whole width rather than sitting in half
            // of one beside a hole.
            if hasSourceMaterial(for: capture) {
                sourceMaterialSection(for: capture)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            VStack(alignment: .leading, spacing: 14) {
                PicPlaceStatusCard(picplace: model.picplace, captureID: capture.id)
                managementCard(for: capture)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    // MARK: - Sections

    /// Every mode leads with its graded preview — the grade is non-destructive
    /// and applies to photo, interval and video alike, and every hero carries
    /// the same edit pill: stills open the grading viewer, a movie opens the
    /// video editor with the player beside the same controls.
    private func heroPane(for capture: AppModel.CaptureProject, layout: DetailLayout) -> some View {
        ProjectHeroPane(
            captureID: capture.id,
            box: layout.heroBox,
            floorFraction: layout.heroFloorFraction,
            // In one column the picture is the whole row and centres in it. In
            // two it is the head of the left column, so it lines up with the
            // source-clip card beneath it rather than floating between them.
            alignment: layout.isWide ? .leading : .center,
            isResizing: $isResizingHero,
            badge: originalBadge(for: capture),
            // A Photo capture's card carries the one PHOTO pill and nothing
            // else — its pixel size is a property of the stack, not of the
            // asset the card is showing.
            formatBadge: capture.isPhotoCapture ? nil : formatBadge(for: capture),
            photoStatus: photoStatus(for: capture),
            onOpenViewer: { url in previewGradedPhoto(capture, url: url) },
            onPlay: { playOriginal(capture) },
            onEditVideo: { url in editVideo(capture, url: url) },
            onOpenPreview: { openPreviewPage(capture) },
            // Interval only: the shoot has frames to play as motion, so its
            // hero leads with Play and keeps the editor as a second affordance.
            // Photo has one still and video has a movie — neither has a
            // sequence to preview.
            onPlaySequence: capture.kind == .photos && !capture.isPhotoCapture
                ? { previewSequence(capture) } : nil)
    }

    /// The hero's chip while a burst's photo is being made again.
    private func photoStatus(for capture: AppModel.CaptureProject) -> String? {
        guard capture.isPhotoCapture, let job = stackJobs.photoJob(for: capture.id) else { return nil }
        let verb = job.kind == .denoise ? "Denoising" : "Stabilising"
        guard stackJobs.current == job else { return "\(verb)…" }
        return "\(verb) \(Int(job.progress * 100))%"
    }

    /// The blended clips already made, filtered by `blendFilter`. No clips at
    /// all hides the section — the button under it is the empty state; a
    /// filter that matches none of them shows `BlendListEmptyState` instead
    /// of hiding anything, since the chips themselves are still there to
    /// change. The header count is the FILTERED count, not the project's.
    @ViewBuilder
    private func blendedClipsSection(for capture: AppModel.CaptureProject) -> some View {
        // Stacks made from the frames are listed with the tools that made
        // them, in the Originals section.
        let versions = model.blends(for: capture).filter { !$0.isStackOutput }
        if !versions.isEmpty {
            let visible = versions.filter(blendFilter.matches)
            VStack(alignment: .leading, spacing: 8) {
                LLSectionHeader("Blended clips · \(visible.count)")
                BlendListFilterBar(filter: $blendFilter)

                if visible.isEmpty {
                    BlendListEmptyState()
                } else {
                    VStack(spacing: 0) {
                        ForEach(visible) { blend in
                            versionRow(blend, in: capture)
                            if blend.id != visible.last?.id {
                                Divider().padding(.leading, 84)
                            }
                        }
                    }
                    .llCard()
                }
            }
        }
    }

    /// The buttons that make the next clip.
    @ViewBuilder
    private func makeSection(for capture: AppModel.CaptureProject) -> some View {
        VStack(spacing: 8) {
            let blendable = model.isAvailable(.newBlend, for: capture)
            Button {
                // A new clip blends from the originals (rule 1): on PicPlace
                // only, the tap asks to fetch them — greyed in place, never a
                // button that swallows the tap (2026-09-25).
                ask(.newBlend, "A new blended clip", for: capture) { model.openCapture(capture) }
            } label: {
                Label("New blended clip", systemImage: "plus")
            }
            .buttonStyle(LLPrimaryButtonStyle())
            .opacity(blendable ? 1 : 0.4)

            // A side-step into the SAME flow: a survey that authors the warp +
            // reframe as states and transitions instead of a timeline. It must
            // never displace the primary button above.
            if capture.kind == .video {
                Button {
                    ask(.newBlend, "A guided clip", for: capture) {
                        model.openCapture(capture)
                        model.guidedBuilderFocused = true
                    }
                } label: {
                    Label("Guided clip", systemImage: "wand.and.stars")
                }
                .buttonStyle(LLSecondaryButtonStyle())
                .opacity(blendable ? 1 : 0.4)
            }
        }
    }

    /// Whether this project has material to list at all — the question the wide
    /// layout's bottom row asks before it splits itself in two.
    private func hasSourceMaterial(for capture: AppModel.CaptureProject) -> Bool {
        if capture.isPhotoCapture { return capture.sourceMediaCount > 1 }
        if capture.kind == .video { return !model.sourceClipNames(for: capture).isEmpty }
        return true
    }

    /// What the project was made of: clips for a video shoot, frames for an
    /// interval one, and the burst behind a blended Photo shot.
    @ViewBuilder
    private func sourceMaterialSection(for capture: AppModel.CaptureProject) -> some View {
        if capture.isPhotoCapture {
            // A blended Photo shot stacks a burst into its one asset and keeps
            // the frames on disk. They stay stacking material — no blended
            // clips, no re-processing — but they are reachable, one frame at a
            // time. An unblended shot captured a single frame, which *is* the
            // photo above: nothing to open.
            if capture.sourceMediaCount > 1 {
                originalsSection(for: capture)
            }
        } else if capture.kind == .video {
            let clipNames = model.sourceClipNames(for: capture)
            if !clipNames.isEmpty, !model.sourcesMissing(capture) {
                sourceClipsSection(for: capture, clipNames: clipNames)
            } else if !clipNames.isEmpty {
                // Clips on PicPlace, not here: the section stays (one UI)
                // with one row that says where they are and fetches them.
                missingClipsSection(for: capture, count: clipNames.count)
            }
        } else {
            // Interval frames are stacking material, not clips — one compact
            // row stands in for the whole set, with the export path to Photos
            // the originals never had.
            originalsSection(for: capture)
        }
    }

    #if os(macOS)
    /// Opens the project's folder in Finder with it selected, so the UUID the
    /// files actually live under is right there rather than something you have
    /// to work out from the library.
    ///
    /// Falls back to the Projects folder if the project's own is missing —
    /// revealing nothing at all would look like a menu item that does nothing,
    /// when the interesting fact is that the folder has gone.
    private func revealInFinder(_ capture: AppModel.CaptureProject) {
        let folder = model.projectFolderURL(for: capture)
        guard FileManager.default.fileExists(atPath: folder.path) else {
            NSWorkspace.shared.activateFileViewerSelecting([model.projectsFolderURL])
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }
    #endif

    /// What the hero shows: for a photo capture, the photo itself; otherwise
    /// the source media — an interval shoot's hero skipping the frames the user
    /// nominated as bad.
    private func heroMediaURL(for capture: AppModel.CaptureProject) -> URL? {
        model.thumbnailURL(for: capture)
    }

    /// A video's clips when they are not on this device: the section's
    /// header, and a row that asks to bring them down.
    private func missingClipsSection(for capture: AppModel.CaptureProject, count: Int) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LLSectionHeader(count == 1 ? "Source Clip" : "Source Clips · \(count)")
            Button {
                ask(.frames, "The source clips", for: capture) {}
            } label: {
                LLRow(title: count == 1 ? "The clip isn't on \(PicPlaceController.deviceWord)" : "The clips aren't on \(PicPlaceController.deviceWord)",
                      subtitle: "Tap to download them", showsDivider: false) {
                    Image(systemName: "icloud.and.arrow.down")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(LL.accent)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .llCard()
        }
    }

    private func sourceClipsSection(for capture: AppModel.CaptureProject, clipNames: [String]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LLSectionHeader(clipNames.count == 1 ? "Source Clip" : "Source Clips · \(clipNames.count)")

            VStack(spacing: 0) {
                ForEach(Array(clipNames.enumerated()), id: \.element) { index, clipName in
                    SourceClipRow(captureID: capture.id, index: index, clipName: clipName) { url in
                        previewClip(for: capture, url: url)
                    }
                    if clipName != clipNames.last {
                        Divider().padding(.leading, 84)
                    }
                }
            }
            .llCard()
        }
    }

    /// The one-photo action row: Save to Photos — the export path originals
    /// never had — and the system share sheet.
    private func photoActions(for capture: AppModel.CaptureProject) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                #if os(iOS)
                Button {
                    savePhoto(capture)
                } label: {
                    switch photoSaveState {
                    case .idle:
                        Text("Save to Photos")
                    case .saving:
                        Text("Saving…")
                    case .saved:
                        Label("Saved to Photos", systemImage: "checkmark")
                    case .failed:
                        Text("Retry Save")
                    }
                }
                .buttonStyle(LLPrimaryButtonStyle())
                .disabled(photoSaveState == .saving || photoSaveState == .saved)
                #endif

                if let url = model.heroImageURL(for: capture) {
                    // With the project's turn in the copy that leaves (2026-09-24).
                    ShareLink(item: TurnedShareFile(url: url), preview: SharePreview(url.lastPathComponent)) {
                        Text("Share")
                            .font(.system(size: 15.5, weight: .bold))
                            .foregroundStyle(LL.accent)
                            .frame(maxWidth: .infinity, minHeight: 50)
                    }
                    .background(LL.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(color: .black.opacity(0.05), radius: 1, y: 1)
                }
            }
            if case .failed(let message) = photoSaveState {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// Every source frame the camera kept — exportable to Photos in one batched
    /// library change, and browsable one frame at a time (the batch export used
    /// to be the only way to reach them).
    ///
    /// Interval shoots call these the originals. A Photo-mode shot calls them
    /// burst frames: they are the stacking material behind its one photo, not a
    /// set of photos in their own right.
    private func originalsSection(for capture: AppModel.CaptureProject) -> some View {
        let isBurst = capture.isPhotoCapture
        return VStack(alignment: .leading, spacing: 8) {
            LLSectionHeader(isBurst ? "Burst frames" : "Originals")
                .id(Self.originalsAnchor)
            VStack(spacing: 0) {
                LLRow(
                    title: isBurst ? "Frames behind this photo" : "Source photos",
                    subtitle: originalsSubtitle(for: capture)
                ) {
                    originalsControl(for: capture)
                }

                if isBurst {
                    burstRows(for: capture)
                } else {
                    framingRows(for: capture)
                    intervalStackRows(for: capture)
                }

                Button {
                    // A grid of grey placeholders without the frames: ask.
                    ask(.frames, isBurst ? "View all frames" : "View all photos", for: capture) {
                        isBrowsingOriginals = true
                    }
                } label: {
                    LLRow(title: isBurst ? "View all frames" : "View all photos", showsDivider: false) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(capture.sourceMediaCount == 0)
            }
            .llCard()
            .onAppear {
                framingStore.load(id: capture.id, sourceFolder: model.sourceFolderURL(for: capture))
                stackJobs.loadSpan(for: capture, model: model)
            }
            .task(id: photoRecipeKey(for: capture)) {
                guard isBurst, let current = model.capture(id: capture.id),
                      framingStore.isLoaded(capture.id) else { return }
                // A burst never analysed is analysed on sight (0.5 s on the
                // 18 Pro), kept in memory until Stabilise writes it.
                let frames = model.stackFrames(for: current)
                if framingStore.review(for: capture.id) == nil, frames.count >= 2 {
                    framingStore.startBurstReview(
                        id: capture.id, urls: frames,
                        sourceFolder: model.sourceFolderURL(for: current), automatic: true)
                }
                stackJobs.reconcilePhoto(current, model: model)
            }

            stackResults(for: capture)
            #if os(iOS)
            .sheet(item: $framingReviewRequest) { request in
                FramingReviewView(captureID: request.id)
                    .environmentObject(model)
            }
            #endif
        }
    }

    struct FramingReviewRequest: Identifiable {
        let id: UUID
    }

    /// The framing review pair (docs/framing-lock.md; specs
    /// project-detail.interval[.reviewed].portrait.svg): **Review photos**
    /// measures where every photo sits against one framing and reports the
    /// knocks; **Stabilise photos** commits the report's plan as metadata —
    /// disabled until a review exists, "Stabilised · Undo" once committed.
    /// Nothing here rewrites a photo.
    @ViewBuilder private func framingRows(for capture: AppModel.CaptureProject) -> some View {
        let review = framingStore.review(for: capture.id)
        let measuring = framingStore.isMeasuring(capture.id)
        let disabledColor = Color.secondary.opacity(0.55)

        LLRow(title: "Review photos", subtitle: reviewSubtitle(review: review, measuring: measuring, captureID: capture.id)) {
            Button(measuring ? "Open" : (review == nil ? "Review" : "Report")) {
                // Measuring reads every photo; a report already made is
                // records only and opens anywhere.
                if review == nil, !measuring {
                    ask(.frames, "Reviewing the photos", for: capture) { presentReview(for: capture) }
                } else {
                    presentReview(for: capture)
                }
            }
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(LL.accent)
            .buttonStyle(.plain)
        }

        if let review, review.isStabilisationCurrent {
            LLRow(title: "Stabilised", subtitle: "Locked to one framing · crops \(FramingReviewStore.percent(review.plan.cropFraction))") {
                Button("Undo") {
                    framingStore.withdraw(id: capture.id, sourceFolder: model.sourceFolderURL(for: capture))
                    model.refreshFramingLockIfOpen(capture)
                }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(LL.accent)
                .buttonStyle(.plain)
            }
        } else if let review, review.verdict != .inconclusive {
            LLRow(title: "Stabilise photos", subtitle: review.isStabilised
                    ? "Re-apply after the new review · crops \(FramingReviewStore.percent(review.plan.cropFraction))"
                    : "Locks every photo to one framing · crops \(FramingReviewStore.percent(review.plan.cropFraction))") {
                Button("Stabilise") {
                    framingStore.stabilise(id: capture.id, sourceFolder: model.sourceFolderURL(for: capture))
                    model.refreshFramingLockIfOpen(capture)
                }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(LL.accent)
                .buttonStyle(.plain)
            }
        } else {
            LLRow(title: "Stabilise photos", subtitle: "Review the photos first", titleColor: disabledColor) {
                Text("Stabilise")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(disabledColor)
            }
        }
    }

    // MARK: - Burst tools (docs/burst-stacking.md › In the app)

    /// A Photo burst's tools: **Analyse frames** lines every frame up on the
    /// sharpest (written to `source/framing.json`, as an interval review is);
    /// **Stabilise frames** commits that analysis, so every stack below uses
    /// it; then the stacks, each an output listed under the section with
    /// the recipe that made it. Nothing here changes a frame or the photo.
    @ViewBuilder private func burstRows(for capture: AppModel.CaptureProject) -> some View {
        let review = framingStore.review(for: capture.id).flatMap { $0.burst != nil ? $0 : nil }
        let measuring = framingStore.isMeasuring(capture.id)
        let disabledColor = Color.secondary.opacity(0.55)
        let stabilised = review?.isStabilisationCurrent == true
        let frames = model.stackFrames(for: capture)
        let denoise = capture.photoMerge == StackRecipe.Kind.denoise.rawValue

        LLRow(title: "Analyse frames", subtitle: burstAnalysisSubtitle(review: review, measuring: measuring, captureID: capture.id)) {
            if measuring {
                rowButton("Cancel") { framingStore.cancel(id: capture.id) }
            } else {
                rowButton(review == nil ? "Analyse" : "Again") {
                    ask(.frames, "Analysing the frames", for: capture) {
                        framingStore.startBurstReview(
                            id: capture.id, urls: model.stackFrames(for: capture),
                            sourceFolder: model.sourceFolderURL(for: capture))
                    }
                }
            }
        }

        // Stabilise: the photo is made again from the lined-up frames.
        if let review, stabilised {
            LLRow(title: "Stabilised", subtitle: "The photo is made from lined-up frames · crops \(FramingReviewStore.percent(review.plan.cropFraction))") {
                rowButton("Undo") {
                    framingStore.withdraw(id: capture.id, sourceFolder: model.sourceFolderURL(for: capture))
                    if let current = model.capture(id: capture.id) { stackJobs.reconcilePhoto(current, model: model) }
                }
            }
        } else if let review, review.verdict != .inconclusive {
            LLRow(title: "Stabilise", subtitle: "Makes the photo from lined-up frames · crops \(FramingReviewStore.percent(review.plan.cropFraction))") {
                rowButton("Stabilise") {
                    ask(.frames, "Stabilising the photo", for: capture) {
                        framingStore.stabilise(id: capture.id, sourceFolder: model.sourceFolderURL(for: capture))
                        if let current = model.capture(id: capture.id) { stackJobs.reconcilePhoto(current, model: model) }
                    }
                }
            }
        } else {
            LLRow(title: "Stabilise", subtitle: measuring ? "Waiting for the analysis" : "Analyse the frames first", titleColor: disabledColor) {
                Text("Stabilise")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(disabledColor)
            }
        }

        // The merge: long exposure (the average, moving things blur) or
        // denoise (the sharpest moment, cleaner). Either is the photo.
        LLRow(title: "Denoise",
              subtitle: denoise
                ? "The sharpest moment, cleaner · moving things freeze"
                : "Off: a long exposure · moving things blur") {
            Toggle("Denoise", isOn: Binding(
                get: { model.capture(id: capture.id)?.photoMerge == StackRecipe.Kind.denoise.rawValue },
                set: { on in
                    ask(.frames, on ? "Denoising the photo" : "Making the long exposure", for: capture) {
                        if let current = model.capture(id: capture.id) {
                            model.setPhotoMerge(on ? .denoise : nil, for: current)
                        }
                    }
                }))
            .labelsHidden()
            .toggleStyle(.switch)
            .tint(LL.accent)
            .controlSize(.small)
            .disabled(frames.count < 2 && capture.sourceMediaCount < 2)
        }

        if let failure = stackJobs.photoFailure(for: capture.id) {
            LLRow(title: "Couldn\u{2019}t make the photo", subtitle: failure) {
                rowButton("Try again") {
                    if let current = model.capture(id: capture.id) { stackJobs.retryPhoto(current, model: model) }
                }
            }
        }

        // Brighten: the frames' light added is N × the average, so on the
        // stacked photo it is Exposure — set in the grade, undone in Light.
        LLRow(title: "Brighten",
              subtitle: stackJobs.note(for: capture.id) ?? "Lifts a dark photo with Exposure, up to the light \(capture.sourceMediaCount) frames hold") {
            rowButton("Brighten") {
                if let current = model.capture(id: capture.id) { stackJobs.brightenPhoto(current, model: model) }
            }
        }

        stackToolRow(.crowd, for: capture, subtitle: "Keeps what stays put · experimental",
                     unavailable: crowdUnavailable(for: capture, frames: frames.count))
    }

    /// Everything the burst's photo is made of, as the project screen sees
    /// it: a change re-runs `reconcilePhoto` (and the analysis on sight).
    private func photoRecipeKey(for capture: AppModel.CaptureProject) -> String {
        guard capture.isPhotoCapture else { return "-" }
        let review = framingStore.review(for: capture.id)
        return [
            framingStore.isLoaded(capture.id) ? "loaded" : "loading",
            framingStore.isMeasuring(capture.id) ? "measuring" : "",
            review.map { "\($0.reviewedAt.timeIntervalSince1970)" } ?? "none",
            review?.stabilisation.map { "\($0.reviewedAt.timeIntervalSince1970)" } ?? "unstabilised",
            capture.photoMerge ?? "long",
            "\(capture.quarterTurns ?? 0)",
            model.stackFrames(for: capture).map(\.lastPathComponent).joined(separator: ","),
            "\(model.photoRenders(for: capture).map(\.id.uuidString).joined(separator: ","))",
        ].joined(separator: "|")
    }

    /// An interval shoot's stacks, beside its framing review: crowd removal
    /// picks its own window of photos; Brighten adds the first ones.
    @ViewBuilder private func intervalStackRows(for capture: AppModel.CaptureProject) -> some View {
        stackToolRow(.crowd, for: capture, subtitle: "Keeps what stays put · experimental",
                     unavailable: crowdUnavailable(for: capture, frames: model.stackFrames(for: capture).count))
        stackToolRow(.brighten, for: capture,
                     subtitle: "Adds the first \(StackJobStore.intervalBrightenFrames) photos\u{2019} light together")
    }

    /// Why Remove crowd can't run here, or nil when it can.
    private func crowdUnavailable(for capture: AppModel.CaptureProject, frames: Int) -> String? {
        if frames < 3 { return "Needs at least three frames on \(PicPlaceController.deviceWord)" }
        if let span = stackJobs.spans[capture.id], span < CrowdRemoval.minimumSpanSeconds {
            return "The frames cover \(String(format: span < 10 ? "%.1f" : "%.0f", span)) s — too short for people to move on. Shoot an interval."
        }
        return nil
    }

    /// One stack tool: its button, or its progress and Cancel while it runs.
    @ViewBuilder private func stackToolRow(
        _ kind: StackRecipe.Kind, for capture: AppModel.CaptureProject, subtitle: String, unavailable: String? = nil
    ) -> some View {
        let title = Self.toolTitle(kind)
        let disabledColor = Color.secondary.opacity(0.55)
        if stackJobs.isBusy(kind, for: capture.id) {
            let running = stackJobs.current.flatMap { $0.captureID == capture.id && $0.kind == kind ? $0 : nil }
            LLRow(title: title, subtitle: running.map { "Working… \(Int($0.progress * 100))% · keep LetsLapse open" }
                    ?? "Waiting for the job before it") {
                HStack(spacing: 10) {
                    if running != nil { ProgressView().controlSize(.small) }
                    rowButton("Cancel") { stackJobs.cancel(kind, for: capture.id) }
                }
            }
        } else if let unavailable {
            LLRow(title: title, subtitle: unavailable, titleColor: disabledColor) {
                Text("Make")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(disabledColor)
            }
        } else {
            LLRow(title: title, subtitle: stackJobs.failure(kind, for: capture.id) ?? subtitle) {
                rowButton("Make") {
                    ask(.frames, title, for: capture) {
                        if let current = model.capture(id: capture.id) {
                            stackJobs.start(kind, for: current, model: model)
                        }
                    }
                }
            }
        }
    }

    private static func toolTitle(_ kind: StackRecipe.Kind) -> String {
        switch kind {
        case .denoise: return "Denoise"
        case .crowd: return "Remove crowd"
        case .brighten: return "Brighten"
        case .stabilised: return "Stabilised long exposure"
        }
    }

    private func rowButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(LL.accent)
            .buttonStyle(.plain)
    }

    private func burstAnalysisSubtitle(review: FramingReview?, measuring: Bool, captureID: UUID) -> String {
        if measuring, let run = framingStore.run(for: captureID) {
            return "Lining up frame \(max(1, Int(run.progress * Double(run.total)))) of \(run.total)…"
        }
        if let failure = framingStore.failure(for: captureID) { return failure }
        guard let review else { return "Lines every frame up on the sharpest one" }
        return FramingReviewStore.burstRowSummary(review)
    }

    /// The pictures made from the frames: each opens in the photo viewer with
    /// the project's look, and deletes on its own — the frames stay.
    @ViewBuilder private func stackResults(for capture: AppModel.CaptureProject) -> some View {
        let outputs = model.blends(for: capture).filter(\.isStackOutput)
        if !outputs.isEmpty {
            LLSectionHeader("Made from the frames · \(outputs.count)")
                .padding(.top, 6)
            VStack(spacing: 0) {
                ForEach(outputs) { blend in
                    BlendedClipRow(
                        blend: blend, model: model,
                        onPlay: { openStack(blend, in: capture) },
                        onOpen: { openStack(blend, in: capture) })
                    .contextMenu {
                        Button {
                            openStack(blend, in: capture)
                        } label: {
                            Label("Open", systemImage: "arrow.up.forward.app")
                        }
                        Button(role: .destructive) {
                            versionPendingDelete = blend
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    .swipeToDelete {
                        versionPendingDelete = blend
                    }
                    if blend.id != outputs.last?.id {
                        Divider().padding(.leading, 84)
                    }
                }
            }
            .llCard()
        }
    }

    private func openStack(_ blend: AppModel.BlendProject, in capture: AppModel.CaptureProject) {
        ask(.blend(blend.id), "Opening the picture", for: capture) {
            previewGradedPhoto(capture, url: model.mediaURL(for: blend))
        }
    }

    private func reviewSubtitle(review: FramingReview?, measuring: Bool, captureID: UUID) -> String {
        if measuring, let run = framingStore.run(for: captureID) {
            return "Measuring photo \(max(1, Int(run.progress * Double(run.total)))) of \(run.total)…"
        }
        if let failure = framingStore.failure(for: captureID) {
            return failure
        }
        guard let review else { return "Finds knocks and drift in the framing" }
        return FramingReviewStore.rowSummary(review)
    }

    private func presentReview(for capture: AppModel.CaptureProject) {
        #if os(macOS)
        openWindow(value: FramingReviewWindowRequest(
            captureID: capture.id, title: "Framing review — \(capture.displayTitle)"))
        #else
        framingReviewRequest = FramingReviewRequest(id: capture.id)
        #endif
    }

    private func originalsSubtitle(for capture: AppModel.CaptureProject) -> String {
        if case .failed(let message) = originalsSaveState { return message }
        let count = model.effectiveFrameCount(for: capture)
        let line = capture.isPhotoCapture ? "\(count) frames" : "\(count) photos"
        // This row's own controls — "Save all to Photos", "View all photos" —
        // reach every file on disk, hidden ones included, so the hidden count
        // is named here rather than left as a discrepancy the grid reveals.
        let hidden = capture.sourceMediaCount - count
        return hidden > 0 ? "\(line) · \(hidden) hidden" : line
    }

    @ViewBuilder private func originalsControl(for capture: AppModel.CaptureProject) -> some View {
        #if os(iOS)
        switch originalsSaveState {
        case .saving:
            ProgressView()
                .controlSize(.small)
        case .saved:
            Label("Saved", systemImage: "checkmark")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.secondary)
        case .idle, .failed:
            Button(originalsSaveState == .idle ? "Save all to Photos" : "Retry") {
                ask(.frames, "Saving to Photos", for: capture) { saveOriginals(capture) }
            }
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(LL.accent)
            .buttonStyle(.plain)
        }
        #else
        EmptyView()
        #endif
    }

    private func versionRow(_ blend: AppModel.BlendProject, in capture: AppModel.CaptureProject) -> some View {
        // The row plays; Open still goes to the result screen, where the
        // version's settings and its export paths live. The row itself is
        // the shared BlendedClipRow (also used by the macOS Gallery preview
        // panel) — this wraps it with the context menu and swipe-to-delete
        // that only make sense inside a project's own detail screen.
        BlendedClipRow(
            blend: blend,
            model: model,
            // Playing needs this blend's file; opening its result screen
            // re-reads the originals. Either asks when they are on PicPlace.
            onPlay: { ask(.blend(blend.id), "Playing the clip", for: capture) { previewVersion(blend, in: capture) } },
            onOpen: { ask(.newBlend, "Opening the clip", for: capture) { model.openBlend(blend) } }
        )
        .contextMenu {
            Button {
                ask(.newBlend, "Opening the clip", for: capture) { model.openBlend(blend) }
            } label: {
                Label("Open", systemImage: "arrow.up.forward.app")
            }
            // Photo results are single stacked shots — no re-processing, so
            // the settings-based "New blended clip" path stays off for them.
            if model.capture(for: blend)?.isPhotoCapture != true {
                Button {
                    ask(.newBlend, "A new blended clip", for: capture) {
                        model.openBlend(blend)
                        model.stage = .configure
                    }
                } label: {
                    Label("New blended clip from these settings", systemImage: "slider.horizontal.3")
                }
            }
            // Collections are video-only in v1 — a long-exposure image
            // has no place on a timeline, so no menu for it.
            if blend.kind == .video {
                Menu {
                    // A collection is made of blends (rule 4): the clip's
                    // file has to be here to join one.
                    ForEach(model.collections) { collection in
                        Button("\(collection.name) · \(collection.clipCountLabel)") {
                            ask(.blend(blend.id), "Adding to a collection", for: capture) { addToCollection(blend, collection) }
                        }
                    }
                    if !model.collections.isEmpty {
                        Divider()
                    }
                    Button {
                        ask(.blend(blend.id), "A new collection", for: capture) { newCollectionWith(blend) }
                    } label: {
                        Label("New collection…", systemImage: "plus")
                    }
                } label: {
                    Label("Add to collection", systemImage: "film.stack")
                }
            }
            Button(role: .destructive) {
                versionPendingDelete = blend
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .swipeToDelete {
            versionPendingDelete = blend
        }
    }

    private func managementCard(for capture: AppModel.CaptureProject) -> some View {
        VStack(spacing: 0) {
            autoNameRow(for: capture)

            Button {
                startRename(capture)
            } label: {
                LLRow(title: "Rename") {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Unconditional, and a Button. It used to be inert text inside
            // `if let tags, !tags.isEmpty`, which meant the tags an analysis
            // wrote were readable and unchangeable — and a project that was
            // never analysed had no tag row at all, so there was no way to
            // reach one. With nothing applied the trailing text reads "Add".
            Button {
                isEditingTags = true
            } label: {
                LLRow(title: "Tags") {
                    HStack(spacing: 8) {
                        Text(tagsSummary(for: capture))
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // The analysis's own wording for what was in frame. Kept because it is what
            // Projects search matches on most specifically — "waterfall" finds this project
            // when no tag in the closed taxonomy would have.
            if let elements = capture.sceneElements, !elements.isEmpty {
                LLRow(title: "In frame") {
                    Text(elements.joined(separator: ", "))
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            LLRow(title: "Storage", subtitle: storageSubtitle(for: capture)) {
                Text(storageBytes.map { LLFormat.bytes($0) } ?? "—")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
            }

            // Field notes live under Storage (spec: Project Field Notes),
            // newest first, each individually deletable; audio plays inline.
            ForEach(fieldNotes) { note in
                fieldNoteRow(note, in: capture)
            }

            Button {
                showFieldNoteFlow = true
            } label: {
                LLRow(title: "+ Field note") {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                confirmingProjectDelete = true
            } label: {
                LLRow(title: "Delete…", titleColor: .red, showsDivider: false) {
                    EmptyView()
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .llCard()
    }

    // MARK: - Tags

    /// Writes straight through to the library: the editor has no Apply step, for the same reason
    /// `renameProject` has none — every change is one tap to reverse.
    private func tagsBinding(for capture: AppModel.CaptureProject) -> Binding<[String]> {
        Binding(
            get: { model.capture(id: capture.id)?.sceneTags ?? [] },
            set: { model.setSceneTags($0, on: capture) })
    }

    private func tagsSummary(for capture: AppModel.CaptureProject) -> String {
        let tags = capture.sceneTags ?? []
        return tags.isEmpty ? "Add" : tags.map { SceneMetadata.label(for: $0) }.joined(separator: ", ")
    }

    // MARK: - Field notes

    /// One saved note: type, timestamp, preview; audio rows carry duration
    /// and an inline play control.
    private func fieldNoteRow(_ note: FieldNote, in capture: AppModel.CaptureProject) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: fieldNoteIcon(note.kind))
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(note.createdAt.formatted(date: .abbreviated, time: .shortened))
                            .font(.system(size: 13, weight: .medium))
                        if note.kind == .audio, let seconds = note.durationSeconds {
                            Text(String(format: "%d:%02d", Int(seconds) / 60, Int(seconds) % 60))
                                .font(.system(size: 12).monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let preview = note.previewText, !preview.isEmpty {
                        Text(preview)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 8)
                if note.kind == .audio,
                   let url = model.fieldNoteAudioURL(for: note, in: capture) {
                    Button {
                        notePlayer.toggle(note: note, url: url)
                    } label: {
                        Image(systemName: notePlayer.playingNoteID == note.id
                            ? "stop.circle.fill" : "play.circle.fill")
                            .font(.system(size: 22))
                            .foregroundStyle(LL.accent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(notePlayer.playingNoteID == note.id
                        ? "Stop playback" : "Play audio note")
                }
                Button {
                    fieldNoteToDelete = note
                } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Delete note")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            Divider()
                .padding(.leading, 16)
        }
    }

    private func fieldNoteIcon(_ kind: FieldNote.Kind) -> String {
        switch kind {
        case .audio: return "waveform"
        case .issue: return "exclamationmark.triangle"
        case .text: return "square.and.pencil"
        }
    }

    // MARK: - Auto rename & tag

    /// Names and tags the project from the frames themselves.
    ///
    /// With no model installed the row stays visible but inert, and its caption is the fix: it
    /// deep-links to Settings › AI Models rather than describing where to go. A feature that can't
    /// run is more useful as a signpost than as a hidden row.
    @ViewBuilder
    private func autoNameRow(for capture: AppModel.CaptureProject) -> some View {
        let isReady = models.isReady

        Button {
            startAutoName(capture)
        } label: {
            LLRow(
                title: "Auto rename & tag",
                subtitle: autoNameSubtitle(isReady: isReady),
                titleColor: isReady ? .primary : .secondary
            ) {
                if autoName.isRunning {
                    ProgressView()
                        .controlSize(.small)
                } else if isReady {
                    Image(systemName: "sparkles")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(LL.accent)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isReady || autoName.isRunning)

        // Disabled buttons swallow taps, so the "go and fix it" affordance is its own control
        // under the row rather than the row's own caption.
        if !isReady {
            Button {
                model.requestedSettingsDestination = .aiModels
            } label: {
                LLRow(title: "Open AI Models in Settings", titleColor: LL.accent) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func autoNameSubtitle(isReady: Bool) -> String {
        if let status = autoName.status { return status }
        if !isReady { return "Choose a model in Settings to enable" }
        // Vision tags but cannot name, and the row is called "Auto rename & tag" — say which half
        // is actually on offer rather than promising a name that arrives unchanged.
        if models.activeModel?.isBuiltIn == true {
            return "Tags this project from its own frames · Apple Vision doesn't suggest names"
        }
        return "Names and tags this project from its own frames, on this device"
    }

    /// Through the cached engine (2026-09-16): the thumbnail's frame, analysed once and kept
    /// beside the project, so a second run from here or from the Gallery costs no second pass.
    private func startAutoName(_ capture: AppModel.CaptureProject) {
        Task { await autoName.run(capture: capture, model: model) }
    }

    // MARK: - Labels

    private func storageSubtitle(for capture: AppModel.CaptureProject) -> String {
        if capture.isPhotoCapture {
            // The burst frames stay on disk as stacking material; own that in
            // the storage line instead of surfacing them as media.
            return capture.sourceMediaCount > 1 ? "photo + burst frames" : "photo"
        }
        return "original + blended clips"
    }

    private func originalBadge(for capture: AppModel.CaptureProject) -> String {
        // The hero of a project whose picture is not here is its preview,
        // and says so — it read ORIGINAL over the poster (2026-09-25).
        let noun = model.isAvailable(.pixelEdit, for: capture) ? "ORIGINAL" : "PREVIEW"
        // One photo, one badge — never a frame count.
        if capture.isPhotoCapture {
            return noun == "PREVIEW" ? "PHOTO · PREVIEW" : "PHOTO"
        }
        if capture.kind == .photos {
            return "\(noun) · \(model.effectiveFrameCount(for: capture)) photos"
        }
        if let duration = capture.sourceDurationSeconds {
            return "\(noun) · \(DurationFormatter.recordingTime(from: duration))"
        }
        return noun
    }

    private func formatBadge(for capture: AppModel.CaptureProject) -> String? {
        if capture.isPhotoCapture {
            // Pixel size when the stacked version recorded it; otherwise no
            // second badge — "PHOTO" already says it all.
            if let blend = model.blends(for: capture).first(where: { $0.kind == .image }),
               let width = blend.width, let height = blend.height {
                return AppModel.CaptureProject.resolutionLabel(width: width, height: height)
            }
            return nil
        }
        var parts: [String] = []
        // Video only for now: stills projects carry probed dimensions too
        // (the warp-unification enablers), but their badge deliberately stays
        // "Interval" until the unified Adjust screen ships — a look change
        // here is a design-sync unit, not a probe side-effect.
        if capture.kind == .video {
            if let width = capture.sourceWidth, let height = capture.sourceHeight {
                parts.append(AppModel.CaptureProject.resolutionLabel(width: width, height: height))
            }
            if let fps = capture.sourceFPS {
                parts.append("\(Int(fps.rounded())) fps")
            }
        }
        if parts.isEmpty {
            parts.append(capture.kind == .photos ? "Interval" : "Video")
        }
        return parts.joined(separator: " · ")
    }

    private var deleteProjectMessage: String {
        guard let capture else { return "" }
        // Files that are only on PicPlace (free up space, a preview): the
        // delete reaches PicPlace, and PicPlace purges them at once.
        let picplaceOnly = model.picplace.deletionWarning(for: capture).map { " " + $0 } ?? ""
        if capture.isPhotoCapture {
            return "This permanently deletes the photo. There's no undo." + picplaceOnly
        }
        let count = model.blends(for: capture).count
        let versionText = count == 1 ? "1 blended clip" : "\(count) blended clips"
        return "This permanently deletes the original and \(versionText). There's no undo." + picplaceOnly
    }

    // MARK: - Actions

    /// Plays the capture's own footage.
    ///
    /// A recording written as several segments plays as the one take it was:
    /// the player stitches them into an in-memory composition. Only the first
    /// segment used to play, silently, which read as a shoot that had lost most
    /// of itself.
    private func playOriginal(_ capture: AppModel.CaptureProject) {
        // The original is ungraded on disk, so the player applies the project's
        // grade live — the same grade the card above it is previewing.
        let grade = model.photoGrade(for: capture)
        // A preview-only project (its sources on PicPlace, not here) shows
        // the poster it has, whatever its kind; there is nothing to play.
        if model.picplace.isPreviewOnly(capture), let poster = model.posterURL(for: capture) {
            fullscreenMedia = FullscreenMediaRequest(
                .photo(url: poster), captureID: capture.id, title: capture.displayTitle)
            return
        }
        guard capture.kind == .video else {
            guard let url = heroMediaURL(for: capture) else { return }
            fullscreenMedia = FullscreenMediaRequest(
                .photo(url: url), captureID: capture.id, title: capture.displayTitle)
            return
        }
        // Already resolved to each clip's active encoding, so what plays is what
        // the source-clip rows are showing.
        let segments = model.sourceClipURLs(for: capture)
        let content: FullscreenContent
        if segments.count > 1 {
            content = .videoSequence(urls: segments, grade: grade)
        } else if let url = segments.first ?? heroMediaURL(for: capture) {
            content = .video(url: url, grade: grade)
        } else {
            return
        }
        fullscreenMedia = FullscreenMediaRequest(
            content, captureID: capture.id, title: capture.displayTitle)
    }

    /// Plays an interval shoot as motion, straight from its frames — what it
    /// will look like as a clip, without spending a render to find out.
    private func previewSequence(_ capture: AppModel.CaptureProject) {
        let frames = model.sourceFrameURLs(for: capture)
        guard !frames.isEmpty else { return }
        fullscreenMedia = FullscreenMediaRequest(
            .intervalMotion(frames: frames, fps: previewFPS(for: capture)),
            captureID: capture.id,
            title: capture.displayTitle)
    }

    /// The rate the motion preview runs at: the frame rate this project's newest
    /// rendered version used, so the preview matches what the shoot has already
    /// been made into. Nothing rendered yet — a plain 12 fps, fast enough to
    /// read as motion and slow enough to see each frame.
    private func previewFPS(for capture: AppModel.CaptureProject) -> Double {
        if let fps = model.blends(for: capture).first(where: { $0.kind == .video })?.outputFPS,
           fps > 0 {
            return Double(fps)
        }
        return 12
    }

    private func savePhoto(_ capture: AppModel.CaptureProject) {
        #if os(iOS)
        photoSaveState = .saving
        Task {
            do {
                // Bakes in the selected grade; Original saves the raw bytes.
                try await model.saveGradedPhoto(for: capture)
                photoSaveState = .saved
            } catch {
                photoSaveState = .failed(error.localizedDescription)
            }
        }
        #endif
    }

    /// The editor's preview page for a project whose picture is not here —
    /// a cover on iOS, a window on the Mac (EditorPreviewPage.swift).
    private func openPreviewPage(_ capture: AppModel.CaptureProject) {
        #if os(macOS)
        openWindow(value: PreviewEditorWindowRequest(captureID: capture.id, title: capture.displayTitle))
        #else
        previewPage = GradingPhoto(url: model.projectFolderURL(for: capture))
        #endif
    }

    /// A control that needs files this device may not hold: `action` when
    /// they are here, else the question — and `action` once they arrive
    /// (FetchPrompt.swift). Never a disabled control that swallows the tap.
    private func ask(_ capability: ProjectCapability, _ subject: String,
                     for capture: AppModel.CaptureProject, then action: @escaping () -> Void) {
        fetchRequest = model.request(capability, for: capture, subject: subject, then: action)
    }

    /// Opens the grading viewer: the photo at size, rendered through its
    /// current grade, with the preset strip and the adjustment sliders.
    /// A full-screen cover on iOS/iPadOS; a freely resizable window on macOS.
    private func previewGradedPhoto(_ capture: AppModel.CaptureProject, url: URL) {
        #if os(macOS)
        openWindow(value: PhotoEditorWindowRequest(
            captureID: captureID, url: url, title: capture.displayTitle))
        #else
        gradingPhoto = GradingPhoto(url: url)
        #endif
    }

    /// Opens the video editor: the movie playing at its true aspect ratio with
    /// the same preset strip and adjustment sections the photo editor has.
    /// A full-screen cover on iOS/iPadOS; a freely resizable window on macOS.
    private func editVideo(_ capture: AppModel.CaptureProject, url: URL) {
        #if os(macOS)
        openWindow(value: VideoEditorWindowRequest(
            captureID: captureID, url: url, title: capture.displayTitle))
        #else
        editingVideo = GradingPhoto(url: url)
        #endif
    }

    private func saveOriginals(_ capture: AppModel.CaptureProject) {
        #if os(iOS)
        originalsSaveState = .saving
        Task {
            do {
                try await model.saveOriginalsToPhotos(for: capture)
                originalsSaveState = .saved
            } catch {
                originalsSaveState = .failed(error.localizedDescription)
            }
        }
        #endif
    }

    /// Opens a source clip in the player, with the project's other clips as the
    /// swipeable set. The siblings are resolved the same way the rows are — by
    /// active encoding — so what plays is the file the row is showing.
    private func previewClip(for capture: AppModel.CaptureProject, url: URL) {
        let grade = model.photoGrade(for: capture)
        let urls = model.sourceClipNames(for: capture).compactMap {
            model.activeEncodingURL(for: capture, clip: $0)
        }
        let items = (urls.isEmpty ? [url] : urls).map {
            FullscreenContent.video(url: $0, grade: grade)
        }
        fullscreenMedia = FullscreenMediaRequest(
            items: items,
            index: urls.firstIndex(of: url) ?? 0,
            captureID: capture.id,
            title: capture.displayTitle)
    }

    /// Opens a rendered version in the player.
    ///
    /// Deliberately **ungraded**: a version has the grade that produced it baked
    /// in at render time (`AppModel` bakes stills frame by frame and video with
    /// `VideoGrader.bakedCopy`), so re-applying the project's current grade here
    /// would show it twice — and twice over the *wrong* grade for a version made
    /// before the grade last changed.
    private func previewVersion(_ blend: AppModel.BlendProject, in capture: AppModel.CaptureProject) {
        let versions = model.blends(for: capture).filter { $0.kind == blend.kind }
        let urls = versions.map { model.mediaURL(for: $0) }
        let url = model.mediaURL(for: blend)
        let items: [FullscreenContent] = urls.map {
            blend.kind == .video ? .video(url: $0, grade: nil) : .photo(url: $0)
        }
        fullscreenMedia = FullscreenMediaRequest(
            items: items.isEmpty ? [.video(url: url, grade: nil)] : items,
            index: urls.firstIndex(of: url) ?? 0,
            title: capture.displayTitle)
    }

    private func startRename(_ capture: AppModel.CaptureProject) {
        renameText = capture.name ?? capture.displayTitle
        isRenaming = true
    }

    private func exportArchive(_ capture: AppModel.CaptureProject) {
        model.beginActivity(.exportingArchive(capture.id))
        Task { @MainActor in
            defer { model.endActivity(.exportingArchive(capture.id)) }
            do {
                let url = try await model.exportProject(capture)
                exportedArchive = ExportedArchive(url: url)
            } catch {
                exportFailure = error.localizedDescription
            }
        }
    }

    private func deleteProject() {
        guard let capture else { return }
        do {
            try model.deleteCapture(capture)
            dismiss()
        } catch {
            deletionFailure = error.localizedDescription
        }
    }

    private func purgeProRes() {
        guard let capture else { return }
        isPurging = true
        Task {
            do {
                try await model.convertAllProResToH264Purging(for: capture)
            } catch {
                deletionFailure = error.localizedDescription
            }
            isPurging = false
        }
    }

    private func rotateProject() {
        guard let capture else { return }
        // A turn is a pixel edit (plan T2): the poster and the look are
        // rendered again from the source, which may be on PicPlace only.
        guard model.isAvailable(.pixelEdit, for: capture) else {
            fetchRequest = model.request(.pixelEdit, for: capture, subject: "Rotate 90°") { rotateProject() }
            return
        }
        // A record now (2026-09-24): instant, no file is touched.
        do {
            try model.rotateProject(capture)
        } catch {
            rotateFailure = error.localizedDescription
        }
    }

    private func delete(_ blend: AppModel.BlendProject) {
        do {
            try model.deleteBlend(blend)
        } catch {
            deletionFailure = error.localizedDescription
        }
    }

    // MARK: - Collections

    private func addToCollection(_ blend: AppModel.BlendProject, _ collection: LapseCollection) {
        if collection.entry(for: blend.id) != nil {
            collectionToast = "Already in \(collection.name) — one appearance per collection"
            return
        }
        model.addBlends([blend.id], to: collection.id)
        collectionToast = "Added to \(collection.name)"
    }

    private func newCollectionWith(_ blend: AppModel.BlendProject) {
        let collection = model.createCollection(named: model.suggestedCollectionName)
        model.addBlends([blend.id], to: collection.id)
        collectionToast = "Created “\(collection.name)” with this clip"
    }

    /// The delete warning names the collections that use this clip — deleting
    /// also removes it from them.
    private func deleteVersionMessage(_ blend: AppModel.BlendProject) -> String {
        if blend.stack != nil {
            return "This deletes the picture. The frames it was made from stay, and it can be made again."
        }
        let used = model.collectionsUsing(blendID: blend.id)
        guard !used.isEmpty else {
            return "This permanently deletes the blended clip. The original stays in the project."
        }
        let names = used.map { "“\($0.name)”" }
        let list = names.count == 1
            ? names[0]
            : names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "")
        let pronoun = used.count == 1 ? "that collection" : "those collections"
        return "It’s used in \(list). Deleting also removes it from \(pronoun). Your original is safe."
    }
}

// MARK: - Hero pane

/// A capture's graded preview, at the size and shape the asset actually is.
///
/// The preview renders the project's `PhotoPreset` and `PhotoAdjustments` live —
/// off the photo for a Photo capture, off the first source frame for an interval
/// shoot, and off a frame pulled out of the movie for a video capture. Nothing
/// on disk is modified: the grade is re-derived each time and baked in only
/// where a new file is written (a blended clip, or an export).
///
/// It lays out with `MediaPaneMetrics`, the same component the photo and video
/// editors use, which is what removed this screen's opening flinch. The slot
/// used to be a fixed 210pt-tall, full-width, *cropped* thumbnail that the real
/// image then replaced at its true aspect and a different height — a visible
/// re-layout on every open. Now the shape is known before the first paint (the
/// grid tile that got you here has already taught the thumbnail cache what it
/// is; a video capture carries its own oriented size), the thumbnail fills that
/// exact slot, and the graded render cross-fades into it without moving
/// anything. Where the shape genuinely isn't known yet the slot opens at the
/// ceiling and resolves *down* once, which reads as settling rather than
/// growing.
private struct ProjectHeroPane: View {
    @EnvironmentObject var model: AppModel
    /// Re-renders after a Rotate 90° (a record since 2026-09-24: the file,
    /// its URL and its date stay the same, so the path/preset id alone can't
    /// retrigger — `ProjectThumbnailCache.noteTurned` bumps the generation
    /// and every cache key carries the turn). Also republishes the learned
    /// aspect, which a turn changes.
    @ObservedObject private var thumbnailCache = ProjectThumbnailCache.shared
    let captureID: UUID
    /// The largest the picture may be drawn: its column's width by the tallest
    /// this screen allows.
    var box: CGSize
    /// How far the handle may shrink it, as a share of `box`.
    var floorFraction: CGFloat
    /// Where the picture sits in its column.
    var alignment: HorizontalAlignment = .center
    /// Raised for the length of a resize drag — the host scroll view stands
    /// down while it is true.
    @Binding var isResizing: Bool
    /// The ORIGINAL/PHOTO pill over the top-left of the preview.
    var badge: String
    /// The resolution/fps pill over the bottom-right, when there is one.
    var formatBadge: String?
    /// A Photo burst's photo being made again (Stabilise, Denoise): the
    /// picture underneath stays until the new one lands.
    var photoStatus: String? = nil
    /// Photo and interval: open the grading viewer on this frame.
    var onOpenViewer: (URL) -> Void
    /// Video: play the original.
    var onPlay: () -> Void
    /// Video: open the video editor on this movie — the player beside the
    /// grading controls, the video sibling of `onOpenViewer`.
    var onEditVideo: (URL) -> Void
    /// A project whose picture is not on this device: its Edit pill opens
    /// the editor's preview page (greyed in place) — the same door, only
    /// less it can do (2026-09-25).
    var onOpenPreview: (() -> Void)? = nil
    /// Interval: play the shoot as motion from its frames. When this is set the
    /// hero shows two affordances — Play in the middle, Edit below it — because
    /// an interval project has both a sequence to watch and a frame to grade.
    /// nil leaves the single-button hero every other mode has.
    var onPlaySequence: (() -> Void)?

    /// The graded preview, downscaled for speed; nil until the first render.
    @State private var rendered: CGImage?
    /// The asset's display aspect once probed from the file itself. Until then
    /// the layout uses whatever is already known — see `knownAspect`.
    @State private var probedAspect: Double?
    /// Where the resize handle sits, 1 = the ceiling, which is where every
    /// presentation starts.
    @State private var mediaScale: CGFloat = 1

    /// How long a preset change has to be still before the preview re-renders.
    private let renderDebounce: Duration = .milliseconds(100)

    private var capture: AppModel.CaptureProject? {
        model.capture(id: captureID)
    }

    /// What the pane previews, and how it has to be decoded — the asset the
    /// editor opens on, shared with the Gallery's editor buttons
    /// (`AppModel.editorAsset(for:)`, EditorLaunch.swift).
    private typealias Preview = EditorAsset

    var body: some View {
        if let capture {
            // A project whose files have gone missing has no frame to grade;
            // the pane still draws, with the placeholder hero and no button, so
            // the screen doesn't lose its top card.
            let preview = preview(for: capture)
            // No source on this device (a preview-only project, v2 plan D7):
            // the poster stands in as the plain picture it is — no grade, no
            // edit pill (libraries plan L20). Never the editor's asset: a
            // poster must not be graded as if it were the source.
            let poster = preview == nil ? model.posterURL(for: capture) : nil
            let grade = model.photoGrade(for: capture)
            // The slot takes the CROPPED shape: the render underneath is cut
            // to the Edit screen's crop, so a slot the source's shape would
            // letterbox it over the uncropped thumbnail — strips of sky and
            // ground the photographer took out, back around the picture.
            let sourceAspect = probedAspect ?? knownAspect(for: capture, preview: preview)
            let cropAspect = grade.crop.flatMap { $0.isFull ? nil : $0.width / $0.height } ?? 1
            let metrics = MediaPaneMetrics(
                aspect: sourceAspect.map { $0 * cropAspect },
                ceilingFraction: 1,
                floorFraction: floorFraction)
            let size = metrics.frame(in: box, scale: mediaScale)
            // A very wide asset is already shorter than the floor, so there is
            // nothing to trade: below a useful travel the grabber is a control
            // that does nothing, and it stays off.
            let span = metrics.dragSpan(in: box)
            VStack(spacing: 0) {
                imageCard(preview: preview, poster: poster, size: size)
                if span >= 40 {
                    MediaResizeHandle(
                        scale: $mediaScale,
                        span: span,
                        tint: Color.secondary.opacity(0.35),
                        isDragging: $isResizing)
                }
            }
            // The block is exactly the picture's width, so the grabber sits
            // under the picture rather than under the column.
            .frame(width: size.width)
            .frame(maxWidth: .infinity, alignment: alignment == .leading ? .leading : .center)
            .task(id: "\(preview?.url.path ?? "-")|\(thumbnailCache.generation)") {
                // Metadata only — no decode — so the shape lands in a
                // millisecond or two even for a DNG, which has no preview IFD.
                await resolveAspect(preview)
            }
            .task(id: "\(preview?.url.path ?? "-")|\(grade.cacheToken)|\(thumbnailCache.generation)") {
                // Debounce: chip taps and editor writes re-key this task, so a
                // burst collapses into one render.
                try? await Task.sleep(for: renderDebounce)
                guard !Task.isCancelled else { return }
                if let preview {
                    await render(preview, grade: grade)
                }
            }
        }
    }

    /// The frame the grade is previewed on.
    ///
    /// An interval project previews its **first usable source frame** (frames
    /// nominated as bad are skipped), not its hero:
    /// once it has a stacked image version that version becomes the hero, and it
    /// is a finished render that already carries whatever grade produced it —
    /// grading it again on screen would show the grade twice.
    private func preview(for capture: AppModel.CaptureProject) -> Preview? {
        model.editorAsset(for: capture)
    }

    /// The asset's shape without touching the file: what a grid tile has
    /// already taught the thumbnail cache, then what the project itself
    /// recorded. Both are synchronous, which is the point — this answer is
    /// needed for the first paint, and the probe cannot be.
    private func knownAspect(for capture: AppModel.CaptureProject, preview: Preview?) -> Double? {
        if let cached = thumbnailCache.aspect(for: preview?.url) { return cached }
        // A video capture carries its oriented source size (a metadata-only
        // Rotate 90° swaps it), so a movie is laid out right on frame one.
        if let width = capture.sourceWidth, let height = capture.sourceHeight,
           width > 0, height > 0 {
            return Double(width) / Double(height)
        }
        // A Photo capture's hero is its stacked image, whose size the blend
        // recorded even when the capture didn't.
        if capture.isPhotoCapture,
           let blend = model.blends(for: capture).first(where: { $0.kind == .image }),
           let width = blend.width, let height = blend.height, width > 0, height > 0 {
            return Double(width) / Double(height)
        }
        return nil
    }

    /// Reads the true display size off the file and remembers it, so this
    /// screen is exact even for an asset nothing has drawn yet — and so the
    /// next screen to ask gets it for nothing.
    private func resolveAspect(_ preview: Preview?) async {
        guard let preview else { return }
        let url = preview.url
        let resolved: Double?
        if preview.isMovie {
            let size = await MediaGeometry.videoDisplaySize(asset: AVURLAsset(url: url))
            resolved = (size?.height ?? 0) > 0 ? size.map { $0.width / $0.height } : nil
        } else {
            let size = await MediaWorkQueue.shared.run { MediaGeometry.stillDisplaySize(url: url) }
            // Outer nil is a cancelled read, inner nil a file that wouldn't
            // answer; neither is a reason to move a slot that is already right.
            resolved = ((size ?? nil)?.height ?? 0) > 0
                ? (size ?? nil).map { $0.width / $0.height } : nil
        }
        guard let resolved, resolved.isFinite, resolved > 0 else { return }
        thumbnailCache.recordAspect(resolved, for: url)
        probedAspect = resolved
    }

    private func imageCard(preview: Preview?, poster: URL?, size: CGSize) -> some View {
        ZStack {
            // The ungraded thumbnail stays underneath for the life of the pane:
            // it fills the slot before the first grade lands, and it is what
            // remains if a render fails — so the picture never blanks and never
            // changes size. Filling a crop-shaped slot it shows roughly the
            // cropped region; the cropped render covers it once it lands.
            // With no source here, the poster is the whole picture.
            ProjectThumbnailView(
                url: preview?.url ?? poster,
                kind: preview?.isMovie == true ? .video : .image,
                cornerRadius: 18)

            if let rendered {
                // Fit, not fill: the slot is already the asset's own shape, so
                // these agree — except in the moment before the shape is known,
                // where fitting shows the whole picture instead of cropping it.
                Image(decorative: rendered, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .transition(.opacity)
            }

            if let preview, size.width >= 120, size.height >= 120 {
                heroButton(preview: preview)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .animation(.easeOut(duration: 0.18), value: rendered != nil)
        .overlay(alignment: .bottomLeading) {
            // Every project edits from its hero, and the pill says the same
            // thing on all of them: the hero underneath it is already showing
            // what is about to be edited, so naming the noun only made the
            // three modes read as three different affordances.
            switch preview {
            case .still(let url), .workingCopy(let url):
                editPill { onOpenViewer(url) }
            case .movie(let url):
                editPill { onEditVideo(url) }
            case .preview, nil:
                // `editorAsset` never answers a preview: the hero draws the
                // poster, and its Edit pill opens the preview page — the
                // editor greyed in place — when there is a picture to show.
                if preview == nil, poster != nil, let onOpenPreview {
                    editPill(action: onOpenPreview)
                }
            }
        }
        .overlay(alignment: .topLeading) {
            badges(width: size.width)
                .padding(12)
        }
        .overlay(alignment: .bottomTrailing) {
            if let photoStatus, size.width >= narrowBadgeWidth {
                HStack(spacing: 7) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.white)
                    Text(photoStatus)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .monospacedDigit()
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(.black.opacity(0.5), in: Capsule())
                .padding(12)
                .transition(.opacity)
            } else if let formatBadge, size.width >= wideBadgeWidth {
                MediaBadge(text: formatBadge)
                    .padding(12)
            }
        }
        .animation(.easeOut(duration: 0.18), value: photoStatus == nil)
    }

    /// A pill is only worth drawing while it fits the picture it labels.
    ///
    /// Three states, because the pane's width is the asset's own: a wide hero
    /// carries the identity pill top-left and the format pill bottom-right, as
    /// the design draws it. A portrait hero — and any hero dragged down toward
    /// the floor — is narrower than the two bottom pills laid side by side, so
    /// the format pill moves up under the identity one rather than colliding
    /// with the Edit pill. Narrower still and both go: a badge wider than its
    /// own picture reads as a layout bug, and the same facts are in the title
    /// and on the management card.
    private var wideBadgeWidth: CGFloat { 330 }
    private var narrowBadgeWidth: CGFloat { 170 }

    @ViewBuilder private func badges(width: CGFloat) -> some View {
        if width >= narrowBadgeWidth {
            VStack(alignment: .leading, spacing: 6) {
                MediaBadge(text: badge)
                if let formatBadge, width < wideBadgeWidth {
                    MediaBadge(text: formatBadge)
                }
            }
        }
    }

    /// The middle of the preview: play the movie, play the sequence, or open the
    /// still — whichever this project's material actually is.
    @ViewBuilder private func heroButton(preview: Preview) -> some View {
        switch preview {
        case .movie:
            heroCircle(systemImage: "play.fill", label: "Play original", action: onPlay)
        case .still(let url):
            if let onPlaySequence {
                heroCircle(
                    systemImage: "play.fill", label: "Preview sequence", action: onPlaySequence)
            } else {
                heroCircle(
                    systemImage: "arrow.up.left.and.arrow.down.right",
                    label: "View photo") { onOpenViewer(url) }
            }
        case .workingCopy(let url):
            heroCircle(
                systemImage: "arrow.up.left.and.arrow.down.right",
                label: "View photo") { onOpenViewer(url) }
        case .preview:
            EmptyView()
        }
    }

    private func heroCircle(
        systemImage: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 19))
                .foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .background(.black.opacity(0.45), in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// The bottom-left edit affordance every hero carries. One label for every
    /// mode — the title is not a parameter, so Photo, Interval and Video cannot
    /// drift apart again.
    private func editPill(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label("Edit", systemImage: "slider.horizontal.3")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.black.opacity(0.45), in: Capsule())
        }
        .buttonStyle(.plain)
        .padding(12)
    }

    /// Renders the preview: a still through the image grader, a movie through one
    /// graded frame pulled out with `AVAssetImageGenerator`.
    private func render(_ preview: Preview, grade: PhotoGrade) async {
        let cgImage = await MediaWorkQueue.shared.run { () -> CGImage? in
            switch preview {
            case .still(let url):
                return PhotoGrader.render(
                    url: url, preset: grade.preset, adjustments: grade.adjustments,
                    rotationDegrees: grade.rotationDegrees,
                    whiteBalance: grade.whiteBalance, maxDimension: 1400)
            case .movie(let url):
                return VideoGrader.gradedFrame(at: url, grade: grade, maxDimension: 1400)
            case .workingCopy(let url):
                // Already graded: drawn through the level and the crop alone.
                return PhotoGrader.render(
                    url: url, preset: .original, adjustments: grade.adjustments.geometryOnly, maxDimension: 1400)
            case .preview:
                // A poster is already graded; the hero shows it as it is.
                return nil
            }
        }
        // Ignore a nil render (missing file, or the view went away mid-decode)
        // so the thumbnail fallback stays visible rather than blanking out.
        if let cgImage, let image = cgImage { rendered = image }
    }
}

// MARK: - Preset strip

/// Which grade the project is on, and the chips that change it.
///
/// Split out of the hero it used to sit under: in a wide window the picture
/// takes a column of its own and this belongs beside it, not below it. The
/// chips follow the *state*, not the numbers — a preset is only ever shown as
/// active when the project is actually on it, so an Edited project lights
/// nothing up.
private struct PresetStripSection: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var presetStore = CustomPresetStore.shared
    let captureID: UUID

    /// A chip tap held back for confirmation, because applying it from Edited
    /// would throw the project's manual adjustments away.
    @State private var pendingApply: PresetApplyRequest?
    /// A chip tapped while the originals are elsewhere (FetchPrompt.swift).
    @State private var fetchRequest: FetchPromptRequest?

    private var capture: AppModel.CaptureProject? {
        model.capture(id: captureID)
    }

    var body: some View {
        if let capture {
            let state = model.presetState(for: capture)
            VStack(alignment: .leading, spacing: 10) {
                stateRow(state: state)
                presetStrip(capture: capture, state: state)
                    // Greyed in place without the originals: a preset is a
                    // pixel edit (rule 6), and a tap asks for them.
                    .opacity(model.isAvailable(.pixelEdit, for: capture) ? 1 : 0.45)
            }
            .fetchPrompt($fetchRequest)
            .alert(item: $pendingApply) { request in
                Alert(
                    title: Text(request.confirmationTitle),
                    message: Text(request.confirmationMessage),
                    primaryButton: .destructive(Text(request.confirmationButton)) {
                        apply(request, to: capture)
                    },
                    secondaryButton: .cancel())
            }
        }
    }

    /// The state readout above the strip: which preset is applied, or that the
    /// project has been edited past all of them. It follows the project live —
    /// an editor session that diverges from its preset flips this to Edited the
    /// moment it is written back.
    private func stateRow(state: PresetState) -> some View {
        HStack(spacing: 8) {
            Text("Preset")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
            PresetStatePill(state: state)
            Spacer(minLength: 0)
        }
    }

    private func presetStrip(
        capture: AppModel.CaptureProject,
        state: PresetState
    ) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(PhotoPreset.strip) { preset in
                    chip(
                        label: preset.displayName,
                        isActive: preset == .original
                            ? state.isOriginal
                            : state.isNamed(preset.presetID),
                        accessibilityLabel: "\(preset.displayName) grade"
                    ) {
                        request(.builtIn(preset), for: capture, state: state)
                    }
                }
                ForEach(presetStore.presets) { custom in
                    chip(
                        label: custom.name,
                        isActive: state.isNamed(custom.id),
                        accessibilityLabel: "\(custom.name) saved grade"
                    ) {
                        request(.custom(custom), for: capture, state: state)
                    }
                    .contextMenu {
                        Button(role: .destructive) {
                            presetStore.delete(custom)
                        } label: {
                            Label("Delete preset", systemImage: "trash")
                        }
                    }
                }
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 2)
        }
    }

    /// A chip tap. From Edited it is destructive — manual adjustments the user
    /// made deliberately would be thrown away — so it goes through a
    /// confirmation first; from anywhere else it applies straight away.
    private func request(
        _ target: PresetApplyRequest.Target,
        for capture: AppModel.CaptureProject,
        state: PresetState
    ) {
        // Without the originals the look cannot be rendered: ask for them,
        // and apply the chip once they are here.
        guard model.isAvailable(.pixelEdit, for: capture) else {
            fetchRequest = model.request(.pixelEdit, for: capture, subject: "Presets") {
                guard let fresh = model.capture(id: capture.id) else { return }
                self.request(target, for: fresh, state: model.presetState(for: fresh))
            }
            return
        }
        // From here there is no playhead to aim at, so a chip really does
        // flatten a keyframed grade — say how much of one.
        let request = PresetApplyRequest(
            target: target,
            discardsMoments: model.gradeTimeline(for: capture).keyframes.count)
        guard state.isEdited else {
            apply(request, to: capture)
            return
        }
        pendingApply = request
    }

    private func apply(_ request: PresetApplyRequest, to capture: AppModel.CaptureProject) {
        switch request.target {
        case .builtIn(let preset):
            model.applyPreset(preset, for: capture)
        case .custom(let preset):
            model.applyCustomPreset(preset, for: capture)
        }
    }

    private func chip(
        label: String,
        isActive: Bool,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(isActive ? Color.white : Color.primary)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Capsule().fill(isActive ? LL.accent : LL.cardBackground))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }
}

// MARK: - Source clip row

/// One row in the Source Clips section. Non-ProRes clips get a plain Save;
/// ProRes clips (or clips with several encodings) get a Manage control that
/// opens the encodings sheet. The row always reflects the clip's active file.
private struct SourceClipRow: View {
    @EnvironmentObject var model: AppModel
    let captureID: UUID
    let index: Int
    let clipName: String
    var onPlay: (URL) -> Void

    @State private var totalSize: Int64?
    @State private var isSaving = false
    @State private var originalIsProRes = false
    @State private var saveState: SaveState = .idle
    @State private var showingManage = false

    private enum SaveState: Equatable {
        case idle
        case saved
        case failed(String)

        var isError: Bool {
            if case .failed = self { return true }
            return false
        }
    }

    private var capture: AppModel.CaptureProject? { model.capture(id: captureID) }

    var body: some View {
        if let capture, let displayURL = model.activeEncodingURL(for: capture, clip: clipName) {
            rowContent(capture: capture, displayURL: displayURL)
        }
    }

    private func rowContent(capture: AppModel.CaptureProject, displayURL: URL) -> some View {
        let stored = capture.clipEncodings?[clipName] ?? []
        let manage = originalIsProRes || stored.count > 1
        return HStack(spacing: 12) {
            // The whole row plays, not just the thumbnail. Save/Manage stays a
            // sibling button rather than living inside this one's label — a
            // button nested in another button's label doesn't get the tap.
            Button { onPlay(displayURL) } label: {
                HStack(spacing: 12) {
                    ProjectThumbnailView(url: displayURL, kind: .video)
                        .frame(width: 58, height: 42)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Clip \(index + 1)")
                            .font(.system(size: 14.5, weight: .semibold))
                            .lineLimit(1)
                        Text(subtitle(capture: capture, manage: manage))
                            .font(.system(size: 11.5))
                            .foregroundStyle(saveState.isError ? Color.red : .secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Play clip \(index + 1)")

            control(manage: manage, displayURL: displayURL)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .task(id: storageKey(capture)) {
            let urls = model.encodings(for: capture, clip: clipName)
                .map { model.encodingURL(for: capture, $0) }
            if let bytes = await MediaWorkQueue.shared.run({
                urls.reduce(Int64(0)) { $0 + AppModel.directorySize($1) }
            }) {
                totalSize = bytes
            }
        }
        .task(id: displayURL) {
            let originalURL = model.encodingURL(
                for: capture, AppModel.ClipEncoding(codec: "", fileName: clipName))
            originalIsProRes = await AppModel.sourceClipIsProRes(at: originalURL)
        }
        .sheet(isPresented: $showingManage) {
            ManageClipSheet(captureID: captureID, clipName: clipName, clipIndex: index)
        }
    }

    private func storageKey(_ capture: AppModel.CaptureProject) -> String {
        clipName + "|" + (capture.clipEncodings?[clipName]?.map { $0.fileName }.joined(separator: ",") ?? "")
    }

    private func subtitle(capture: AppModel.CaptureProject, manage: Bool) -> String {
        if isSaving { return "Saving…" }
        switch saveState {
        case .saved: return "Saved to Photos"
        case .failed(let message): return message
        case .idle:
            let size = totalSize.map { LLFormat.bytes($0) }
            guard manage else { return size ?? "Video clip" }
            let existing = model.encodings(for: capture, clip: clipName).filter {
                FileManager.default.fileExists(atPath: model.encodingURL(for: capture, $0).path)
            }
            let lead: String
            if existing.count > 1 {
                lead = "\(existing.count) formats"
            } else if originalIsProRes {
                lead = "ProRes"
            } else {
                lead = existing.first?.codecLabel ?? "Video"
            }
            return size.map { "\(lead) · \($0)" } ?? lead
        }
    }

    @ViewBuilder private func control(manage: Bool, displayURL: URL) -> some View {
        #if os(iOS)
        if isSaving {
            ProgressView().controlSize(.small)
        } else if manage {
            Button("Manage") { showingManage = true }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(LL.accent)
                .buttonStyle(.plain)
        } else if saveState == .saved {
            Label("Saved", systemImage: "checkmark")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.secondary)
        } else {
            Button(saveState.isError ? "Retry" : "Save") { save(displayURL) }
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(LL.accent)
                .buttonStyle(.plain)
        }
        #endif
    }

    /// Saves the clip to Photos with the project's grade baked into a temporary
    /// copy. An ungraded project still hands Photos the clip's own bytes.
    private func save(_ url: URL) {
        #if os(iOS)
        guard let capture else { return }
        isSaving = true
        saveState = .idle
        Task {
            do {
                try await model.saveGradedAsset(at: url, for: capture)
                saveState = .saved
            } catch {
                saveState = .failed(error.localizedDescription)
            }
            isSaving = false
        }
        #endif
    }
}

// MARK: - Manage clip sheet

/// Per-clip encoding manager: list the clip's encodings (ProRes original plus
/// any conversions), Save any to Photos, delete individual ones (including the
/// ProRes original once a conversion exists), and convert from ProRes.
private struct ManageClipSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let captureID: UUID
    let clipName: String
    let clipIndex: Int

    @State private var busyCodec: String?
    @State private var isBusy = false
    @State private var originalIsProRes = false
    @State private var errorMessage: String?
    @State private var encodingPendingDelete: AppModel.ClipEncoding?

    private var capture: AppModel.CaptureProject? { model.capture(id: captureID) }

    var body: some View {
        NavigationStack {
            Form {
                if let capture {
                    encodingsSection(capture)
                    convertSection(capture)
                }
            }
            .navigationTitle("Clip \(clipIndex + 1)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task {
            guard let capture else { return }
            let originalURL = model.encodingURL(
                for: capture, AppModel.ClipEncoding(codec: "", fileName: clipName))
            originalIsProRes = await AppModel.sourceClipIsProRes(at: originalURL)
        }
        .alert(
            "Couldn't complete",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .alert(
            "Delete ProRes original?",
            isPresented: Binding(
                get: { encodingPendingDelete != nil },
                set: { if !$0 { encodingPendingDelete = nil } }
            )
        ) {
            Button("Delete ProRes", role: .destructive) {
                if let capture, let encoding = encodingPendingDelete {
                    performDelete(capture, encoding)
                }
                encodingPendingDelete = nil
            }
            Button("Cancel", role: .cancel) { encodingPendingDelete = nil }
        } message: {
            Text("ProRes is the highest-quality original and can't be re-created from a converted copy. Your H.264/HEVC copies stay.")
        }
        #if os(iOS)
        .presentationDetents([.medium, .large])
        #endif
    }

    private func encodingsSection(_ capture: AppModel.CaptureProject) -> some View {
        let encodings = existingEncodings(capture)
        return Section("Formats") {
            ForEach(encodings) { encoding in
                encodingRow(capture, encoding, canDelete: encodings.count > 1)
            }
        }
    }

    private func encodingRow(
        _ capture: AppModel.CaptureProject,
        _ encoding: AppModel.ClipEncoding,
        canDelete: Bool
    ) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(label(for: encoding))
                    .font(.system(size: 15, weight: .semibold))
                Text(LLFormat.bytes(AppModel.directorySize(model.encodingURL(for: capture, encoding))))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            #if os(iOS)
            Button {
                save(capture, encoding)
            } label: {
                Image(systemName: "square.and.arrow.down")
            }
            .buttonStyle(.borderless)
            .disabled(isBusy)
            .accessibilityLabel("Save \(label(for: encoding)) to Photos")
            #endif
            if canDelete {
                Button(role: .destructive) {
                    delete(capture, encoding)
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless)
                .disabled(isBusy)
                .accessibilityLabel("Delete \(label(for: encoding))")
            }
        }
    }

    @ViewBuilder private func convertSection(_ capture: AppModel.CaptureProject) -> some View {
        if hasProResOriginal(capture) {
            Section {
                convertButton(capture, .h264)
                convertButton(capture, .hevc)
            } header: {
                Text("Convert from ProRes")
            } footer: {
                Text("ProRes is a capture format, not a distribution one. Convert to H.264 or HEVC to shrink storage, then delete the ProRes original.")
            }
        }
    }

    @ViewBuilder private func convertButton(
        _ capture: AppModel.CaptureProject,
        _ codec: OutputCodec
    ) -> some View {
        let exists = existingEncodings(capture).contains { $0.codec == codec.rawValue }
        Button {
            convert(capture, codec)
        } label: {
            HStack {
                Label(codec == .h264 ? "Convert to H.264" : "Convert to HEVC",
                      systemImage: "arrow.triangle.2.circlepath")
                Spacer()
                if busyCodec == codec.rawValue {
                    ProgressView()
                } else if exists {
                    Image(systemName: "checkmark").foregroundStyle(.secondary)
                }
            }
        }
        .disabled(isBusy || exists)
    }

    // MARK: helpers

    private func existingEncodings(_ capture: AppModel.CaptureProject) -> [AppModel.ClipEncoding] {
        model.encodings(for: capture, clip: clipName).filter {
            FileManager.default.fileExists(atPath: model.encodingURL(for: capture, $0).path)
        }
    }

    private func hasProResOriginal(_ capture: AppModel.CaptureProject) -> Bool {
        if existingEncodings(capture).contains(where: { $0.isProRes }) { return true }
        let originalURL = model.encodingURL(
            for: capture, AppModel.ClipEncoding(codec: "", fileName: clipName))
        return originalIsProRes && FileManager.default.fileExists(atPath: originalURL.path)
    }

    private func label(for encoding: AppModel.ClipEncoding) -> String {
        if encoding.fileName == clipName, encoding.codec.isEmpty {
            return originalIsProRes ? "ProRes" : "Original"
        }
        return encoding.codecLabel
    }

    private func convert(_ capture: AppModel.CaptureProject, _ codec: OutputCodec) {
        busyCodec = codec.rawValue
        isBusy = true
        Task {
            do {
                try await model.addEncoding(for: capture, clip: clipName, codec: codec)
            } catch {
                errorMessage = error.localizedDescription
            }
            busyCodec = nil
            isBusy = false
        }
    }

    private func delete(_ capture: AppModel.CaptureProject, _ encoding: AppModel.ClipEncoding) {
        // Deleting the irreplaceable ProRes original needs a confirmation;
        // converted copies can go without ceremony.
        if encoding.isProRes {
            encodingPendingDelete = encoding
        } else {
            performDelete(capture, encoding)
        }
    }

    private func performDelete(_ capture: AppModel.CaptureProject, _ encoding: AppModel.ClipEncoding) {
        do {
            try model.deleteEncoding(for: capture, clip: clipName, encoding)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func save(_ capture: AppModel.CaptureProject, _ encoding: AppModel.ClipEncoding) {
        #if os(iOS)
        isBusy = true
        Task {
            do {
                try await model.saveGradedAsset(
                    at: model.encodingURL(for: capture, encoding), for: capture)
            } catch {
                errorMessage = error.localizedDescription
            }
            isBusy = false
        }
        #endif
    }
}

/// A paused blend job on its project (`project-detail.video.blend-paused` and
/// `.blend-restart`, signed off 2026-09-30): how far it got, and Resume — or,
/// when the project has changed since so the saved pieces no longer belong
/// to the clip it would make, Start Again. The glyph is grey: held, not
/// moving (amber means running in the status scheme of 2026-09-26).
private struct BlendJobCard: View {
    @EnvironmentObject var model: AppModel
    let job: BlendJobSummary

    var body: some View {
        let canResume = model.blendJobCanResume(job)
        // The actions beside the text where the card is wide enough (iPad,
        // the Mac), on a row of their own under it on a phone — the PicPlace
        // job line's rule.
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                summary(canResume: canResume)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 16)
                actions(canResume: canResume)
            }
            VStack(alignment: .trailing, spacing: 12) {
                summary(canResume: canResume)
                actions(canResume: canResume)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity)
        .llCard()
    }

    private func summary(canResume: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: canResume ? "pause.circle.fill" : "arrow.counterclockwise.circle.fill")
                .font(.system(size: 28))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(canResume
                     ? "Blend paused · \(Int((job.fraction * 100).rounded()))%"
                     : "Blend can't resume")
                    .font(.system(size: 15, weight: .semibold))
                Text(canResume
                     ? detail
                     : "This project changed while the blend was paused — it has to start again.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func actions(canResume: Bool) -> some View {
        HStack(spacing: 16) {
            Button("Discard", role: .destructive) {
                model.discardBlendJob(job)
            }
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.red)
            .buttonStyle(.plain)

            Button {
                Task {
                    if canResume {
                        await model.resumeBlendJob(job)
                    } else {
                        await model.restartBlendJob(job)
                    }
                }
            } label: {
                Label(canResume ? "Resume" : "Start Again",
                      systemImage: canResume ? "play.fill" : "arrow.counterclockwise")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(height: 32)
                    .background(LL.accent, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .fixedSize()
    }

    /// "1,240 of 3,600 frames · paused 2 hours ago".
    private var detail: String {
        var parts: [String] = []
        if let done = job.framesDone, let total = job.framesTotal, total > 0 {
            parts.append("\(done.formatted()) of \(total.formatted()) frames")
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        parts.append("paused \(formatter.localizedString(for: job.updatedAt, relativeTo: Date()))")
        return parts.joined(separator: " · ")
    }
}
