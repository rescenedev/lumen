import SwiftUI

/// A simple full-image view (fit, no zoom) used in side-by-side compare mode.
struct CompareImage: View {
    let url: URL
    @State private var image: NSImage?
    @State private var error: String?
    @State private var retry = 0

    var body: some View {
        ZStack {
            Color.black
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else if let error {
                VStack(spacing: 12) {
                    Text(error).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    Button("Retry") { retry += 1 }
                }.padding(24)
            } else {
                ProgressView().tint(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(url.absoluteString)|\(retry)") {
            image = nil; error = nil
            do {
                let loaded = try await FullImageLoader.shared.load(for: url)
                try Task.checkCancellation()
                image = loaded.image
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
