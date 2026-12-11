import AppKit

/// One cell of the grid: an application or a folder of applications.
///
/// The grid does not care what a cell holds — it draws an icon and a name
/// and reports back what the user did with it. A folder draws the icons of
/// the applications it holds instead of an icon of its own.
final class GridEntry {

    enum Kind {
        case application
        case folder
    }

    /// The identifier of the entry inside the layout.
    let id: String
    /// The name that is drawn below the icon.
    let name: String
    let kind: Kind
    /// The application of an application entry.
    let app: AppItem?
    /// The applications inside a folder entry.
    let folderApps: [AppItem]

    init(app: AppItem) {
        self.id = LauncherLayout.appEntryID(app.stableID)
        self.name = app.name
        self.kind = .application
        self.app = app
        self.folderApps = []
    }

    init(folder: LauncherFolder, apps: [AppItem]) {
        self.id = LauncherLayout.folderEntryID(folder.id)
        self.name = folder.name
        self.kind = .folder
        self.app = nil
        self.folderApps = apps
    }

    /// The icon of the application. A folder has no icon of its own — it is
    /// drawn from the applications inside it.
    var icon: NSImage? { app?.icon }

    /// Whether everything that has to be drawn is there.
    var isReady: Bool {
        switch kind {
        case .application: return app?.icon != nil
        case .folder: return folderApps.allSatisfy { $0.icon != nil }
        }
    }

    func loadIconIfNeeded() {
        app?.loadIconIfNeeded()
        for item in folderApps { item.loadIconIfNeeded() }
    }
}
