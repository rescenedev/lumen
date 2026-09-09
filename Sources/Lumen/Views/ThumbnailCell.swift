import SwiftUI

/// One cell in the photo grid: a square thumbnail with a favorite badge,
/// selection ring, rating, and color label. Value-based + `Equatable` so that
/// a selection or favorite change only re-renders the cells that changed.
struct ThumbnailCell: View, Equatable {
    let photo: Photo
    let isSelected: Bool
    let isFavorite: Bool
    let rating: Int
    let label: ColorLabel
    let size: Double
    var showFilename = true

    static func == (lhs: ThumbnailCell, rhs: ThumbnailCell) -> Bool {
        lhs.photo == rhs.photo
        && lhs.isSelected == rhs.isSelected
        && lhs.isFavorite == rhs.isFavorite
        && lhs.rating == rhs.rating
        && lhs.label == rhs.label
        && lhs.size == rhs.size
        && lhs.showFilename == rhs.showFilename
    }

    var body: some View {
        VStack(spacing: 5) {
            thumbnail
            if showFilename {
                Text(photo.filename)
                    .font(.caption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(isSelected ? .primary : .secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
    }

    private var thumbnail: some View {
        AsyncThumbnail(url: photo.url, mtime: photo.cacheMtime,
                       maxPixel: ThumbnailCache.tier(forPointSize: size))
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor : Color.black.opacity(0.08),
                                  lineWidth: isSelected ? 3 : 1)
            )
            .overlay(alignment: .bottomLeading) {
                if let color = label.color {
                    Circle().fill(color).frame(width: 9, height: 9)
                        .overlay(Circle().strokeBorder(.white.opacity(0.85)))
                        .padding(7)
                }
            }
            .overlay(alignment: .bottom) {
                if rating > 0 {
                    HStack(spacing: 1) {
                        ForEach(0..<rating, id: \.self) { _ in
                            Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.yellow)
                        }
                    }
                    .padding(.horizontal, 5).padding(.vertical, 3)
                    .background(.black.opacity(0.45), in: Capsule())
                    .padding(.bottom, 6)
                }
            }
            .overlay(alignment: .topTrailing) {
                if isFavorite {
                    Image(systemName: "heart.fill")
                        .font(.caption)
                        .foregroundStyle(.white)
                        .padding(5)
                        .background(.black.opacity(0.5), in: Circle())
                        .padding(6)
                        .shadow(radius: 2)
                }
            }

    }
}
