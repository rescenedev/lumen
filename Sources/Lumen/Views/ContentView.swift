import SwiftUI

/// Root layout: sidebar + photo grid + metadata inspector, with the
/// full-screen viewer presented as an overlay on top.
struct ContentView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("lumen.showInspector") private var showInspector = false
    @AppStorage("lumen.showFilenames") private var showFilenames = false
    @AppStorage("lumen.viewerEdgePreviews") private var edgePreviewsEnabled = false
    @State private var searchInput = ""
    @State private var searchDebounce: DispatchWorkItem?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        @Bindable var model = model
        return NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 320)
        } detail: {
            detailContent
                .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
                .inspector(isPresented: $showInspector) {
                    InspectorView()
                        .inspectorColumnWidth(min: 260, ideal: 290, max: 360)
                }
                .navigationSplitViewColumnWidth(min: 280, ideal: 600)
                .navigationTitle(model.currentViewerPhoto?.filename ?? scopeTitle)
                .navigationSubtitle(viewerSubtitle)
                .toolbar { toolbarContent }
        }
        .searchable(text: $searchInput, placement: .toolbar, prompt: "Search Photos")
        .onChange(of: searchInput) { _, value in scheduleSearch(value) }
        .onChange(of: model.searchText) { _, value in
            if searchInput != value { searchInput = value }
        }
        .onAppear { searchInput = model.searchText }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.recheckPhotosAccess()
        }
        .onDisappear { searchDebounce?.cancel() }
        .overlay {
            if model.viewerIndex != nil {
                ViewerView()
                    .transition(.opacity.animation(.easeInOut(duration: 0.18)))
            }
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDrop(providers)
        }
        .alert(model.deletionUsesLumenTrash ? "Move to Lumen Trash?" : "Move to Trash?",
               isPresented: $model.showDeleteConfirmation) {
            Button(model.deletionUsesLumenTrash ? "Move to Lumen Trash" : "Move to Trash",
                   role: .destructive) { model.confirmDeletion() }
            Button("Cancel", role: .cancel) { model.photosPendingDeletion = [] }
        } message: {
            Text(model.deletionMessage)
        }
        .alert("Lumen Quit Unexpectedly", isPresented: $model.showCrashReportAlert) {
            Button("Report on GitHub…") { model.reportCrashOnGitHub() }
            Button("Not Now", role: .cancel) { model.dismissCrashReport() }
        } message: {
            Text("A crash report from the last session was saved on your Mac. "
                 + "It contains only version info and a stack trace — nothing is sent "
                 + "unless you choose to report it.")
        }
        .sheet(isPresented: $model.showNewAlbumSheet) {
            AlbumNameSheet(title: "New Album", confirmLabel: "Create",
                           text: $model.newAlbumNameDraft) {
                model.confirmNewAlbum()
            }
        }
        .sheet(isPresented: $model.showRenameSheet) {
            RenameSheet()
        }
        .sheet(isPresented: $model.showFolderRenameSheet) {
            AlbumNameSheet(title: "Rename Folder", confirmLabel: "Rename",
                           placeholder: "Folder name", text: $model.folderRenameDraft) {
                model.confirmRenameFolder()
            }
        }
        .sheet(isPresented: $model.showAbout) { AboutView() }
        .sheet(isPresented: $model.showHistory) { HistoryView() }
        .sheet(isPresented: $model.showRecovery) { RecoveryView() }
        .sheet(isPresented: $model.showEditor) {
            if let target = model.editTarget { CropResizeView(photo: target) }
        }
        .sheet(isPresented: $model.showCombine) {
            PhotoCombineView(photos: model.combineTargets)
        }
        .sheet(isPresented: $model.showBatchResize) {
            BatchResizeView(photos: model.batchTargets)
        }
        .shortcutsPaletteKey()
        .overlay {
            if model.showShortcuts {
                ShortcutsPalette { model.showShortcuts = false }
            }
        }
        .animation(.easeInOut(duration: 0.15), value: model.showShortcuts)
        .overlay(alignment: .bottom) { toastBanner }
        .animation(.spring(response: 0.3, dampingFraction: 0.85), value: model.toast)
        .safeAreaInset(edge: .top, spacing: 0) {
            if let issue = model.storageIssue {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Metadata changes cannot be saved").font(.callout.weight(.semibold))
                        Text(issue).font(.caption).lineLimit(2)
                    }
                    Spacer()
                    SettingsLink { Text("Storage Settings") }
                }
                .padding(12).background(.bar)
            }
        }
        .task { model.checkForUpdates() }
        // Give the three native columns enough room; macOS grows a narrow
        // window when the inspector opens instead of clipping either edge.
        .frame(minWidth: showInspector ? 1100 : 900)
    }

    /// Blank while the cached library loads (sub-second on a warm cache) — the
    /// spinner only appears when loading genuinely drags (first scan, cold
    /// NAS), so a routine launch never flashes a loading state.
    private struct LibraryLoadingPlaceholder: View {
        @State private var showSpinner = false

        var body: some View {
            ZStack {
                if showSpinner {
                    ProgressView("Loading your photos…")
                        .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task {
                try? await Task.sleep(for: .milliseconds(900))
                withAnimation(.easeIn(duration: 0.2)) { showSpinner = true }
            }
        }
    }

    @ViewBuilder
    private var toastBanner: some View {
        if let toast = model.toast {
            HStack(spacing: 10) {
                Text(toast)
                    .font(.callout)
                if let actionLabel = model.toastActionLabel {
                    Button(actionLabel) { model.performToastAction() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))

            .shadow(radius: 8, y: 2)
            .padding(.bottom, 24)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .onTapGesture { model.dismissToast() }
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        if model.committedSidebar.isPhotosLibrarySource {
            photosLibraryContent
        } else if model.totalCount == 0 {
            if model.isLoadingLibrary {
                LibraryLoadingPlaceholder()
            } else if model.isScanning {
                // First import into an empty library: without this the welcome
                // screen sat there unchanged for the whole NAS walk.
                ScanningPlaceholder(scan: model.scanProgress) { model.cancelScan() }
            } else {
                EmptyStateView()
            }
        } else {
            PhotoBrowserView()
        }
    }

    @ViewBuilder
    private var photosLibraryContent: some View {
        switch model.photosAccess {
        case .loading where model.assetPhotos.isEmpty:
            ProgressView("Loading Photos library…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .denied:
            ContentUnavailableView {
                Label("Photos Access Needed", systemImage: "lock")
            } description: {
                Text("Enable Photos access in System Settings › Privacy & Security › Photos to browse your library here.")
            } actions: {
                Button("Open System Settings") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") {
                        NSWorkspace.shared.open(url)
                    }
                }
            }
        case .limited:
            VStack(spacing: 0) {
                Text("Showing the photos you’ve allowed. Manage access in System Settings → Privacy & Security → Photos.")
                    .font(.callout).foregroundStyle(.secondary).padding(12)
                PhotoBrowserView()
            }
        default:
            PhotoBrowserView()
        }
    }

    private var viewModeBinding: Binding<ViewMode> {
        Binding(get: { model.viewMode }, set: { model.viewMode = $0 })
    }
    private var sortOrderBinding: Binding<SortOrder> {
        Binding(get: { model.sortOrder }, set: { model.sortOrder = $0 })
    }
    private var groupBinding: Binding<Bool> {
        Binding(get: { model.groupByMonth }, set: { model.groupByMonth = $0 })
    }

    private var scopeTitle: String {
        switch model.committedSidebar {
        case .allPhotos: return "All Photos"
        case .favorites: return "Favorites"
        case .recentlyAdded: return "Recently Added"
        case .onThisDay: return "On This Day"
        case .duplicates: return "Duplicates"
        case .folder(let url): return url.lastPathComponent
        case .album(let id): return model.albums.first { $0.id == id }?.name ?? "Album"
        case .tag(let tag): return tag
        case .label(let label): return label.title
        case .photosLibrary: return "Photos Library"
        case .photosAlbum(let id): return model.photosAlbums.first { $0.id == id }?.title ?? "Photos Album"
        }
    }

    private func scheduleSearch(_ value: String) {
        searchDebounce?.cancel()
        if value == model.searchText { return }
        if !value.trimmingCharacters(in: .whitespaces).isEmpty { model.ensureExifIndex() }
        let work = DispatchWorkItem { model.searchText = value }
        searchDebounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private var viewerSubtitle: String {
        guard let index = model.viewerIndex else { return "" }
        return "\((index + 1).formatted()) of \(model.viewerPhotos.count.formatted())"
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if let photo = model.currentViewerPhoto {
            ToolbarItemGroup(placement: .navigation) {
                Button { model.closeViewer() } label: {
                    Label("Back to Photos", systemImage: "chevron.backward")
                }
                .help("Back to Photos (Esc)")
            }
            ToolbarItemGroup {
                Button { model.viewerStep(-1) } label: {
                    Label("Previous Photo", systemImage: "chevron.left")
                }
                .disabled(!model.canStepBack)
                Button { model.viewerStep(1) } label: {
                    Label("Next Photo", systemImage: "chevron.right")
                }
                .disabled(!model.canStepForward)
            }
            ToolbarItem {
                Button { model.toggleFavorite(photo) } label: {
                    Label("Favorite", systemImage: model.isFavorite(photo) ? "heart.fill" : "heart")
                        .foregroundStyle(model.isFavorite(photo) ? Color.pink : .primary)
                }
                .help("Favorite (F)")
            }
            ToolbarItem {
                Button { model.showExifOverlay.toggle() } label: {
                    Label("Photo Information", systemImage: "info.circle")
                }
                .help("Photo Information (I)")
            }
            ToolbarItem {
                Menu {
                    Toggle("Show Neighboring Photos", isOn: $edgePreviewsEnabled)
                    Divider()
                    PhotoContextMenu(photo: photo)
                } label: {
                    Label("Photo Actions", systemImage: "ellipsis.circle")
                }
            }
        } else {
            browserToolbarContent
        }
    }

    @ToolbarContentBuilder
    private var browserToolbarContent: some ToolbarContent {
        ToolbarItem {
            Button { model.presentOpenPanel() } label: {
                Label("Add Photos", systemImage: "plus")
            }
            .help("Add a folder or photos (⌘O)")
        }
        ToolbarItem {
            Picker("View", selection: viewModeBinding) {
                ForEach(ViewMode.allCases) { mode in
                    Label(mode.label, systemImage: mode.systemImage).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .help("Grid, list, or map")
        }
        ToolbarItem {
            Menu {
                Picker("Sort By", selection: sortOrderBinding) {
                    ForEach(SortOrder.allCases) { order in
                        Label(order.rawValue, systemImage: order.systemImage).tag(order)
                    }
                }
                .pickerStyle(.inline)
                Divider()
                Toggle("Group by Month", isOn: groupBinding)
                Toggle("Show Filenames", isOn: $showFilenames)
            } label: {
                Label("View Options", systemImage: "arrow.up.arrow.down")
            }
            .help("Sort, group, and show filenames")
        }
        ToolbarItem { FilterMenu() }
        ToolbarItem {
            ActivityToolbarView(warming: model.warming, scan: model.scanProgress,
                                export: model.exportProgress)
        }
        ToolbarItem {
            Button {
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.2)) { showInspector.toggle() }
            } label: {
                Label("Inspector", systemImage: "sidebar.right")
            }
            .help("Show or hide photo information (⌘⌥I)")
            .keyboardShortcut("i", modifiers: [.command, .option])
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        let group = DispatchGroup()
        // loadObject completions arrive on arbitrary queues — appending to a
        // shared array from them is a data race on multi-file drops, so each
        // append is funneled through one serial queue.
        let collectQueue = DispatchQueue(label: "lumen.drop.collect")
        var urls: [URL] = []
        for provider in providers {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                collectQueue.async {
                    if let url { urls.append(url) }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            model.importURLs(urls)
        }
        return true
    }
}
