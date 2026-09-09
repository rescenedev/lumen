import SwiftUI

struct PhotoAction: Identifiable {
    let id = UUID()
    var title: String
    var enabled = true
    var destructive = false
    var children: [PhotoAction]? = nil
    var run: (() -> Void)? = nil
    static var separator: PhotoAction { PhotoAction(title: "") }
}

/// Both AppKit and SwiftUI menus render this same capability-aware action tree.
@MainActor
enum PhotoActions {
    static func items(for photo: Photo, model: AppModel) -> [PhotoAction] {
        let targets = model.actionTargets(for: photo)
        let files = targets.filter { !$0.isAsset }
        let batch = targets.count > 1
        let editable = !model.isFileOperationBusy && !model.isStorageBusy && model.storageIssue == nil
        func action(_ title: String, enabled: Bool = true, destructive: Bool = false,
                    _ run: @escaping () -> Void) -> PhotoAction {
            PhotoAction(title: title, enabled: enabled, destructive: destructive, run: run)
        }
        var rows: [PhotoAction] = []
        if !batch {
            rows.append(action("Open") { model.openViewer(photo) })
            if !photo.isAsset {
                rows.append(action("Quick Look") { QuickLookPreview.shared.show(urls: [photo.url], startAt: 0) })
                rows.append(action("Crop & Resize…", enabled: editable) { model.startEdit(photo) })
            }
        }
        if targets.count == 2 { rows.append(action("Compare") { model.openCompare(targets) }) }
        if files.count >= 2 { rows.append(action("Combine Files into One…", enabled: editable) { model.startCombine(files) }) }
        if batch && !files.isEmpty { rows.append(action("Resize \(files.count) Files…", enabled: editable) { model.startBatchResize(files) }) }
        rows.append(.separator)
        let favorite = batch ? "Toggle Favorite" : (model.isFavorite(photo) ? "Remove from Favorites" : "Add to Favorites")
        rows.append(action(favorite, enabled: editable) { model.toggleFavorites(targets) })
        rows.append(action(batch ? "Toggle Reject" : (model.isRejected(photo) ? "Unreject" : "Reject"), enabled: editable) { model.toggleRejected(targets) })
        rows.append(PhotoAction(title: "Review Status", enabled: editable, children: ReviewState.allCases.map { state in
            action(state.title) { model.setReviewState(state, photos: targets) }
        }))
        rows.append(PhotoAction(title: "Rating", enabled: editable, children:
            [action("None") { model.setRating(0, for: targets) }] + (1...5).map { rating in
                action(String(repeating: "★", count: rating)) { model.setRating(rating, for: targets) }
            }))
        rows.append(PhotoAction(title: "Label", enabled: editable, children: ColorLabel.allCases.map { label in
            action(label.title) { model.setLabel(label, for: targets) }
        }))
        rows.append(PhotoAction(title: "Add to Album", enabled: editable, children:
            [action("New Album…") { model.startNewAlbum(with: targets) }] + model.albums.map { album in
                action(album.name) { model.addToAlbum(album.id, photos: targets) }
            }))
        if case .album(let id) = model.committedSidebar {
            rows.append(action("Remove from Album", enabled: editable) { model.removeFromAlbum(id, photos: targets) })
        }
        rows.append(.separator)
        rows.append(action("Share Files…", enabled: files.count == targets.count) { model.share(files) })
        rows.append(PhotoAction(title: "Export", children: [
            action("Originals…") { model.exportOriginals(targets) },
            action("Resized 1024px…") { model.exportResized(targets, maxPixel: 1024) },
            action("Resized 2048px…") { model.exportResized(targets, maxPixel: 2048) },
            action("As Zip…") { model.exportZip(targets) }
        ]))
        if !photo.isAsset && !batch {
            rows.append(action("Set as Wallpaper") { model.setWallpaper(photo) })
            rows.append(action("Open in Default App") { model.openWithDefaultApp(photo) })
        }
        if !files.isEmpty {
            rows.append(action(batch ? "Rename \(files.count) Files…" : "Rename…", enabled: editable) { model.startRename(files) })
            rows.append(action("Reveal Files in Finder") { model.revealInFinder(files) })
            rows.append(action("Copy Files") { model.copyToPasteboard(files) })
            rows.append(.separator)
            rows.append(action("Move \(files.count) \(files.count == 1 ? "Photo" : "Photos") to Lumen Trash", enabled: editable, destructive: true) {
                model.requestDeletion(files)
            })
        }
        return rows
    }
}
