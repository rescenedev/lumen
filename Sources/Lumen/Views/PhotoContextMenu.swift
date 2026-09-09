import SwiftUI

struct PhotoContextMenu: View {
    @Environment(AppModel.self) private var model
    let photo: Photo
    var body: some View { PhotoActionRows(items: PhotoActions.items(for: photo, model: model)) }
}

private struct PhotoActionRows: View {
    let items: [PhotoAction]
    var body: some View {
        ForEach(items) { item in
            if item.title.isEmpty { Divider() }
            else if let children = item.children {
                Menu(item.title) { PhotoActionRows(items: children) }.disabled(!item.enabled)
            } else {
                Button(item.title, role: item.destructive ? .destructive : nil) { item.run?() }
                    .disabled(!item.enabled)
            }
        }
    }
}
