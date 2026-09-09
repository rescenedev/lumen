import Foundation

struct ReviewProgress: Equatable, Sendable {
    var total = 0
    var reviewed = 0
    var held = 0
    var rejected = 0
    var unreviewed: Int { max(0, total - reviewed - held) }
    var summary: String { "\(reviewed) reviewed · \(held) on hold · \(unreviewed) remaining · \(rejected) rejected" }
}

enum PhotoReview {
    static func progress(_ photos: [Photo], catalog: [String: PhotoCatalogEntry], metadata: [String: PhotoMeta]) -> ReviewProgress {
        var result = ReviewProgress(total: photos.count)
        for photo in photos {
            switch catalog[photo.url.path]?.reviewState ?? .unreviewed {
            case .reviewed: result.reviewed += 1
            case .hold: result.held += 1
            case .unreviewed: break
            }
            if metadata[photo.url.path]?.rejected == true { result.rejected += 1 }
        }
        return result
    }
}

/// Shared with the viewer's actual timer; an open native menu holds the tools.
enum ViewerChromePolicy {
    static func shouldHide(now: Date, lastInteraction: Date, overControls: Bool, menuDepth: Int) -> Bool {
        !overControls && menuDepth == 0 && now.timeIntervalSince(lastInteraction) > 3
    }
}
