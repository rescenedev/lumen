import Foundation

enum ReviewState: String, Codable, CaseIterable, Sendable {
    case unreviewed, reviewed, hold
    var title: String {
        switch self {
        case .unreviewed: return "Not Reviewed"
        case .reviewed: return "Reviewed"
        case .hold: return "On Hold"
        }
    }
}

struct PhotoCatalogEntry: Codable, Equatable, Sendable {
    var importedAt: Date?
    var reviewState: ReviewState = .unreviewed
    var reviewedAt: Date?
}
