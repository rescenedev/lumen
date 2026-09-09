import SwiftUI

/// Hosts either the grid or list presentation, plus the shared Finder-style
/// bottom status bar (item / selection count + thumbnail-size slider).
struct PhotoBrowserView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("lumen.showFilenames") private var showFilenames = false

    var body: some View {
        VStack(spacing: 0) {
            if let update = model.availableUpdate, !model.updateBannerDismissed {
                updateBanner(update)
                Divider()
            }
            if model.filter.isActive { activeFilters }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) {
                    if model.isSortingVisible {
                        ProgressView()
                            .controlSize(.small)
                            .padding(8)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(.top, 10)
                    }
                }
            Divider()
            statusBar
        }
        .onAppear { prefetch() }
        .onChange(of: model.visibleToken) { _, _ in prefetch() }
    }

    /// Warm thumbnails for a freshly opened list so the first screens appear
    /// instantly. The NSCollectionView grid prefetches per-viewport on its own,
    /// so it only needs the first screens here; the SwiftUI list/month views
    /// have no viewport callback and warm deeper.
    private func prefetch() {
        guard model.viewMode != .map else { return }
        ThumbnailCache.shared.yieldWarmingToBrowsing()
        let usesCollectionGrid = model.viewMode == .grid && !model.groupByMonth
        let tier = model.viewMode == .grid
            ? ThumbnailCache.tier(forPointSize: model.thumbnailSize)
            : ThumbnailCache.tier(forPointSize: 40)   // list rows
        let limit = usesCollectionGrid ? 200 : 600
        let entries: [ThumbnailCache.Entry] = model.visiblePhotos.prefix(limit)
            .map { (url: $0.url, mtime: $0.cacheMtime) }
        ThumbnailCache.shared.prefetch(entries, maxPixel: tier, limit: limit)
    }

    /// Non-intrusive "a new version exists" bar. Notify-only: Homebrew installs
    /// get the upgrade command, direct downloads get the release page.
    private func updateBanner(_ update: UpdateInfo) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(.tint)
            Text("Lumen \(update.version) is available").font(.callout.weight(.medium))
            Spacer()
            if update.isBrewInstall {
                Button("Copy Upgrade Command") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(UpdateInfo.brewUpgradeCommand, forType: .string)
                    model.showToast(String(localized: "Upgrade command copied: \(UpdateInfo.brewUpgradeCommand)", bundle: .lumen))
                }
            } else {
                Button("Download") { NSWorkspace.shared.open(update.releaseURL) }
            }
            Button("Release Notes") { NSWorkspace.shared.open(update.releaseURL) }
                .buttonStyle(.plain).foregroundStyle(.secondary).font(.callout)
            Button { model.updateBannerDismissed = true } label: {
                Image(systemName: "xmark").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(.tint.opacity(0.12))
    }

    private var activeFilters: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .foregroundStyle(.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(model.filter.chips, id: \.self) { chip in
                        Text(chip)
                            .font(.callout)
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(.quaternary, in: Capsule())
                    }
                }
            }
            Button("Clear Filters") { model.filter = .none }
                .buttonStyle(.borderless)
                .font(.callout)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
    }

    @ViewBuilder
    private var content: some View {
        if model.viewMode == .map {
            PhotoMapView()
        } else if model.visiblePhotos.isEmpty && !model.isSortingVisible {
            emptyFilterState
        } else if model.viewMode == .grid {
            if model.groupByMonth {
                PhotoGridView()   // SwiftUI fallback keeps month sections
            } else {
                PhotoCollectionView(
                    model: model,
                    token: model.visibleToken,
                    navToken: model.navigationToken,
                    isSorting: model.isSortingVisible,
                    metaVersion: model.metaRevision,
                    thumbnailSize: model.thumbnailSize,
                    showFilenames: showFilenames,
                    selection: model.selection,
                    anchor: model.selectionAnchor,
                    viewerActive: model.viewerIndex != nil
                )
            }
        } else {
            PhotoTableView(
                model: model,
                token: model.visibleToken,
                navToken: model.navigationToken,
                isSorting: model.isSortingVisible,
                metaVersion: model.metaRevision,
                selection: model.selection,
                viewerActive: model.viewerIndex != nil
            )
        }
    }

    @ViewBuilder
    private var emptyFilterState: some View {
        if model.isLoadingVisibleScope {
            VStack(spacing: 14) {
                ProgressView()
                Text("Loading…").font(.title3.weight(.medium))
                Text("Fetching photos from your library.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        } else if model.isIndexingExif && !model.searchText.isEmpty {
            indexingState
        } else if case .onThisDay = model.committedSidebar {
            // Friendly, not a dead end: "On This Day" empties every midnight,
            // so a generic "No Photos" reads like an error. Soft reassurance.
            ContentUnavailableView {
                Label("No memories on this day", systemImage: "calendar")
            } description: {
                Text("…and that's perfectly fine. Go make some. 📷")
            }
        } else {
            ContentUnavailableView {
                Label("No Photos", systemImage: "photo.on.rectangle")
            } description: {
                Text(emptyDescription)
            } actions: {
                if model.filter.isActive {
                    Button("Clear Filters") { model.filter = .none }
                }
                if !model.searchText.isEmpty {
                    Button("Clear Search") { model.searchText = "" }
                }
            }
        }
    }

    /// Shown while the EXIF index is still being built for a search — camera
    /// matches can't appear until their files have been read.
    private var indexingState: some View {
        VStack(spacing: 14) {
            ProgressView()
            Text("Indexing photo metadata…").font(.title3.weight(.medium))
            Text(indexingDescription).font(.callout).foregroundStyle(.secondary)
        }
    }

    private var indexingDescription: String {
        let total = model.exifIndexTotal
        guard total > 0 else { return "Reading EXIF (camera, date, GPS) to match “\(model.searchText)”." }
        return "Reading EXIF (camera, date, GPS)… \(model.exifIndexDone.formatted()) of \(total.formatted()) photos"
    }

    private var emptyDescription: String {
        if !model.searchText.isEmpty { return "No photos match “\(model.searchText)”." }
        if model.filter.isActive { return "No photos match the current filters." }
        if case .favorites = model.committedSidebar { return "Mark photos as favorites to see them here." }
        return "This folder has no photos."
    }

    // MARK: - Status bar

    private var statusBar: some View {
        @Bindable var model = model
        return HStack(spacing: 12) {
            Text(statusText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer()
            if model.viewMode == .grid {
                Image(systemName: "photo")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Slider(value: $model.thumbnailSize, in: 90...320)
                    .controlSize(.small)
                    .frame(width: 110)
                    .accessibilityLabel("Thumbnail size")
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 34)
        .background(.bar)
    }

    private var statusText: String {
        let count = model.selection.count
        if count > 0 {
            return "\(count.formatted()) of \(model.visibleCount.formatted()) selected"
        }
        return "\(model.visibleCount.formatted()) \(model.visibleCount == 1 ? "photo" : "photos")"
    }
}

/// Shared keyboard handling for both presentations: Space → Quick Look,
/// Return → open viewer, ⌘A → select all, Esc → clear selection.
struct BrowserKeyHandlers: ViewModifier {
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content
            .onKeyPress(.space) { quickLook() }
            .onKeyPress(.return) { openSelected() }
            .onKeyPress(keys: ["a"]) { press in
                guard press.modifiers.contains(.command) else { return .ignored }
                model.selectAll(model.visiblePhotos)
                return .handled
            }
            .onKeyPress(.escape) {
                if model.showShortcuts { model.showShortcuts = false; return .handled }
                guard !model.selection.isEmpty else { return .ignored }
                model.clearSelection()
                return .handled
            }
            // Backspace arrives as DEL (\u{7F}), not KeyEquivalent.delete —
            // match every delete variant or the key looks dead.
            .onKeyPress(keys: [.delete, .deleteForward, KeyEquivalent("\u{7F}")]) { _ in
                let targets = model.deletionTargets
                guard !targets.isEmpty else { return .ignored }
                model.requestDeletion(targets)
                return .handled
            }
    }

    private func quickLook() -> KeyPress.Result {
        let photos = model.visiblePhotos
        guard let photo = model.primarySelectedPhoto ?? photos.first,
              let index = photos.firstIndex(of: photo) else { return .ignored }
        if photo.isAsset { model.openViewer(photo) }
        else { QuickLookPreview.shared.toggle(urls: photos.filter { !$0.isAsset }.map { $0.url }, startAt: photos.filter { !$0.isAsset }.firstIndex(of: photo) ?? index) }
        return .handled
    }

    private func openSelected() -> KeyPress.Result {
        guard let photo = model.primarySelectedPhoto ?? model.visiblePhotos.first else { return .ignored }
        model.openViewer(photo)
        return .handled
    }
}

extension View {
    func browserKeyHandlers() -> some View { modifier(BrowserKeyHandlers()) }
}
