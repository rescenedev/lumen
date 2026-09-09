import SwiftUI

/// Full-window single-photo viewer presented as an overlay. Supports zoom,
/// pan, keyboard + on-screen navigation, favoriting, and a slideshow.
struct ViewerView: View {
    @Environment(AppModel.self) private var model
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.displayScale) private var displayScale
    @State private var activity = ChromeActivity()

    // Pointer updates don't invalidate the photo view on every mouse movement.
    private final class ChromeActivity {
        var lastInteraction = Date()
        var overControls = false
        var menuDepth = 0
    }

    // Zoom & pan state
    @State private var scale: CGFloat = 1
    @State private var lastScale: CGFloat = 1
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    // Slideshow. A 0.5s tick checks elapsed time against the user's interval
    // setting — the previous fixed 3.5s Timer.publish ignored the Settings
    // slider entirely (the preference was dead).
    @State private var isPlaying = false
    @State private var chromeVisible = true
    @State private var lastAdvance = Date.distantPast

    private let timer = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()

    @State private var containerSize: CGSize = .zero
    @State private var imageViewport = CGSize.zero
    @State private var loadedOriginalSize: CGSize?
    @State private var actualPixels = false
    @State private var actualZoomRequest = 0
    @State private var loadedImageSize: CGSize?   // actual pixel size of the shown image

    // "V" toggles the neighbouring photo previews at the left/right edges so
    // the viewer shows a single image. Persisted across launches.
    @AppStorage("lumen.viewerEdgePreviews") private var edgePreviewsEnabled = false

    // One-time culling-shortcuts hint, shown on the very first viewer open.
    @State private var showCullingHint = false
    private static let cullingHintKey = "lumen.cullingHintShown"

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
                .onTapGesture {
                    if chromeVisible { chromeVisible = false } else { revealControls() }
                }
                .background(GeometryReader { proxy in
                    Color.clear
                        .onAppear { containerSize = proxy.size }
                        .onChange(of: proxy.size) { _, size in containerSize = size }
                })

            if let photo = model.currentViewerPhoto {
                if let secondary = model.compareSecondary {
                    compareArea(primary: photo, secondary: secondary)
                } else {
                    imageArea(for: photo)
                }

                if model.showExifOverlay {
                    exifOverlay(for: photo)
                }

                if isPlaying {
                    slideshowIndicator
                }

                if chromeVisible {
                    navigationButtons.transition(.opacity)
                    bottomBar(for: photo).transition(.opacity)
                }

                if showCullingHint {
                    cullingHint
                }
            }
        }
        .preferredColorScheme(.dark)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: chromeVisible)
        .onContinuousHover { phase in
            if case .active = phase { revealControls() }
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear { focused = true }
        .onAppear {
            guard !UserDefaults.standard.bool(forKey: Self.cullingHintKey) else { return }
            UserDefaults.standard.set(true, forKey: Self.cullingHintKey)
            withAnimation(.easeOut(duration: 0.3)) { showCullingHint = true }
            Task {
                try? await Task.sleep(for: .seconds(5))
                withAnimation(.easeInOut(duration: 0.8)) { showCullingHint = false }
            }
        }
        .onChange(of: model.viewerIndex) { _, _ in
            resetZoom()
            revealControls()
            loadedImageSize = nil
            prefetchNeighbors()
        }
        .onAppear { prefetchNeighbors() }
        .onChange(of: model.metaRevision) { _, _ in model.refreshReviewProgress() }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) { _ in
            activity.menuDepth += 1
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            activity.menuDepth = max(0, activity.menuDepth - 1)
            activity.lastInteraction = Date()
        }
        .onReceive(timer) { now in
            if chromeVisible, !showCullingHint, !model.showShortcuts, !model.showEditor,
               ViewerChromePolicy.shouldHide(now: now, lastInteraction: activity.lastInteraction,
                                             overControls: activity.overControls, menuDepth: activity.menuDepth) {
                chromeVisible = false
            }
            guard isPlaying, now.timeIntervalSince(lastAdvance) >= model.slideshowInterval else { return }
            lastAdvance = now
            advanceSlideshow()
        }
        .onKeyPress(.escape) {
            if model.showShortcuts { model.showShortcuts = false } else { model.closeViewer() }
            return .handled
        }
        .onKeyPress(.leftArrow) { model.viewerStep(-1); return .handled }
        .onKeyPress(.rightArrow) { model.viewerStep(1); return .handled }
        .onKeyPress(.space) { model.favoriteAndAdvanceViewer(); return .handled }
        .onKeyPress(KeyEquivalent("p")) { toggleSlideshow(); return .handled }
        .onKeyPress(KeyEquivalent("=")) { zoom(by: 1.4); return .handled }
        .onKeyPress(KeyEquivalent("-")) { zoom(by: 1 / 1.4); return .handled }
        .onKeyPress(KeyEquivalent("0")) { resetZoom(); return .handled }
        .onKeyPress(KeyEquivalent("f")) { favoriteCurrent(); return .handled }
        .onKeyPress(KeyEquivalent("x")) { rejectCurrent(); return .handled }
        .onKeyPress(KeyEquivalent("i")) { model.showExifOverlay.toggle(); return .handled }
        .onKeyPress(KeyEquivalent("v")) {
            withAnimation(.easeInOut(duration: 0.2)) { edgePreviewsEnabled.toggle() }
            return .handled
        }
        // Backspace arrives as DEL (\u{7F}), not KeyEquivalent.delete (\u{8}) —
        // match every delete variant or the key looks dead.
        .onKeyPress(keys: [.delete, .deleteForward, KeyEquivalent("\u{7F}")]) { _ in
            deleteCurrent(); return .handled
        }
        .onKeyPress(keys: ["0", "1", "2", "3", "4", "5"]) { press in
            if let n = Int(String(press.key.character)), let photo = model.currentViewerPhoto {
                model.setRating(n, for: [photo])
                return .handled
            }
            return .ignored
        }
    }

    // MARK: - Image area

    private func imageArea(for photo: Photo) -> some View {
        ZoomableImage(url: photo.url, mtime: photo.cacheMtime,
                      actualPixels: actualPixels, actualZoomRequest: actualZoomRequest,
                      scale: $scale,
                      lastScale: $lastScale,
                      offset: $offset,
                      lastOffset: $lastOffset,
                      loadedSize: $loadedImageSize, originalSize: $loadedOriginalSize, viewport: $imageViewport)
            .id(photo.url)
            .contextMenu { PhotoContextMenu(photo: photo) }
    }

    private func compareArea(primary: Photo, secondary: Photo) -> some View {
        HStack(spacing: 2) {
            comparePane(primary)
            Divider().overlay(.white.opacity(0.4))
            comparePane(secondary)
        }
    }

    private func comparePane(_ photo: Photo) -> some View {
        ZStack(alignment: .bottom) {
            CompareImage(url: photo.url)
            Text(photo.filename)
                .font(.caption).foregroundStyle(.white).lineLimit(1)
                .padding(6).background(.black.opacity(0.5), in: Capsule()).padding(8)
        }
    }

    private func exifOverlay(for photo: Photo) -> some View {
        let info = model.exif[photo.url.path]
        return VStack(alignment: .leading, spacing: 4) {
            ratingStars(for: photo)
            if let info {
                if let w = info.pixelWidth, let h = info.pixelHeight {
                    overlayRow("Dimensions", "\(w) × \(h)")
                }
                if let cam = info.cameraModel { overlayRow("Camera", cam) }
                if let date = info.dateTaken { overlayRow("Taken", Format.dateString(date)) }
                if info.hasGPS { overlayRow("Location", "GPS tagged") }
            }
            overlayRow("Size", Format.size(photo.byteSize))
        }
        .font(.caption)
        .foregroundStyle(.white)
        .padding(12)
        .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 10))
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .allowsHitTesting(false)
    }

    private func ratingStars(for photo: Photo) -> some View {
        let rating = model.rating(photo)
        return HStack(spacing: 2) {
            ForEach(1...5, id: \.self) { i in
                Image(systemName: i <= rating ? "star.fill" : "star")
                    .foregroundStyle(i <= rating ? .yellow : .white.opacity(0.5))
            }
        }
        .padding(.bottom, 2)
    }

    private func overlayRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 8) {
            Text(label).foregroundStyle(.white.opacity(0.6)).frame(width: 80, alignment: .leading)
            Text(value)
        }
    }

    // MARK: - Culling hint

    /// One-time keyboard cheat sheet for culling, floating above the bottom
    /// bar. Purely informational — never intercepts clicks or keys.
    private var cullingHint: some View {
        HStack(spacing: 16) {
            hintItem("Space", "Favorite + next")
            hintItem("X", "Reject + next")
            hintItem("1–5", "Rate")
            hintItem("← →", "Navigate")
            hintItem("⌫", "Delete")
        }
        .padding(.horizontal, 18).padding(.vertical, 10)
        .background(.black.opacity(0.6), in: Capsule())
        .overlay(Capsule().strokeBorder(.white.opacity(0.15)))
        .padding(.bottom, 96)   // clears the bottom toolbar
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .transition(.opacity.combined(with: .move(edge: .bottom)))
        .allowsHitTesting(false)
    }

    private func hintItem(_ key: String, _ label: String) -> some View {
        HStack(spacing: 6) {
            Text(key)
                .font(.caption.weight(.semibold).monospaced())
                .foregroundStyle(.white)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(.white.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))
            Text(label)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.8))
        }
    }

    private func showExifOverlayToggle() { model.showExifOverlay.toggle() }

    // MARK: - Chrome

    private var prevPhoto: Photo? {
        guard let i = model.viewerIndex, i > 0 else { return nil }
        return model.viewerPhotos[i - 1]
    }

    private var nextPhoto: Photo? {
        guard let i = model.viewerIndex, i < model.viewerPhotos.count - 1 else { return nil }
        return model.viewerPhotos[i + 1]
    }

    /// Width of the black bar beside a fitted portrait image, so the edge
    /// previews can grow to fill it. Returns 0 when the image fills the width.
    private var sideMargin: CGFloat {
        // Use the actually-loaded image's size (EXIF index may be incomplete).
        guard containerSize.width > 0, containerSize.height > 0,
              let isz = loadedImageSize, isz.width > 0, isz.height > 0 else { return 0 }
        let imageAspect = isz.width / isz.height
        let containerAspect = containerSize.width / containerSize.height
        guard imageAspect < containerAspect else { return 0 }
        let displayedWidth = containerSize.height * imageAspect
        return max(0, (containerSize.width - displayedWidth) / 2)
    }

    /// Edge-preview thumbnail size: grows to fill a wide side margin (leaving
    /// breathing room on both sides), capped.
    private var edgeThumbSize: CGFloat {
        max(120, min(sideMargin - 48, 400))
    }

    private var navigationButtons: some View {
        HStack {
            edgeButton(photo: prevPhoto, chevron: "chevron.left", enabled: model.canStepBack) {
                model.viewerStep(-1)
            }
            Spacer()
            edgeButton(photo: nextPhoto, chevron: "chevron.right", enabled: model.canStepForward) {
                model.viewerStep(1)
            }
        }
        .padding(.horizontal, 20)
    }

    /// Only show the preview thumbnail when the side margin can hold it without
    /// overlapping the main photo; otherwise show just the chevron button.
    private var showEdgeThumb: Bool { edgePreviewsEnabled && sideMargin >= 150 }

    private func edgeButton(photo: Photo?, chevron: String, enabled: Bool,
                            action: @escaping () -> Void) -> some View {
        let size = edgeThumbSize
        return Button(action: action) {
            ZStack {
                if showEdgeThumb, let photo {
                    AsyncThumbnail(url: photo.url, mtime: photo.cacheMtime)
                        .frame(width: size, height: size)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(.white.opacity(0.4), lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(0.5), radius: 6)
                }
                Image(systemName: chevron)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 40)
                    .background(.ultraThinMaterial, in: Circle())
            }
        }
        .buttonStyle(.plain)
        .onHover { activity.overControls = $0 }
        .opacity(enabled ? 1 : 0)
        .disabled(!enabled)
        .accessibilityLabel(chevron == "chevron.left" ? "Previous photo" : "Next photo")
        .animation(.easeInOut(duration: 0.2), value: size)
    }

    private var zoomLabel: String {
        if abs(scale - 1) < 0.01 && !actualPixels { return "Fit" }
        guard let original = loadedOriginalSize, original.width > 0, original.height > 0,
              imageViewport.width > 0, imageViewport.height > 0 else { return String(format: "%.1f×", scale) }
        let fit = min(imageViewport.width / original.width, imageViewport.height / original.height)
        return "\(Int((scale * fit * displayScale * 100).rounded()))%"
    }

    private func bottomBar(for photo: Photo) -> some View {
        HStack(spacing: 16) {
            HStack(spacing: 4) {
                toolButton("Zoom Out (−)", "minus.magnifyingglass") { zoom(by: 1 / 1.4) }
                Button { resetZoom() } label: {
                    Text(zoomLabel)
                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                        .frame(width: 48, height: 34)
                }
                .buttonStyle(.plain)
                .help("Fit photo to window (0)")
                toolButton("Zoom In (+)", "plus.magnifyingglass") { zoom(by: 1.4) }
                Button("1:1") { actualPixels = true; actualZoomRequest += 1 }
                    .buttonStyle(.plain).help("Actual Pixels")
                    .accessibilityLabel("Actual Pixels")
            }
            Divider().frame(height: 20)
            toolButton(isPlaying ? "Pause Slideshow (P)" : "Start Slideshow (P)",
                       isPlaying ? "pause.fill" : "play.fill") { toggleSlideshow() }
            Divider().frame(height: 20)
            HStack(spacing: 0) {
                ForEach(1...5, id: \.self) { rating in
                    Button {
                        model.setRating(model.rating(photo) == rating ? 0 : rating, for: [photo])
                    } label: {
                        Image(systemName: rating <= model.rating(photo) ? "star.fill" : "star")
                            .foregroundStyle(rating <= model.rating(photo) ? .yellow : .secondary)
                            .frame(width: 30, height: 34)
                    }
                    .buttonStyle(.plain)
                    .help("Rate \(rating) stars")
                    .accessibilityLabel("\(rating) stars")
                }
            }
            Divider().frame(height: 20)
            Menu {
                Button("Mark Reviewed & Next") { model.setReviewState(.reviewed, photos: [photo], advance: true) }
                Button("Put on Hold & Next") { model.setReviewState(.hold, photos: [photo], advance: true) }
                Button("Mark Not Reviewed") { model.setReviewState(.unreviewed, photos: [photo]) }
            } label: {
                Label(model.reviewState(photo).title, systemImage: "checkmark.circle")
            }
            .fixedSize()
            toolButton("Photo Information (I)", "info.circle") { showExifOverlayToggle() }
            if !photo.isAsset {
                toolButton("Crop & Resize", "crop") { model.startEdit(photo) }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .overlay(alignment: .top) {
            if model.isReviewing {
                Text(model.reviewProgress.summary).font(.caption)
                    .padding(8).background(.regularMaterial, in: Capsule()).offset(y: -38)
            }
        }
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .onHover { activity.overControls = $0 }
        .padding(.bottom, 20)
        .frame(maxHeight: .infinity, alignment: .bottom)
    }

    private func toolButton(_ title: String, _ symbol: String, tint: Color = .primary,
                            action: @escaping () -> Void) -> some View {
        Button {
            revealControls()
            action()
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }

    private func revealControls() {
        activity.lastInteraction = Date()
        if !chromeVisible { chromeVisible = true }
    }

    // MARK: - Slideshow indicator

    /// Badge pinned to the top edge while the slideshow runs — it stays up even
    /// when the chrome is hidden, so the mode is never invisible. The ring
    /// drains over the user's interval, previewing the next advance.
    private var slideshowIndicator: some View {
        TimelineView(.animation(minimumInterval: 1 / 20)) { context in
            let elapsed = context.date.timeIntervalSince(lastAdvance)
            let progress = min(max(elapsed / max(model.slideshowInterval, 0.1), 0), 1)
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .strokeBorder(.white.opacity(0.25), lineWidth: 2.5)
                    Circle()
                        .trim(from: 0, to: progress)
                        .stroke(.yellow, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    Image(systemName: "play.fill")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.yellow)
                }
                .frame(width: 20, height: 20)

                Text("Slideshow")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                Text(String(format: "%.1fs", model.slideshowInterval))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.65))
                Text("P to stop")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.5))
            }
            .padding(.horizontal, 16).padding(.vertical, 9)
            .background(.black.opacity(0.55), in: Capsule())
            .overlay(Capsule().strokeBorder(.yellow.opacity(0.35)))
        }
        .padding(.top, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .transition(.opacity.combined(with: .move(edge: .top)))
        .allowsHitTesting(false)
    }

    // MARK: - Actions

    private func prefetchNeighbors() {
        FullImageLoader.shared.prefetch([prevPhoto, nextPhoto].compactMap { $0 })
    }

    private func favoriteCurrent() {
        if let photo = model.currentViewerPhoto { model.toggleFavorite(photo) }
    }

    /// Reject (X): flag to discard and advance, so you can cull without lifting
    /// your hand off the keyboard.
    private func rejectCurrent() {
        guard let photo = model.currentViewerPhoto else { return }
        model.toggleRejected([photo])
        if model.canStepForward { model.viewerStep(1) }
    }

    private func deleteCurrent() {
        if isPlaying { isPlaying = false }
        if let photo = model.currentViewerPhoto { model.requestDeletion([photo]) }
    }

    private func toggleSlideshow() {
        withAnimation(.easeInOut(duration: 0.2)) { isPlaying.toggle() }
        if isPlaying { resetZoom(); lastAdvance = Date() }
        model.showToast(isPlaying ? "Slideshow started" : "Slideshow stopped")
    }

    private func advanceSlideshow() {
        if model.canStepForward {
            model.viewerStep(1)
        } else if !model.viewerPhotos.isEmpty {
            model.viewerIndex = 0 // loop — only when there's something to show
        }
    }

    private func zoom(by factor: CGFloat) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            scale = min(32, max(0.05, scale * factor))
            lastScale = scale
            if scale <= 1 { offset = .zero; lastOffset = .zero }
        }
    }

    private func resetZoom() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
            actualPixels = false
            scale = 1; lastScale = 1; offset = .zero; lastOffset = .zero
        }
    }
}
