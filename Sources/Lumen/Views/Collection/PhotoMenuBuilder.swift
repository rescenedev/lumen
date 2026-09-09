import AppKit

/// NSMenuItem that runs a closure (so we can build menus without @objc targets).
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError() }
    @objc private func invoke() { handler() }
}

/// Native AppKit rendering of the shared photo action tree.
@MainActor
enum PhotoMenuBuilder {
    static func build(for photo: Photo, model: AppModel) -> NSMenu {
        makeMenu(PhotoActions.items(for: photo, model: model))
    }
    private static func makeMenu(_ actions: [PhotoAction]) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for action in actions {
            if action.title.isEmpty { menu.addItem(.separator()); continue }
            let item: NSMenuItem
            if let children = action.children {
                item = NSMenuItem(title: action.title, action: nil, keyEquivalent: "")
                item.submenu = makeMenu(children)
            } else {
                item = ClosureMenuItem(action.title) { action.run?() }
            }
            item.isEnabled = action.enabled
            menu.addItem(item)
        }
        return menu
    }
}
