import SwiftUI

// MARK: - The selection's actions (2026-12-04, docs/gallery-save-to-photos.md)

/// What can be done to the Gallery's selection, where it is always in reach:
/// a bar along the bottom on the phone, a group in the selection header on
/// the iPad and the Mac. Save to Photos first, then the two batch actions the
/// long-press menu already had. The same three stay in that menu.
struct GallerySelectionActions: View {
    enum Style {
        /// The phone: a bar under the grid, clear of the floating tab bar.
        case bar
        /// The iPad and the Mac: a group in the selection header.
        case header
    }

    @EnvironmentObject var model: AppModel
    @ObservedObject var run: PhotosSaveRun
    /// The selected projects, in the grid's order.
    var captures: [AppModel.CaptureProject]
    var style: Style
    var cloneRunning: Bool
    var onClone: ([AppModel.CaptureProject]) -> Void

    private var isEmpty: Bool { captures.isEmpty }
    /// Clone and compress takes stills projects; a selection of videos alone
    /// has nothing for it. (Which stills qualify is worked out on the press —
    /// the full check walks every frame.)
    private var mayClone: Bool { captures.contains { $0.kind == .photos } }
    private var canSync: Bool { model.picplace.canSync }

    var body: some View {
        switch style {
        case .bar: bar
        case .header: header
        }
    }

    private func save() {
        model.saveToPhotos(captures)
    }

    private func clone() {
        let clonable = captures.filter { model.canCloneAndCompress($0) && model.isAvailable(.frames, for: $0) }
        guard !clonable.isEmpty else { return }
        onClone(clonable)
    }

    private func upload() {
        model.picplace.queueUploadJobs(for: captures)
    }

    // MARK: Bar (phone)

    private var bar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                Button(action: save) {
                    Label(run.isBusy ? "Saving\u{2026}" : "Save to Photos", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(LLPrimaryButtonStyle())
                .disabled(isEmpty || run.isBusy)
                .opacity(isEmpty || run.isBusy ? 0.5 : 1)
                .accessibilityIdentifier("gallery.selection.saveToPhotos")

                barButton("Compress", systemImage: "doc.zipper", action: clone)
                    .disabled(isEmpty || !mayClone || cloneRunning)
                    .accessibilityLabel("Clone and compress")

                if canSync {
                    barButton("PicPlace", systemImage: "icloud.and.arrow.up", action: upload)
                        .disabled(isEmpty)
                        .accessibilityLabel("Upload to PicPlace")
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            // Clear of the floating tab bar, drawn over every tab's content
            // (the Scans selection bar's measure).
            .padding(.bottom, Self.tabBarClearance)
        }
        .background(LL.screenBackground)
    }

    private func barButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: systemImage)
                    .font(.system(size: 17, weight: .medium))
                Text(title)
                    .font(.system(size: 10.5, weight: .semibold))
            }
            .foregroundStyle(LL.accent)
            .frame(width: 66, height: 50)
            .background(LL.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: .black.opacity(0.05), radius: 1, y: 1)
        }
        .buttonStyle(.plain)
        .modifier(DimmedWhenDisabled())
    }

    /// The pill's 58 pt plus its 6 pt inset, and a gap.
    static var tabBarClearance: CGFloat {
        #if os(iOS)
        72
        #else
        12
        #endif
    }

    /// The bar's height over the safe area's bottom — what a banner above it
    /// clears.
    static var barHeight: CGFloat { 10 + 50 + tabBarClearance }

    // MARK: Header (iPad, Mac)

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            headerGroup(iconsOnly: false)
            headerGroup(iconsOnly: true)
        }
    }

    private func headerGroup(iconsOnly: Bool) -> some View {
        HStack(spacing: 8) {
            Button(action: save) {
                Label(run.isBusy ? "Saving\u{2026}" : "Save to Photos", systemImage: "square.and.arrow.down")
                    .labelStyle(AdaptiveLabelStyle(iconOnly: iconsOnly))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, iconsOnly ? 9 : 12)
                    .padding(.vertical, 6)
                    .background(LL.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isEmpty || run.isBusy)
            .opacity(isEmpty || run.isBusy ? 0.45 : 1)
            .help("Save the edited photos and clips to the LetsLapse album in Photos")
            .accessibilityLabel("Save to Photos")
            .accessibilityIdentifier("gallery.selection.saveToPhotos")

            headerButton("Clone and compress\u{2026}", systemImage: "doc.zipper", iconOnly: iconsOnly, action: clone)
                .disabled(isEmpty || !mayClone || cloneRunning)

            if canSync {
                headerButton("Upload to PicPlace", systemImage: "icloud.and.arrow.up", iconOnly: iconsOnly, action: upload)
                    .disabled(isEmpty)
            }
        }
        .fixedSize()
    }

    private func headerButton(_ title: String, systemImage: String, iconOnly: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .labelStyle(AdaptiveLabelStyle(iconOnly: iconOnly))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(LL.accent)
                .padding(.horizontal, iconOnly ? 9 : 11)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.06), in: Capsule())
        }
        .buttonStyle(.plain)
        .modifier(DimmedWhenDisabled())
        .help(title)
        .accessibilityLabel(title)
    }
}

/// Title and icon, or the icon alone when the row is short of room.
private struct AdaptiveLabelStyle: LabelStyle {
    var iconOnly: Bool
    func makeBody(configuration: Configuration) -> some View {
        if iconOnly {
            configuration.icon
        } else {
            HStack(spacing: 5) {
                configuration.icon
                configuration.title
            }
        }
    }
}

private struct DimmedWhenDisabled: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    func body(content: Content) -> some View {
        content.opacity(isEnabled ? 1 : 0.4)
    }
}

// MARK: - The run's banner

/// Saving 2 of 5 — then what came of it: everything in the album, or how many
/// failed and why, with Retry for those alone.
struct PhotosSaveBanner: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var run: PhotosSaveRun

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch run.phase {
            case .running: running
            case .finished, .cancelled: finished
            case .idle, .preparing: EmptyView()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: 440, alignment: .leading)
        .background(LL.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.14), radius: 10, y: 3)
        .padding(.horizontal, 16)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("gallery.photosSaveBanner")
        // Everything saved: the banner goes by itself after a few seconds.
        .task(id: run.cleanFinishes) {
            guard run.phase == .finished, run.failed.isEmpty, run.skipped.isEmpty else { return }
            try? await Task.sleep(nanoseconds: 8_000_000_000)
            if run.phase == .finished, run.failed.isEmpty, run.skipped.isEmpty { run.dismiss() }
        }
    }

    private var running: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Saving \(run.currentNumber) of \(run.total)")
                        .font(.system(size: 15, weight: .semibold))
                        .monospacedDigit()
                    if let current = run.current {
                        // The title gives way to the step: a long name must
                        // never truncate the percentage off the line.
                        HStack(spacing: 0) {
                            Text("\u{201C}\(current.title)\u{201D}")
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(" · \(run.isStopping ? "Stopping\u{2026}" : stepText(current.state))")
                                .lineLimit(1)
                                .fixedSize()
                        }
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    }
                }
                Spacer(minLength: 8)
                Button("Cancel") { model.cancelPhotosSave() }
                    .buttonStyle(.plain)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(LL.accent)
                    .disabled(run.isStopping)
                    .opacity(run.isStopping ? 0.4 : 1)
            }
            ProgressView(value: run.fraction)
                .tint(LL.accent)
        }
    }

    private func stepText(_ state: PhotosSaveItem.State) -> String {
        switch state {
        case .rendering(let fraction):
            return fraction > 0.005 ? "Rendering \(Int((fraction * 100).rounded()))%" : "Rendering"
        case .saving: return "Adding to Photos"
        default: return "Waiting"
        }
    }

    private var finished: some View {
        let saved = run.savedCount
        let failed = run.failed
        let skipped = run.skipped
        let clean = failed.isEmpty && skipped.isEmpty && run.phase == .finished
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: clean ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(.system(size: 18))
                .foregroundStyle(clean ? LL.accent : Color.orange)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(headline(saved: saved, failed: failed.count, skipped: skipped.count))
                    .font(.system(size: 15, weight: .semibold))
                // Each project that did not go, with why: failures first.
                let problems = failed + skipped
                ForEach(problems.prefix(3)) { item in
                    if let reason = reason(item.state) {
                        Text("\u{201C}\(item.title)\u{201D}: \(reason)")
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                }
                if problems.count > 3 {
                    Text("and \(problems.count - 3) more")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 16) {
                    if !failed.isEmpty {
                        Button(failed.count == 1 ? "Retry" : "Retry \(failed.count)") { model.retryFailedPhotosSaves() }
                    }
                    if saved > 0 {
                        Button("Open Photos") { PhotosLibrary.openPhotosApp() }
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(LL.accent)
                .padding(.top, 4)
            }
            Spacer(minLength: 4)
            Button {
                run.dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 26)
                    .background(Color.primary.opacity(0.06), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
        }
    }

    private func headline(saved: Int, failed: Int, skipped: Int) -> String {
        if run.phase == .cancelled {
            var parts = ["Stopped \u{2014} \(saved) of \(run.total) saved"]
            if failed > 0 { parts.append("\(failed) failed") }
            if skipped > 0 { parts.append("\(skipped) skipped") }
            return parts.joined(separator: " · ")
        }
        if failed == 0, skipped == 0 {
            return saved == 1 ? "1 saved to the LetsLapse album" : "\(saved) saved to the LetsLapse album"
        }
        var parts = ["\(saved) saved"]
        if failed > 0 { parts.append("\(failed) failed") }
        if skipped > 0 { parts.append("\(skipped) skipped") }
        return parts.joined(separator: " · ")
    }

    private func reason(_ state: PhotosSaveItem.State) -> String? {
        switch state {
        case .failed(let reason), .skipped(let reason): return reason
        default: return nil
        }
    }
}

// MARK: - The host

/// The banner over the Gallery, and the two questions a press can raise —
/// Photos access turned off, and too little space — plus the way out of
/// select mode once a run saved everything it could.
struct PhotosSaveHost: ViewModifier {
    @EnvironmentObject var model: AppModel
    @ObservedObject var run: PhotosSaveRun
    /// How far above the safe area's bottom the banner sits.
    var bottomInset: CGFloat
    var onCleanFinish: () -> Void

    private var showsBanner: Bool {
        run.phase == .running || run.phase == .finished || run.phase == .cancelled
    }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if showsBanner {
                    PhotosSaveBanner(run: run)
                        .padding(.bottom, bottomInset)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: showsBanner)
            .onChange(of: run.cleanFinishes) { _, _ in onCleanFinish() }
            .alert("LetsLapse can\u{2019}t save to Photos", isPresented: $run.denied) {
                Button("Open Settings") { PhotosLibrary.openPrivacySettings() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Turn on access to your photo library for LetsLapse in Settings, then save again.")
            }
            .confirmationDialog(
                spaceTitle,
                isPresented: Binding(get: { run.spaceWarning != nil }, set: { if !$0 { run.spaceWarning = nil } }),
                titleVisibility: .visible,
                presenting: run.spaceWarning
            ) { warning in
                Button("Save Anyway") { model.saveToPhotosAnyway(warning) }
                Button("Cancel", role: .cancel) { run.spaceWarning = nil }
            } message: { warning in
                Text("This device has \(AppModel.bytes(warning.freeBytes)) free, and Photos keeps its own copy of everything saved.")
            }
    }

    private var spaceTitle: String {
        guard let warning = run.spaceWarning else { return "" }
        return "Saving these needs about \(AppModel.bytes(warning.neededBytes))"
    }
}
