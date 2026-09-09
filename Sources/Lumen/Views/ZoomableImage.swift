import SwiftUI

struct ZoomableImage: View {
    let url: URL
    var mtime: TimeInterval = 0
    var actualPixels = false
    var actualZoomRequest = 0
    @Binding var scale: CGFloat
    @Binding var lastScale: CGFloat
    @Binding var offset: CGSize
    @Binding var lastOffset: CGSize
    @Binding var loadedSize: CGSize?
    @Binding var originalSize: CGSize?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var image: NSImage?
    @State private var loading = true
    @State private var failure: String?
    @State private var retry = 0
    @State private var wantsOriginal = false
    @State private var appliedZoomRequest = 0
    @Binding var viewport: CGSize

    private struct Request: Hashable {
        var url: URL
        var mtime: TimeInterval
        var original: Bool
        var zoom: Int
        var retry: Int
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                if let image {
                    Image(nsImage: image)
                        .resizable().aspectRatio(contentMode: .fit)
                        .scaleEffect(scale).offset(offset)
                        .gesture(magnification).simultaneousGesture(panGesture)
                        .onTapGesture(count: 2) { toggleZoom() }
                } else if let failure {
                    ContentUnavailableView {
                        Label("Photo Unavailable", systemImage: "photo.badge.exclamationmark")
                    } description: { Text(failure) } actions: { recoveryActions }
                } else { ProgressView("Loading photo…").tint(.white) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) {
                if image != nil, let failure {
                    VStack(spacing: 8) {
                        Text("Preview only · \(failure)").font(.callout).multilineTextAlignment(.center)
                        recoveryActions
                    }
                    .padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10)).padding(16)
                } else if image != nil, loading {
                    ProgressView("Loading original…").controlSize(.small)
                        .padding(10).background(.regularMaterial, in: Capsule()).padding(16)
                }
            }
            .onAppear { viewport = proxy.size }
            .onChange(of: proxy.size) { _, size in viewport = size }
        }
        .task(id: Request(url: url, mtime: mtime, original: actualPixels || wantsOriginal,
                          zoom: actualZoomRequest, retry: retry)) {
            loading = true; failure = nil
            if image == nil, let cached = ThumbnailCache.shared.cached(for: url, maxPixel: ThumbnailCache.gridMaxPixel) {
                image = cached; loadedSize = cached.size
            }
            do {
                let result = try await FullImageLoader.shared.load(for: url, mtime: mtime,
                                                                  actualPixels: actualPixels || wantsOriginal)
                try Task.checkCancellation()
                image = result.image; loadedSize = result.image.size; originalSize = result.originalSize
                if actualPixels, appliedZoomRequest != actualZoomRequest, viewport.width > 0, viewport.height > 0 {
                    scale = max(result.originalSize.width / viewport.width,
                                result.originalSize.height / viewport.height) / displayScale
                    lastScale = scale; offset = .zero; lastOffset = .zero
                    appliedZoomRequest = actualZoomRequest
                }
                loading = false
            } catch is CancellationError {
                // The next photo/request owns the UI now.
            } catch {
                guard !Task.isCancelled else { return }
                failure = error.localizedDescription; loading = false
            }
        }
        .onChange(of: scale) { _, value in
            if value <= 1 && !actualPixels { wantsOriginal = false }
            else if value > 1.25 { wantsOriginal = true }
        }
        .onChange(of: actualPixels) { _, value in
            if !value { wantsOriginal = false }
        }
    }

    private var recoveryActions: some View {
        HStack {
            Button("Retry") { retry += 1 }
            if url.scheme != Photo.assetScheme {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.fixedSize()
            }
        }
    }

    private var magnification: some Gesture {
        MagnifyGesture().onChanged { scale = min(32, max(0.05, lastScale * $0.magnification)) }
            .onEnded { _ in lastScale = scale; if scale <= 1 { resetPan() } }
    }
    private var panGesture: some Gesture {
        DragGesture().onChanged {
            guard scale > 1 else { return }
            let x = lastOffset.width + $0.translation.width
            let y = lastOffset.height + $0.translation.height
            let maxX = viewport.width * (scale - 1) / 2
            let maxY = viewport.height * (scale - 1) / 2
            offset = CGSize(width: min(maxX, max(-maxX, x)), height: min(maxY, max(-maxY, y)))
        }.onEnded { _ in lastOffset = offset }
    }
    private func toggleZoom() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
            scale = scale == 1 ? 2.5 : 1; lastScale = scale; resetPan()
        }
    }
    private func resetPan() { offset = .zero; lastOffset = .zero }
}
