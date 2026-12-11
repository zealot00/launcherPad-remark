import AppKit

/// Owns the launcher window and all of its behaviour: showing, hiding,
/// searching, keyboard navigation, folders and launching applications.
final class LauncherController: NSObject {

    /// What the grid is showing: the root page or the content of a folder.
    private enum LaunchView {
        case root
        case folder(String)

        /// The identifier of the folder, nil on the root page.
        var folderID: String? {
            if case .folder(let id) = self { return id }
            return nil
        }
    }

    private let panel = LauncherPanel()
    private var rootView = LauncherRootView()
    private var items: [AppItem] = []
    /// The catalogue by identifier — the layout refers to the applications
    /// by their identifier, not by their place in the list.
    private var appsByID: [String: AppItem] = [:]
    private var keyMonitor: Any?
    private var didMarkInteractive = false
    private let store = SettingsStore.shared
    private let layoutStore = LayoutStore.shared
    /// The view the grid is showing right now.
    private var currentView: LaunchView = .root
    /// The actions of the context menu have to stay alive while the menu is
    /// open — the target of a menu item is only a weak reference.
    private var menuActions: [MenuAction] = []
    private var lastSpotlightSetting: Bool = true
    private var screenshotPath: String?
    private var screenshotQuery: String = ""
    private var screenshotPage: Int = 0
    /// Screenshots always use the primary display so that they do not depend
    /// on where the mouse happens to be.
    private var preferPrimaryScreen = false

    var isVisible: Bool { panel.isVisible }

    // MARK: - Setup

    func start(screenshotPath: String?, screenshotQuery: String = "", screenshotPage: Int = 0) {
        self.screenshotPath = screenshotPath
        self.screenshotQuery = screenshotQuery
        self.screenshotPage = screenshotPage
        self.preferPrimaryScreen = screenshotPath != nil

        panel.styleMask = [.borderless]
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.animationBehavior = .none
        // Just below the Dock (window layer 20) and the menu bar (24), so the
        // launcher covers the desktop but leaves the Dock alone.
        panel.level = NSWindow.Level(rawValue: 19)
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = rootView

        rootView.grid.delegate = self
        rootView.searchBar.onTextChange = { [weak self] text in
            self?.refreshGrid()
        }
        rootView.searchBar.onSubmit = { [weak self] in
            self?.rootView.grid.launchSelection()
        }
        rootView.folderHeader.onBack = { [weak self] in
            self?.leaveFolder()
        }

        installKeyMonitor()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationDidBecomeActive),
            name: NSApplication.didBecomeActiveNotification,
            object: nil)
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(settingsDidChange),
            name: .launcherSettingsDidChange,
            object: nil)

        applySettings(store.settings)
        lastSpotlightSetting = store.settings.spotlightIntegration
        reload()

        // Render the blurred wallpaper up front so the very first opening
        // already shows it instead of a black background.
        let screen = targetScreen()
        WallpaperProvider.background(for: screen) { [weak self] image in
            self?.rootView.setBackground(image)
            StartupClock.mark("wallpaper applied")
        }
    }

    /// Rescans the installed applications.
    func reload() {
        let spotlightEnabled = store.settings.spotlightIntegration
        AppCatalog.load(spotlightEnabled: spotlightEnabled) { [weak self] apps, fromCache in
            guard let self else { return }
            self.items = apps
            self.appsByID = Dictionary(apps.map { ($0.stableID, $0) },
                                      uniquingKeysWith: { first, _ in first })
            self.refreshGrid(keepingPosition: !fromCache)
            StartupClock.mark(fromCache ? "catalog applied (cache)" : "catalog applied (scan)")
            StartupClock.mark(fromCache ? "catalog (cache)" : "catalog (scan)")
            NotificationCenter.default.post(name: .appCatalogDidLoad, object: self)
        }
    }

    @objc private func settingsDidChange() {
        applySettings(store.settings)
        if store.settings.spotlightIntegration != lastSpotlightSetting {
            lastSpotlightSetting = store.settings.spotlightIntegration
            reload()
        }
    }

    /// Pushes the user settings into the grid.
    func applySettings(_ settings: LauncherSettings) {
        let grid = rootView.grid
        if grid.columns != settings.columns { grid.columns = settings.columns }
        if grid.rows != settings.rows { grid.rows = settings.rows }
        if grid.iconSize != settings.iconSize { grid.iconSize = settings.iconSize }
        if grid.showAppNames != settings.showAppNames { grid.showAppNames = settings.showAppNames }
        // A new page size can hold fewer pages than the current one — the
        // grid has to move back into range before it is drawn.
        grid.clampToPageCount()
        rootView.layoutSubtreeIfNeeded()
        grid.needsDisplay = true
    }

    // MARK: - Test hooks

    var appCount: Int { items.count }
    /// The identifiers of the applications in the list — the self test
    /// compares them with the applications on the disk.
    var catalogBundleIDs: [String] { items.map { $0.bundleID } }
    /// Whether the global hot key could be registered (no extra permission
    /// is required for it).
    var hotKeyRegistered = false
    /// Whether the menu bar item is installed.
    var statusItemInstalled = false
    /// The items of the menu bar menu, so the self test can drive them.
    var statusMenuItems: [NSMenuItem] = []
    var isLauncherVisible: Bool { panel.isVisible }
    var grid: IconGridView { rootView.grid }
    /// The layout as it is stored — the arrangement of the user.
    var layout: LauncherLayout { layoutStore.layout }
    /// The folder the grid is showing — nil on the root page.
    var currentFolderID: String? { currentView.folderID }
    var searchBar: SearchBarView { rootView.searchBar }
    var pageDots: PageDotsView { rootView.dots }
    /// The launcher window itself. The self test drives it directly instead
    /// of relying on `NSApp.keyWindow`, which is `nil` while the application
    /// is still activating asynchronously.
    var window: NSWindow { panel }

    /// The state of the launcher window and of the windows the window
    /// server knows about — used by the window probe.
    func windowState() -> String {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let own = windows.filter {
            ($0[kCGWindowOwnerPID as String] as? Int ?? -1) == Int(ProcessInfo.processInfo.processIdentifier)
        }
        let ownText = own.map { w -> String in
            let b = w[kCGWindowBounds as String] as? [String: Any] ?? [:]
            return "num=\(w[kCGWindowNumber as String] as? Int ?? -1)"
                 + " layer=\(w[kCGWindowLayer as String] as? Int ?? -1)"
                 + " size=\(Int(b["Width"] as? Double ?? 0))x\(Int(b["Height"] as? Double ?? 0))"
                 + " alpha=\(w[kCGWindowAlpha as String] as? Double ?? -1)"
                 + " onscreen=\(w[kCGWindowIsOnscreen as String] as? Bool ?? false)"
        }.joined(separator: " | ")
        return "panel.isVisible=\(panel.isVisible) panel.windowNumber=\(panel.windowNumber)"
             + " frame=\(panel.frame) onActiveSpace=\(panel.isOnActiveSpace)"
             + " appHidden=\(NSApp.isHidden) appActive=\(NSApp.isActive)"
             + " ownWindows=[\(ownText)]"
    }

    func goToPage(_ page: Int) {
        rootView.grid.goToPage(page)
    }

    func setSearchText(_ text: String) {
        rootView.searchBar.text = text
        refreshGrid()
    }

    @objc private func applicationDidBecomeActive() {
        guard panel.isVisible else { return }
        // The window has to be in front again: the activation can push it
        // behind the window of the application that was in the foreground.
        panel.orderFrontRegardless()
        panel.makeKeyAndOrderFront(nil)
        rootView.searchBar.focusSearchField()
    }

    /// Simulates the activation of the application — used by the self test.
    func simulateDidBecomeActive() {
        applicationDidBecomeActive()
    }

    // MARK: - Showing & hiding

    func toggle() {
        toggleCount += 1
        isVisible ? hide() : show()
    }

    /// How often the launcher was switched — used by the self test to prove
    /// that a click switches it exactly once.
    private(set) var toggleCount = 0

    /// Called with a trace of the launcher — used by the self test.
    var onTrace: ((String) -> Void)?

    private func trace(_ line: String) {
        onTrace?(line)
    }

    func show() {
        trace("show: begin isVisible=\(panel.isVisible) appHidden=\(NSApp.isHidden) appActive=\(NSApp.isActive)")
        // The application itself can be hidden — by the system or by an
        // earlier version. A hidden application cannot show a window.
        if NSApp.isHidden { NSApp.unhide(nil) }
        let screen = targetScreen()
        panel.setFrame(screen.frame, display: true)
        trace("show: frame=\(panel.frame) screen=\(screen.frame)")

        // Render the blurred wallpaper off the main thread.
        WallpaperProvider.background(for: screen) { [weak self] image in
            self?.rootView.setBackground(image)
        }

        // The launcher comes back to the place it was left: the folder that
        // was open and the page of that folder.
        restoreRememberedView()
        refreshGrid()

        // Put the window on screen first: the activation below is a round
        // trip to the window server and must not delay the appearance.
        panel.orderFrontRegardless()
        StartupClock.mark("window on screen")
        trace("show: after orderFrontRegardless isVisible=\(panel.isVisible)")
        NSApp.activate(ignoringOtherApps: true)
        StartupClock.mark("app.activate done")
        trace("show: after NSApp.activate isVisible=\(panel.isVisible) appActive=\(NSApp.isActive)")
        NSRunningApplication.current.activate(options: [.activateAllWindows,
                                                         .activateIgnoringOtherApps])
        StartupClock.mark("NSRunningApplication.activate done")
        trace("show: after NSRunningApplication.activate isVisible=\(panel.isVisible)")
        panel.makeKeyAndOrderFront(nil)
        trace("show: after makeKeyAndOrderFront isVisible=\(panel.isVisible) isKey=\(panel.isKeyWindow)")
        rootView.searchBar.focusSearchField()
        trace("show: after focusSearchField isVisible=\(panel.isVisible)")
        StartupClock.mark("window shown")
        rootView.layoutSubtreeIfNeeded()

        markInteractiveWhenReady()
        if let screenshotPath {
            captureScreenshot(to: screenshotPath)
        }
        trace("show: end isVisible=\(panel.isVisible) frame=\(panel.frame) appHidden=\(NSApp.isHidden)")
    }

    func hide() {
        trace("hide: begin isVisible=\(panel.isVisible) appHidden=\(NSApp.isHidden) appActive=\(NSApp.isActive)")
        rootView.searchBar.text = ""
        refreshGrid()
        panel.orderOut(nil)
        trace("hide: after orderOut isVisible=\(panel.isVisible)")
        // The application itself must not be hidden here. macOS treats a
        // click on the status item of a hidden application as "wake the
        // application up" and does not send the action of the button — the
        // launcher would open only once. The window is hidden, the
        // application stays alive in the menu bar.
    }

    private func targetScreen() -> NSScreen {
        if preferPrimaryScreen, let primary = NSScreen.screens.first { return primary }
        let mouse = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) {
            return screen
        }
        return NSScreen.main ?? NSScreen.screens.first!
    }

    /// Calls back as soon as the launcher is on screen and its first page
    /// is fully painted.
    func whenInteractive(timeout: TimeInterval = 5, completion: @escaping (Bool) -> Void) {
        let deadline = Date().addingTimeInterval(timeout)
        func poll() {
            if panel.isVisible && items.count > 0 && rootView.grid.currentPageItemsReady {
                completion(true)
                return
            }
            if Date() >= deadline {
                completion(false)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { poll() }
        }
        poll()
    }

    private func markInteractiveWhenReady() {
        guard !didMarkInteractive else { return }
        didMarkInteractive = true
        whenInteractive(timeout: 8) { _ in
            StartupClock.mark("interactive")
        }
    }

    // MARK: - The grid

    /// Rebuilds the grid: the current view, filtered by the search text.
    ///
    /// The page the user was on is remembered — the launcher comes back to
    /// the same spot instead of jumping to the first page.
    private func refreshGrid(keepingPosition: Bool = false) {
        // A folder that is gone sends the launcher back to the root page —
        // otherwise the grid would stand empty.
        if let folderID = currentView.folderID, layoutStore.layout.folder(id: folderID) == nil {
            currentView = .root
            layoutStore.update { $0.lastFolderID = nil }
        }

        let query = rootView.searchBar.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let previousPage = rootView.grid.page
        let previousSelection = rootView.grid.selectedIndex

        let entries: [GridEntry]
        if query.isEmpty {
            entries = entriesForCurrentView()
        } else {
            entries = filteredApps(query).map { GridEntry(app: $0) }
        }

        if ProcessInfo.processInfo.environment["LP_DEBUG_CATALOG"] != nil {
            print("[catalog] query='\(query)' items=\(items.count) entries=\(entries.count) keeping=\(keepingPosition)")
        }
        rootView.grid.setEntries(entries)

        if query.isEmpty {
            let target = keepingPosition
                ? previousPage
                : layoutStore.layout.page(forFolder: currentView.folderID)
            rootView.grid.goToPage(target)
            if keepingPosition, previousSelection < entries.count {
                rootView.grid.select(previousSelection)
            }
        }

        updateFolderHeader()
        updatePageDots()
    }

    private func updatePageDots() {
        rootView.dots.pageCount = rootView.grid.pageCount
        rootView.dots.currentPage = rootView.grid.page
    }

    /// Shows the name of the folder that is open — and hides it while the
    /// user is searching, because the search looks at everything.
    private func updateFolderHeader() {
        let searching = !rootView.searchBar.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        switch currentView {
        case .root:
            rootView.folderHeader.folderName = nil
        case .folder(let folderID):
            rootView.folderHeader.folderName = searching
                ? nil
                : layoutStore.layout.folder(id: folderID)?.name
        }
        rootView.layoutSubtreeIfNeeded()
    }

    /// The entries of the view that is open: the root page or a folder.
    private func entriesForCurrentView() -> [GridEntry] {
        switch currentView {
        case .root:
            return rootEntries()
        case .folder(let folderID):
            guard let folder = layoutStore.layout.folder(id: folderID) else { return [] }
            return folder.appIDs.compactMap { appsByID[$0] }.map { GridEntry(app: $0) }
        }
    }

    /// The root page: the folders and the applications that are not inside
    /// one, in the order the user arranged them.
    private func rootEntries() -> [GridEntry] {
        let layout = layoutStore.layout
        let foldered = layout.folderedAppIDs
        var result: [GridEntry] = []
        var seen = Set<String>()

        for entry in layout.rootOrder {
            if let appID = LauncherLayout.appID(ofEntry: entry) {
                guard !foldered.contains(appID), seen.insert(appID).inserted else { continue }
                guard let app = appsByID[appID] else { continue }
                result.append(GridEntry(app: app))
            } else if let folderID = LauncherLayout.folderID(ofEntry: entry) {
                guard seen.insert(folderID).inserted else { continue }
                guard let folder = layout.folder(id: folderID) else { continue }
                let members = folder.appIDs.compactMap { appsByID[$0] }
                result.append(GridEntry(folder: folder, apps: members))
            }
        }

        // The applications that were never arranged keep the order of the
        // catalogue.
        for app in items where !foldered.contains(app.stableID) && !seen.contains(app.stableID) {
            result.append(GridEntry(app: app))
        }
        return result
    }

    /// The applications that match the search text — the search looks into
    /// the folders as well.
    private func filteredApps(_ query: String) -> [AppItem] {
        let needle = query.folding(options: [.caseInsensitive, .diacriticInsensitive],
                                   locale: Locale.current)
        var exact: [AppItem] = []
        var prefix: [AppItem] = []
        var contains: [AppItem] = []
        for item in items {
            let name = item.name.folding(options: [.caseInsensitive, .diacriticInsensitive],
                                         locale: Locale.current)
            if name == needle {
                exact.append(item)
            } else if name.hasPrefix(needle) {
                prefix.append(item)
            } else if name.contains(needle)
                        || item.bundleID.lowercased().contains(query.lowercased()) {
                contains.append(item)
            }
        }
        return exact + prefix + contains
    }

    // MARK: - Folders

    /// Returns to the view the launcher was left in: the folder that was
    /// open, or the root page.
    private func restoreRememberedView() {
        let layout = layoutStore.layout
        if let folderID = layout.lastFolderID, layout.folder(id: folderID) != nil {
            currentView = .folder(folderID)
        } else {
            currentView = .root
        }
    }

    /// Opens a folder.
    func enterFolder(_ folderID: String) {
        currentView = .folder(folderID)
        layoutStore.update { $0.lastFolderID = folderID }
        refreshGrid()
    }

    /// Goes back to the root page.
    func leaveFolder() {
        currentView = .root
        layoutStore.update { $0.lastFolderID = nil }
        refreshGrid()
    }

    /// Creates a folder and puts the given applications into it.
    @discardableResult
    func createFolder(named name: String, containing appIDs: [String]) -> String {
        let folder = LauncherFolder(name: name, appIDs: appIDs)
        let folderEntry = LauncherLayout.folderEntryID(folder.id)
        layoutStore.update { layout in
            layout.folders.append(folder)
            // The folder takes the place of the applications it holds — the
            // order of the root page is rebuilt around it.
            var order = rootEntries().map { $0.id }
            var insertAt = order.count
            for appID in appIDs {
                let appEntry = LauncherLayout.appEntryID(appID)
                guard let index = order.firstIndex(of: appEntry) else { continue }
                insertAt = min(insertAt, index)
                order.remove(at: index)
            }
            order.insert(folderEntry, at: min(insertAt, order.count))
            layout.rootOrder = order
        }
        refreshGrid()
        return folder.id
    }

    /// Puts applications into a folder.
    private func addApps(_ appIDs: [String], toFolder folderID: String) {
        layoutStore.update { layout in
            guard let index = layout.folders.firstIndex(where: { $0.id == folderID }) else { return }
            for appID in appIDs {
                if !layout.folders[index].appIDs.contains(appID) {
                    layout.folders[index].appIDs.append(appID)
                }
            }
            // The applications are not on the root page any more.
            layout.rootOrder.removeAll { entry in
                guard let appID = LauncherLayout.appID(ofEntry: entry) else { return false }
                return appIDs.contains(appID)
            }
        }
        refreshGrid()
    }

    /// Takes an application out of its folder and back to the root page.
    private func removeAppFromFolder(_ appID: String) {
        layoutStore.update { layout in
            var order = rootEntries().map { $0.id }
            var insertAt = order.count
            for index in layout.folders.indices where layout.folders[index].appIDs.contains(appID) {
                layout.folders[index].appIDs.removeAll { $0 == appID }
                let folderEntry = LauncherLayout.folderEntryID(layout.folders[index].id)
                if let index = order.firstIndex(of: folderEntry) {
                    insertAt = min(insertAt, index)
                }
            }
            // A folder without applications is just an empty box.
            layout.folders.removeAll { $0.appIDs.isEmpty }
            let entry = LauncherLayout.appEntryID(appID)
            if !order.contains(entry) {
                // The application takes the place of the folder it came from.
                order.insert(entry, at: min(insertAt, order.count))
            }
            layout.rootOrder = order
        }
        refreshGrid()
    }

    /// Renames a folder.
    private func renameFolder(_ folderID: String, to name: String) {
        layoutStore.update { layout in
            guard let index = layout.folders.firstIndex(where: { $0.id == folderID }) else { return }
            layout.folders[index].name = name
        }
        refreshGrid()
    }

    /// Deletes a folder — the applications inside go back to the root page.
    private func deleteFolder(_ folderID: String) {
        layoutStore.update { layout in
            guard let folder = layout.folder(id: folderID) else { return }
            var order = rootEntries().map { $0.id }
            let folderEntry = LauncherLayout.folderEntryID(folderID)
            var insertAt = order.count
            if let index = order.firstIndex(of: folderEntry) {
                insertAt = index
            }
            order.removeAll { $0 == folderEntry }
            // The applications take the place of the folder.
            for appID in folder.appIDs {
                let entry = LauncherLayout.appEntryID(appID)
                if !order.contains(entry) {
                    order.insert(entry, at: min(insertAt, order.count))
                    insertAt += 1
                }
            }
            layout.rootOrder = order
            layout.folders.removeAll { $0.id == folderID }
            layout.folderPages.removeValue(forKey: folderID)
            if layout.lastFolderID == folderID { layout.lastFolderID = nil }
        }
        if currentView.folderID == folderID { currentView = .root }
        refreshGrid()
    }

    /// Moves an entry to the place of another one.
    private func moveEntry(_ entry: GridEntry, onto target: GridEntry) {
        switch currentView {
        case .root:
            if target.kind == .folder, entry.kind == .application, let app = entry.app,
               let folderID = LauncherLayout.folderID(ofEntry: target.id) {
                // Dropping an application on a folder puts it into it.
                addApps([app.stableID], toFolder: folderID)
                return
            }
            var order = rootEntries().map { $0.id }
            guard let from = order.firstIndex(of: entry.id),
                  let to = order.firstIndex(of: target.id) else { return }
            order = LauncherController.move(order, from: from, to: to)
            layoutStore.update { $0.rootOrder = order }
            refreshGrid()
        case .folder(let folderID):
            guard let app = entry.app, let targetApp = target.app else { return }
            layoutStore.update { layout in
                guard let index = layout.folders.firstIndex(where: { $0.id == folderID }) else { return }
                var appIDs = layout.folders[index].appIDs
                guard let from = appIDs.firstIndex(of: app.stableID),
                      let to = appIDs.firstIndex(of: targetApp.stableID) else { return }
                appIDs = LauncherController.move(appIDs, from: from, to: to)
                layout.folders[index].appIDs = appIDs
            }
            refreshGrid()
        }
    }

    /// Moves an element of a list to the place of another one.
    ///
    /// The element takes the cell of the target: the target is pushed aside
    /// and the elements in between move one cell towards the front.
    private static func move<T>(_ list: [T], from source: Int, to target: Int) -> [T] {
        var copy = list
        guard list.indices.contains(source), list.indices.contains(target), source != target else {
            return copy
        }
        let element = copy.remove(at: source)
        copy.insert(element, at: target)
        return copy
    }

    // MARK: - Menus

    /// A menu item that carries a closure.
    private func menuItem(_ title: String, action: @escaping () -> Void) -> NSMenuItem {
        let trampoline = MenuAction(action)
        menuActions.append(trampoline)
        let item = NSMenuItem(title: title,
                              action: #selector(MenuAction.perform(_:)),
                              keyEquivalent: "")
        item.target = trampoline
        return item
    }

    /// The menu of an application.
    private func menu(forApp app: AppItem) -> NSMenu {
        menuActions.removeAll()
        let menu = NSMenu()
        let appID = app.stableID

        menu.addItem(menuItem("新建文件夹…") { [weak self] in
            self?.promptForNewFolder(with: app)
        })

        let folders = layoutStore.layout.folders
        if !folders.isEmpty {
            let submenu = NSMenu()
            for folder in folders {
                submenu.addItem(menuItem("加入「\(folder.name)」") { [weak self] in
                    self?.addApps([appID], toFolder: folder.id)
                })
            }
            let item = NSMenuItem(title: "加入文件夹", action: nil, keyEquivalent: "")
            item.submenu = submenu
            menu.addItem(item)
        }

        if isInsideFolder(appID) {
            menu.addItem(menuItem("从文件夹移出") { [weak self] in
                self?.removeAppFromFolder(appID)
            })
        }

        menu.addItem(.separator())
        menu.addItem(menuItem("在 Finder 中显示") {
            NSWorkspace.shared.activateFileViewerSelecting([app.url])
        })
        return menu
    }

    /// The menu of a folder.
    private func menu(forFolder folder: LauncherFolder) -> NSMenu {
        menuActions.removeAll()
        let menu = NSMenu()
        menu.addItem(menuItem("打开") { [weak self] in
            self?.enterFolder(folder.id)
        })
        menu.addItem(menuItem("重命名…") { [weak self] in
            self?.promptForRename(of: folder)
        })
        menu.addItem(.separator())
        menu.addItem(menuItem("删除文件夹") { [weak self] in
            self?.deleteFolder(folder.id)
        })
        return menu
    }

    /// The menu of an empty part of the grid.
    private func makeEmptyAreaMenu() -> NSMenu {
        menuActions.removeAll()
        let menu = NSMenu()
        menu.addItem(menuItem("新建空文件夹…") { [weak self] in
            self?.promptForNewFolder(with: nil)
        })
        if !layoutStore.layout.folders.isEmpty || !layoutStore.layout.rootOrder.isEmpty {
            menu.addItem(.separator())
            menu.addItem(menuItem("重置布局") { [weak self] in
                self?.resetLayout()
            })
        }
        return menu
    }

    /// Throws the arrangement of the user away — the folders are gone and the
    /// applications are back in the order of the catalogue.
    private func resetLayout() {
        layoutStore.reset()
        currentView = .root
        refreshGrid()
    }

    private func isInsideFolder(_ appID: String) -> Bool {
        layoutStore.layout.folderedAppIDs.contains(appID)
    }

    /// Asks for the name of a new folder.
    private func promptForNewFolder(with app: AppItem?) {
        let suggested = app?.name ?? "文件夹 \(layoutStore.layout.folders.count + 1)"
        guard let name = askForName(title: "新建文件夹", initial: suggested) else { return }
        let appIDs = app.map { [$0.stableID] } ?? []
        createFolder(named: name, containing: appIDs)
    }

    /// Asks for the new name of a folder.
    private func promptForRename(of folder: LauncherFolder) {
        guard let name = askForName(title: "重命名文件夹", initial: folder.name) else { return }
        renameFolder(folder.id, to: name)
    }

    /// Asks the user for a name.
    private func askForName(title: String, initial: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = "名字会显示在文件夹图标下面。"
        alert.alertStyle = .informational
        let field = NSTextField(string: initial)
        field.frame = NSRect(x: 0, y: 0, width: 240, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "好")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    // MARK: - Keyboard

    private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.panel.isVisible else { return event }
            switch event.keyCode {
            case 53:   // Escape
                if self.currentView.folderID != nil {
                    // Inside a folder Escape goes back to the root page.
                    self.leaveFolder()
                } else {
                    self.hide()
                }
                return nil
            case 36, 76:     // Return, keypad enter
                self.rootView.grid.launchSelection()
                return nil
            case 123:  // Left
                self.rootView.grid.moveSelection(by: -1)
                return nil
            case 124:  // Right
                self.rootView.grid.moveSelection(by: +1)
                return nil
            case 125:  // Down
                self.rootView.grid.moveSelectionVertically(by: 1)
                return nil
            case 126:  // Up
                self.rootView.grid.moveSelectionVertically(by: -1)
                return nil
            case 116:  // Page Down
                self.rootView.grid.nextPage()
                return nil
            case 121:  // Page Up
                self.rootView.grid.previousPage()
                return nil
            default:
                return event
            }
        }
    }

    // MARK: - Launching

    private func launch(_ item: AppItem) {
        hide()
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.addsToRecentItems = false
        NSWorkspace.shared.openApplication(at: item.url, configuration: configuration) { _, error in
            if let error {
                NSLog("ClassicLaunchpad: failed to open \(item.url.path): \(error.localizedDescription)")
            }
        }
    }

    // MARK: - Screenshot

    /// Renders the launcher window into a PNG file. Used by the
    /// `--screenshot` mode so the UI can be reviewed without screen
    /// recording permission.
    private func captureScreenshot(to path: String) {
        // Give the icons and the blurred wallpaper time to arrive, then apply
        // the requested search text / page and render the window.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) { [weak self] in
            guard let self else { return }
            if !self.screenshotQuery.isEmpty {
                self.setSearchText(self.screenshotQuery)
            }
            if self.screenshotPage > 0 {
                self.goToPage(self.screenshotPage)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.4) {
                self.writeScreenshot(to: path)
            }
        }
    }

    private func writeScreenshot(to path: String) {
        let view = self.rootView
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()

        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            NSLog("ClassicLaunchpad: could not create bitmap rep")
            exit(1)
        }
        view.cacheDisplay(in: view.bounds, to: rep)

        guard let data = rep.representation(using: .png, properties: [:]) else {
            NSLog("ClassicLaunchpad: could not encode screenshot")
            exit(1)
        }
        do {
            try data.write(to: URL(fileURLWithPath: path))
            NSLog("ClassicLaunchpad: screenshot written to \(path) (\(data.count) bytes)")
        } catch {
            NSLog("ClassicLaunchpad: could not write screenshot: \(error.localizedDescription)")
        }
        exit(0)
    }
}

/// Carries a closure into a menu item: the target of a menu item is only a
/// weak reference, so somebody has to keep it alive.
private final class MenuAction: NSObject {
    private let handler: () -> Void

    init(_ handler: @escaping () -> Void) {
        self.handler = handler
    }

    @objc func perform(_ sender: Any?) {
        handler()
    }
}

extension Notification.Name {
    static let appCatalogDidLoad = Notification.Name("ClassicLaunchpad.appCatalogDidLoad")
}

extension LauncherController: IconGridViewDelegate {

    func iconGrid(_ grid: IconGridView, didRequestLaunch item: AppItem) {
        launch(item)
    }

    func iconGrid(_ grid: IconGridView, didChangeSelection item: AppItem?) {
        // Nothing to do: the grid draws its own highlight.
    }

    func iconGrid(_ grid: IconGridView, didChangePage page: Int) {
        rootView.dots.currentPage = page
        rootView.dots.pageCount = grid.pageCount
        // The page is remembered — the launcher comes back to it.
        let folderID = currentView.folderID
        guard layoutStore.layout.page(forFolder: folderID) != page else { return }
        layoutStore.update { $0.setPage(page, forFolder: folderID) }
    }

    func iconGrid(_ grid: IconGridView, didOpenFolder entry: GridEntry) {
        guard let folderID = LauncherLayout.folderID(ofEntry: entry.id) else { return }
        enterFolder(folderID)
    }

    func iconGrid(_ grid: IconGridView, didMoveEntry entry: GridEntry, onto target: GridEntry) {
        moveEntry(entry, onto: target)
    }

    func iconGrid(_ grid: IconGridView, menuFor entry: GridEntry) -> NSMenu? {
        switch entry.kind {
        case .application:
            guard let app = entry.app else { return nil }
            return menu(forApp: app)
        case .folder:
            guard let folderID = LauncherLayout.folderID(ofEntry: entry.id),
                  let folder = layoutStore.layout.folder(id: folderID) else { return nil }
            return menu(forFolder: folder)
        }
    }

    func iconGridEmptyAreaMenu(_ grid: IconGridView) -> NSMenu? {
        makeEmptyAreaMenu()
    }
}
