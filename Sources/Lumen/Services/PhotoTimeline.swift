import Foundation

/// Import time is catalog metadata; capture time prefers EXIF/PhotoKit and
/// explicitly falls back to the file's creation date for older/unindexed files.
enum PhotoTimeline {
    static func captureDate(_ photo: Photo, exif: [String: ExifInfo]) -> Date? {
        exif[photo.url.path]?.dateTaken ?? photo.creationDate
    }
    static func recentlyImported(_ photo: Photo, catalog: [String: PhotoCatalogEntry], now: Date) -> Bool {
        guard let imported = catalog[photo.url.path]?.importedAt else { return false }
        return imported >= now.addingTimeInterval(-30 * 86_400) && imported <= now
    }
    static func sorted(_ photos: [Photo], order: SortOrder, exif: [String: ExifInfo]) -> [Photo] {
        guard order == .dateNewest || order == .dateOldest else { return order.sorted(photos) }
        // Decode URL paths and dates once, not on every O(n log n) comparison.
        let keyed = photos.map { (photo: $0, date: captureDate($0, exif: exif), key: $0.url.absoluteString) }
        return keyed.sorted {
            if $0.date == $1.date { return $0.key < $1.key }
            guard let a = $0.date else { return false }
            guard let b = $1.date else { return true }
            return order == .dateNewest ? a > b : a < b
        }.map(\.photo)
    }
}

enum PhotoSources {
    static func combined(files: [Photo], assets: [Photo], albumAssets: [Photo] = []) -> [Photo] {
        if assets.isEmpty && albumAssets.isEmpty { return files }
        var seen = Set<URL>()
        let extra = (assets + albumAssets).filter { seen.insert($0.id).inserted }
        return files + extra
    }
}
