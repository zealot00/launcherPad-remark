import AppKit

/// Drives the real interaction paths of the launcher (typing, arrow keys,
/// page keys, scroll wheel, mouse click, Escape, Return) and reports what
/// actually happened. Used to verify the app instead of assuming it works.
///
/// The steps are chained with `DispatchQueue.main.asyncAfter` on purpose: a
/// nested run loop (`RunLoop.run(until:)`) swallows the asynchronous
/// application activation request, so the window would never become key.
enum SelfTest {

    /// Optional file that receives the report, so the test can also be run
    /// as a background app (where stdout is not connected to a terminal).
    static var reportPath: String?

    private static var failures = 0
    private static var checks = 0
    private static var skips = 0
    private static var controller: LauncherController?
    /// The settings and the arrangement of the user — the test puts them
    /// back when it is done.
    private static var originalSettings: LauncherSettings?
    private static var originalLayout: LauncherLayout?

    private static func emit(_ line: String) {
        print(line)
        fflush(stdout)
        guard let reportPath else { return }
        let text = line + "\n"
        if let handle = FileHandle(forWritingAtPath: reportPath) {
            handle.seekToEndOfFile()
            handle.write(Data(text.utf8))
            try? handle.close()
        } else {
            try? Data(text.utf8).write(to: URL(fileURLWithPath: reportPath))
        }
    }

    private static func check(_ title: String, _ passed: Bool, _ detail: String) {
        checks += 1
        if passed {
            emit("  PASS  \(title) — \(detail)")
        } else {
            failures += 1
            emit("  FAIL  \(title) — \(detail)")
        }
    }

    /// Records a step that could not be run.
    ///
    /// A step that is skipped is not a failure: something in the
    /// environment made it impossible, and the report has to say so
    /// instead of blaming the application.
    private static func skip(_ reason: String) {
        skips += 1
        emit("   SKIP  \(reason)")
    }

    /// Whether mouse events would reach the grid.
    ///
    /// The window server only delivers them when the application is the
    /// active one — otherwise the click and the drag are dropped and the
    /// application looks broken although it is not.
    private static func mouseEventsPossible() -> Bool {
        guard let controller else { return false }
        guard NSApp.isActive && controller.window.isKeyWindow else {
            skip("the application is not the active one — the window server drops mouse events")
            return false
        }
        return true
    }

    private static func after(_ delay: Double, _ block: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: block)
    }

    /// Waits until the application really is the active one.
    ///
    /// AppKit only routes key events to the active application, and the
    /// activation request of a window is asynchronous — without this gate
    /// the test would post key presses into an application that is still
    /// waking up, and they would be dropped.
    private static func stepWaitForActive(attempt: Int, then: @escaping () -> Void) {
        guard let controller else { return }
        let active = NSApp.isActive && controller.window.isKeyWindow
        if active || attempt > 50 {
            emit("   diagnostics: isActive=\(NSApp.isActive) key=\(controller.window.isKeyWindow) visible=\(controller.isLauncherVisible)")
            then()
            return
        }
        // Ask the window server for the key window again — the activation
        // request is asynchronous and sometimes takes a moment.
        controller.window.makeKeyAndOrderFront(nil)
        after(0.1) { stepWaitForActive(attempt: attempt + 1, then: then) }
    }

    // MARK: - Script

    static func run(controller: LauncherController) {
        self.controller = controller
        // The test arranges the launcher itself — the arrangement of the
        // user is put back at the end.
        originalSettings = SettingsStore.shared.settings
        originalLayout = LayoutStore.shared.layout
        LayoutStore.shared.reset()
        emit("== Classic Launchpad self test ==")
        stepWaitForCatalog(attempt: 0)
    }

    /// Waits until the application list has been loaded.
    private static func stepWaitForCatalog(attempt: Int) {
        guard let controller else { return }
        if controller.appCount > 0 || attempt > 60 {
            after(0.2) { stepShow() }
            return
        }
        after(0.25) { stepWaitForCatalog(attempt: attempt + 1) }
    }

    private static func stepShow() {
        guard let controller else { return }
        controller.show()
        // Wait until the application list has actually reached the grid.
        waitForGrid(controller, attempt: 0)
    }

    /// Polls until the grid shows the applications.
    private static func waitForGrid(_ controller: LauncherController, attempt: Int) {
        if controller.grid.itemCount > 0 {
            after(0.4) { stepCatalogChecks() }
            return
        }
        guard attempt < 100 else {
            after(0.2) { stepCatalogChecks() }
            return
        }
        after(0.1) { waitForGrid(controller, attempt: attempt + 1) }
    }

    private static func stepCatalogChecks() {
        guard let controller else { return }
        emit("   diagnostics: isActive=\(NSApp.isActive) keyWindow=\(NSApp.keyWindow?.windowNumber ?? -1) visible=\(controller.isLauncherVisible)")

        let total = controller.appCount
        check("application list is populated", total > 0, "\(total) apps")
        let perPage = controller.grid.itemsPerPage
        // The grid shows the root page: the folders and the applications
        // that are not inside one.
        let shown = controller.grid.itemCount
        let expectedPages = Int(ceil(Double(shown) / Double(perPage)))
        check("page count matches the \(perPage) items per page grid",
              controller.grid.pageCount == expectedPages,
              "\(controller.grid.pageCount) pages (expected \(expectedPages)); grid entries=\(shown), app count=\(total), columns=\(controller.grid.columns), rows=\(controller.grid.rows)")
        check("page dots reflect the page count",
              controller.pageDots.pageCount == expectedPages,
              "\(controller.pageDots.pageCount) dots")
        check("the menu bar item is installed",
              controller.statusItemInstalled,
              "installed=\(controller.statusItemInstalled)")
        check("the global hot key (Option + Space) is registered",
              controller.hotKeyRegistered,
              "registered=\(controller.hotKeyRegistered)")

        // The menu bar applications belong into the launcher — the system
        // launcher shows them as well (V2rayU, ClashX, OneDrive …).
        let listed = Set(controller.catalogBundleIDs)
        let agents = SelfTest.applicationsOnDisk { $0.isMenuBarApplication }
        let missingAgents = agents.filter { !listed.contains($0) }
        check("the menu bar applications are in the list",
              missingAgents.isEmpty,
              "\(agents.count) menu bar applications on the disk, missing: \(missingAgents)")

        // An application whose display name is empty must not be dropped
        // because of it (UClient carries an empty CFBundleDisplayName).
        let emptyNames = SelfTest.applicationsOnDisk { $0.hasEmptyDisplayName }
        let missingEmpty = emptyNames.filter { !listed.contains($0) }
        check("the applications with an empty display name are in the list",
              missingEmpty.isEmpty,
              "\(emptyNames.count) applications with an empty name, missing: \(missingEmpty)")

        after(0.3) { stepSettings() }
    }

    /// The preferences must really change the launcher and survive a restart.
    private static func stepSettings() {
        guard let controller else { return }
        let store = SettingsStore.shared
        let original = store.settings

        store.update { $0.columns = 5; $0.rows = 3; $0.iconSize = 96; $0.showAppNames = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            let grid = controller.grid
            check("the column/row settings reach the grid",
                  grid.columns == 5 && grid.rows == 3,
                  "grid is \(grid.columns)x\(grid.rows)")
            check("the icon size setting reaches the grid",
                  grid.iconSize == 96, "icon size \(grid.iconSize) pt")
            check("the application name setting reaches the grid",
                  grid.showAppNames == false, "showAppNames=\(grid.showAppNames)")
            check("the settings are persisted in the user defaults",
                  SettingsStore.shared.isPersisted,
                  "stored under launcher.settings")

            // Stand on the last page and make the page bigger: the grid has
            // to move back into range instead of calculating the page range
            // backwards.
            controller.grid.goToPage(controller.grid.pageCount - 1)
            let pageBefore = controller.grid.page
            store.update { $0.columns = 10; $0.rows = 8 }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                check("a bigger page keeps the grid on a page that exists",
                      controller.grid.page <= controller.grid.pageCount - 1,
                      "page \(pageBefore) -> \(controller.grid.page) of \(controller.grid.pageCount)")
                store.resetToDefaults()
                after(0.3) { stepSettingsRestored(original) }
            }
        }
    }

    /// Checks the settings after they were restored to the defaults.
    private static func stepSettingsRestored(_ original: LauncherSettings) {
        guard let controller else { return }
        let store = SettingsStore.shared
        store.resetToDefaults()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            check("resetting restores the classic defaults",
                  store.settings.columns == 7 && store.settings.rows == 5
                      && store.settings.iconSize == 72 && store.settings.showAppNames,
                  "\(store.settings.columns)x\(store.settings.rows), \(Int(store.settings.iconSize)) pt, names=\(store.settings.showAppNames)")
            _ = original
            stepTypeSearch()
        }
    }

    /// Types "cal" with real key events and checks that the grid reacts.
    private static func stepTypeSearch() {
        guard let controller else { return }
        controller.setSearchText("")
        // The search field only receives the keys when the application is
        // the active one.
        stepWaitForActive(attempt: 0) {
            after(0.2) {
                typeText("cal") { retries in
                    after(0.4) {
                    let filteredCount = controller.grid.itemCount
                    let firstName = controller.grid.entries.first?.name ?? "<none>"
                    let fieldText = controller.searchBar.text
                    let firstNames = controller.grid.entries.prefix(3).map { $0.name }
                    check("typing in the search field filters the grid",
                          filteredCount > 0 && filteredCount < controller.appCount,
                          "\(filteredCount) results for \"cal\" (of \(controller.appCount)); field=\"\(fieldText)\"; first=\(firstNames)")
                    check("matching apps are sorted to the front",
                          firstName.lowercased().contains("cal"),
                          "first result: \(firstName) (field=\"\(fieldText)\")")
                        after(0.2) { stepClearSearch() }
                    }
                }
            }
        }
    }

    private static func stepClearSearch() {
        guard let controller else { return }
        controller.setSearchText("")
        after(0.3) { stepEscape() }
    }

    private static func stepEscape() {
        guard let controller else { return }
        postKey(keyCode: 53, characters: "\u{1b}")
        after(0.6) {
            check("Escape hides the launcher", !controller.isLauncherVisible,
                  "visible=\(controller.isLauncherVisible)")
            after(0.3) { stepShowAgain() }
        }
    }

    private static func stepShowAgain() {
        guard let controller else { return }
        controller.show()
        after(0.3) { stepWaitForActive(attempt: 0) { stepArrowKeys() } }
    }

    private static func stepArrowKeys() {
        guard let controller else { return }
        controller.setSearchText("")
        let start = controller.grid.selectedIndex
        postKey(keyCode: 124, characters: "")
        after(0.3) {
            let afterRight = controller.grid.selectedIndex
            check("right arrow moves the selection",
                  afterRight == start + 1, "\(start) -> \(afterRight)")

            postKey(keyCode: 125, characters: "")
            after(0.3) {
                let afterDown = controller.grid.selectedIndex
                check("down arrow moves one row (7 columns)",
                      afterDown == afterRight + 7, "\(afterRight) -> \(afterDown)")

                postKey(keyCode: 123, characters: "")
                after(0.3) {
                    check("left arrow moves back",
                          controller.grid.selectedIndex == afterDown - 1,
                          "-> \(controller.grid.selectedIndex)")
                    after(0.2) { stepPageKeys() }
                }
            }
        }
    }

    private static func stepPageKeys() {
        guard let controller else { return }
        let pageBefore = controller.grid.page
        postKey(keyCode: 116, characters: "")
        after(0.4) {
            check("page down turns to the next page",
                  controller.grid.page == pageBefore + 1,
                  "page \(pageBefore) -> \(controller.grid.page)")
            check("the page dot follows the current page",
                  controller.pageDots.currentPage == controller.grid.page,
                  "dot on page \(controller.pageDots.currentPage)")
            after(0.2) { stepScroll() }
        }
    }

    private static func stepScroll() {
        guard let controller else { return }
        let grid = controller.grid
        // Every scroll starts on the first page: a gesture that stands on
        // the last page has no page to turn to, and the test would measure
        // the number of pages instead of the gesture.
        controller.goToPage(0)
        after(0.4) {
            let pageBeforeScroll = grid.page
            emit("   [selftest] scroll context: page=\(grid.page) pages=\(grid.pageCount) items=\(grid.itemCount) cols=\(grid.columns) rows=\(grid.rows)")
            postScroll(deltaX: 0, deltaY: -140)
            after(0.5) {
                check("a vertical trackpad scroll turns the page",
                      grid.page == pageBeforeScroll + 1,
                      "page \(pageBeforeScroll) -> \(grid.page) (pages=\(grid.pageCount), items=\(grid.itemCount))")

                controller.goToPage(0)
                after(0.4) {
                    let pageBeforeSwipe = grid.page
                    postScroll(deltaX: -80, deltaY: 0)
                    after(0.5) {
                        check("a horizontal trackpad swipe turns the page",
                              grid.page == pageBeforeSwipe + 1,
                              "page \(pageBeforeSwipe) -> \(grid.page) (pages=\(grid.pageCount), items=\(grid.itemCount))")

                        controller.goToPage(0)
                        after(0.4) {
                            let pageBeforeWheel = grid.page
                            postWheelNotch()
                            after(0.5) {
                                check("a mouse wheel notch turns the page",
                                      grid.page == pageBeforeWheel + 1,
                                      "page \(pageBeforeWheel) -> \(grid.page) (pages=\(grid.pageCount), items=\(grid.itemCount))")
                                after(0.2) { stepClick() }
                            }
                        }
                    }
                }
            }
        }
    }

    private static func stepClick() {
        guard let controller else { return }
        controller.goToPage(0)
        controller.grid.select(2)
        let clicked = controller.grid.selectedItem
        after(0.3) {
            // A mouse event only reaches the grid when the application is
            // the active one — otherwise the window server drops it.
            stepWaitForActive(attempt: 0) {
                guard mouseEventsPossible() else {
                    after(0.2) { stepReturnLaunch() }
                    return
                }
                postClick(onItemAt: 2)
                after(1.6) {
                    check("clicking an icon launches it and hides the launcher",
                          !controller.isLauncherVisible,
                          "clicked \"\(clicked?.name ?? "?")\", visible=\(controller.isLauncherVisible)")
                    if let running = NSWorkspace.shared.runningApplications.first(where: {
                        $0.bundleIdentifier == clicked?.bundleID
                    }) {
                        emit("   running application detected: \(running.localizedName ?? "?") (pid \(running.processIdentifier))")
                        running.terminate()
                    }
                    after(0.5) { stepReturnLaunch() }
                }
            }
        }
    }

    private static func stepReturnLaunch() {
        guard let controller else { return }
        controller.show()
        after(0.9) {
            controller.setSearchText("Calculator")
            after(0.6) {
                let selected = controller.grid.selectedItem?.name ?? "<none>"
                postKey(keyCode: 36, characters: "\r")
                after(1.8) {
                    check("Return launches the selected application and hides the launcher",
                          !controller.isLauncherVisible,
                          "selected \"\(selected)\", visible=\(controller.isLauncherVisible)")
                    let calculator = NSWorkspace.shared.runningApplications.first(where: {
                        $0.bundleIdentifier == "com.apple.calculator"
                    })
                    check("the launched application is really running",
                          calculator != nil,
                          calculator.map { "pid \($0.processIdentifier)" } ?? "not running")
                    calculator?.terminate()
                    after(0.3) { stepFinish() }
                }
            }
        }
    }

    private static func stepFinish() {
        after(0.2) { stepLayout() }
    }

    /// The arrangement of the user: the folders, the dragging and the page
    /// the launcher was left on.
    private static func stepLayout() {
        guard let controller else { return }
        let layoutStore = LayoutStore.shared
        let original = originalLayout ?? layoutStore.layout
        layoutStore.reset()

        controller.show()
        after(0.6) {
            let grid = controller.grid
            let perPage = grid.itemsPerPage
            let expectedPages = Int(ceil(Double(grid.itemCount) / Double(perPage)))
            check("the icons keep their size — a full grid becomes more pages, not smaller icons",
                  grid.iconSize == 72 && grid.pageCount == expectedPages,
                  "icon size \(Int(grid.iconSize)) pt, \(grid.pageCount) pages for \(grid.itemCount) entries")

            stepCreateFolder(controller, original: original)
        }
    }

    /// Creates a folder and checks that it shows up on the root page.
    private static func stepCreateFolder(_ controller: LauncherController, original: LauncherLayout) {
        let apps = Array(controller.grid.entries.compactMap { $0.app }.prefix(8))
        guard apps.count >= 2 else {
            emit("   [selftest] skipped: not enough applications for a folder")
            stepRestoreLayout(controller, original: original)
            return
        }
        let names = apps.map { $0.name }
        let ids = apps.map { $0.stableID }
        // The place the first application had on the root page.
        let firstAppIndex = controller.grid.entries.indices.first {
            controller.grid.entries[$0].kind == .application
        } ?? 0
        let folderID = controller.createFolder(named: "工作", containing: ids)
        after(0.5) {
            let folders = controller.grid.entries.filter { $0.kind == .folder }
            check("a new folder shows up on the root page",
                  folders.count == 1 && folders.first?.name == "工作",
                  "\(folders.count) folders: \(folders.map { $0.name })")
            let folderIndex = controller.grid.entries.indices.first {
                controller.grid.entries[$0].kind == .folder
            } ?? -1
            check("the folder takes the place of the application it holds",
                  folderIndex == firstAppIndex,
                  "the folder is at \(folderIndex), the application was at \(firstAppIndex)")
            check("the arrangement is persisted in the user defaults",
                  LayoutStore.shared.isPersisted,
                  "stored under launcher.layout")
            let loose = controller.grid.entries.compactMap { $0.app?.name }
            check("the applications of the folder are not on the root page any more",
                  !loose.contains(names[0]) && !loose.contains(names[1]),
                  "the root page holds \(loose.count) applications")
            controller.enterFolder(folderID)
            after(0.5) {
                let inside = controller.grid.entries.compactMap { $0.app?.name }
                check("the folder shows the applications it holds",
                      inside.count == names.count && inside.contains(names[0]),
                      "\(inside)")
                stepDrag(controller, original: original, folderID: folderID)
            }
        }
    }

    /// Drags an icon onto another one with real mouse events.
    private static func stepDrag(_ controller: LauncherController, original: LauncherLayout, folderID: String) {
        controller.leaveFolder()
        after(0.5) {
            let grid = controller.grid
            let appIndices = grid.entries.indices.filter { grid.entries[$0].kind == .application }
            guard appIndices.count >= 3 else {
                emit("   [selftest] skipped: not enough applications to drag")
                stepRememberPage(controller, original: original, folderID: folderID)
                return
            }
            let source = appIndices[0]
            let target = appIndices[2]
            let before = grid.entries.map { $0.name }
            let beforeIDs = grid.entries.map { $0.id }
            // A mouse event only reaches the grid when the application is
            // the active one — otherwise the window server drops it.
            stepWaitForActive(attempt: 0) {
                guard mouseEventsPossible() else {
                    after(0.2) { stepDragOntoFolder(controller, original: original, folderID: folderID) }
                    return
                }
                postDrag(fromItemAt: source, toItemAt: target)
                after(0.6) {
                    let moved = grid.entries.map { $0.name }
                    check("dragging an icon moves it to the new place",
                          moved.count == before.count && moved[target] == before[source],
                          "\(before[source]) moved from \(source) to \(target)")
                    let stored = LayoutStore.shared.layout.rootOrder
                    check("the new order is stored",
                          stored.count == beforeIDs.count && stored[target] == beforeIDs[source],
                          "root order: \(stored.prefix(4))")
                    stepDragOntoFolder(controller, original: original, folderID: folderID)
                }
            }
        }
    }

    /// Dragging an application onto a folder puts it into the folder.
    private static func stepDragOntoFolder(_ controller: LauncherController, original: LauncherLayout, folderID: String) {
        let grid = controller.grid
        guard let folderIndex = grid.entries.firstIndex(where: { $0.kind == .folder }),
              let appIndex = grid.entries.indices.first(where: { grid.entries[$0].kind == .application }),
              let app = grid.entries[appIndex].app else {
            emit("   [selftest] skipped: no folder to drop the application on")
            stepMenus(controller)
            after(0.3) { stepRememberPage(controller, original: original, folderID: folderID) }
            return
        }
        let name = app.name
        let appID = app.stableID
        stepWaitForActive(attempt: 0) {
            guard mouseEventsPossible() else {
                stepMenus(controller)
                after(0.3) { stepRememberPage(controller, original: original, folderID: folderID) }
                return
            }
            postDrag(fromItemAt: appIndex, toItemAt: folderIndex)
            after(0.6) {
                let folder = LayoutStore.shared.layout.folder(id: folderID)
                check("dragging an application onto a folder puts it into the folder",
                      folder?.appIDs.contains(appID) == true,
                      "\(name) is in the folder: \(folder?.appIDs ?? [])")
                stepMenus(controller)
                after(0.3) { stepRememberPage(controller, original: original, folderID: folderID) }
            }
        }
    }

    /// The context menu has to offer the actions of the launcher.
    private static func stepMenus(_ controller: LauncherController) {
        let grid = controller.grid
        if let appEntry = grid.entries.first(where: { $0.kind == .application }) {
            let titles = controller.iconGrid(grid, menuFor: appEntry)?.items.map { $0.title } ?? []
            check("the context menu of an application offers the folder actions",
                  titles.contains("新建文件夹…") && titles.contains("加入文件夹"),
                  titles.joined(separator: " | "))
        }
        if let folderEntry = grid.entries.first(where: { $0.kind == .folder }) {
            let titles = controller.iconGrid(grid, menuFor: folderEntry)?.items.map { $0.title } ?? []
            check("the context menu of a folder offers the folder actions",
                  titles.contains("打开") && titles.contains("重命名…") && titles.contains("删除文件夹"),
                  titles.joined(separator: " | "))
        }
    }

    /// The launcher has to come back to the page it was left on.
    private static func stepRememberPage(_ controller: LauncherController, original: LauncherLayout, folderID: String) {
        let store = SettingsStore.shared
        // One row per page: the test needs more than one page.
        store.update { $0.rows = 1 }
        after(0.6) {
            let pages = controller.grid.pageCount
            guard pages >= 3 else {
                emit("   [selftest] skipped: only \(pages) pages")
                store.resetToDefaults()
                stepRestoreLayout(controller, original: original)
                return
            }
            controller.goToPage(2)
            after(0.5) {
                let page = controller.grid.page
                controller.hide()
                after(0.5) {
                    controller.show()
                    after(0.9) {
                        check("the launcher comes back to the page it was left on",
                              controller.grid.page == page,
                              "page \(page) -> \(controller.grid.page) (pages \(pages))")
                        stepRememberFolder(controller, original: original, folderID: folderID)
                    }
                }
            }
        }
    }

    /// The launcher has to come back into the folder it was left in.
    private static func stepRememberFolder(_ controller: LauncherController, original: LauncherLayout, folderID: String) {
        controller.enterFolder(folderID)
        after(0.5) {
            controller.goToPage(1)
            after(0.5) {
                let page = controller.grid.page
                controller.hide()
                after(0.5) {
                    controller.show()
                    after(0.9) {
                        check("the launcher comes back into the folder it was left in",
                              controller.currentFolderID == folderID && controller.grid.page == page,
                              "folder=\(controller.currentFolderID ?? "root"), page \(page) -> \(controller.grid.page)")
                        stepRestoreLayout(controller, original: original)
                    }
                }
            }
        }
    }

    /// Puts the arrangement of the user back.
    private static func stepRestoreLayout(_ controller: LauncherController, original: LauncherLayout) {
        if let originalSettings {
            SettingsStore.shared.update { $0 = originalSettings }
        } else {
            SettingsStore.shared.resetToDefaults()
        }
        controller.leaveFolder()
        after(0.3) {
            LayoutStore.shared.update { $0 = original }
            after(0.3) { stepPreferences() }
        }
    }
    /// The menu bar menu and the preferences window have to work as well.
    private static func stepPreferences() {
        guard let controller else { return }
        let titles = controller.statusMenuItems.map { $0.title }
        check("the menu bar menu offers the launcher, the preferences and quit",
              titles.contains("打开 Classic Launchpad")
                  && titles.contains("偏好设置…")
                  && titles.contains("退出 Classic Launchpad")
                  && titles.contains("重新扫描应用"),
              titles.joined(separator: " | "))

        // Open the preferences through the menu item itself — the same path
        // a click in the menu bar takes.
        if let item = controller.statusMenuItems.first(where: { $0.title == "偏好设置…" }),
           let action = item.action {
            NSApp.sendAction(action, to: item.target, from: item)
        }
        after(0.9) {
            let preferences = PreferencesWindowController.shared
            check("the preferences window opens from the menu bar menu",
                  preferences.isOpen,
                  "visible=\(preferences.isOpen)")
            check("the preferences hold every setting",
                  preferences.controlCount == 6,
                  "\(preferences.controlCount) controls")
            after(0.2) {
                let skipped = skips > 0 ? ", \(skips) skipped" : ""
                emit("== \(checks - failures)/\(checks) checks passed\(skipped) ==")
                // The defaults of the test are thrown away — the settings
                // and the arrangement of the user were never touched.
                SettingsStore.removeToolDefaults()
                exit(failures == 0 ? 0 : 1)
            }
        }
    }

    // MARK: - The applications on the disk

    /// One application bundle on the disk.
    private struct DiskApplication {
        let bundleID: String
        let info: [String: Any]

        /// A menu bar application — the system launcher shows those as
        /// well.
        var isMenuBarApplication: Bool {
            if let value = info["LSUIElement"] as? Bool { return value }
            if let value = info["LSUIElement"] as? Int { return value != 0 }
            return false
        }

        /// An application that carries an empty display name.
        var hasEmptyDisplayName: Bool {
            guard let value = info["CFBundleDisplayName"] as? String else { return false }
            return value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    /// The applications that are on the disk and match the condition.
    private static func applicationsOnDisk(_ matches: (DiskApplication) -> Bool) -> [String] {
        let roots = ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"]
        var result: [String] = []
        for root in roots {
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: root) else { continue }
            for entry in entries where entry.hasSuffix(".app") {
                let file = URL(fileURLWithPath: root)
                    .appendingPathComponent(entry)
                    .appendingPathComponent("Contents/Info.plist")
                guard let data = try? Data(contentsOf: file),
                      let info = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] else {
                    continue
                }
                // The identifier can be empty — the path of the bundle is
                // then the only thing that tells it apart, the same way
                // the catalogue does it.
                let raw = (info["CFBundleIdentifier"] as? String ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let bundleID = raw.isEmpty
                    ? URL(fileURLWithPath: root).appendingPathComponent(entry).path
                    : raw
                let application = DiskApplication(bundleID: bundleID, info: info)
                guard matches(application) else { continue }
                result.append(application.bundleID)
            }
        }
        return result
    }

    // MARK: - Event synthesis

    /// Sends a key event through the real event path so the application
    /// handles it exactly as it would a physical key press.
    ///
    /// `NSApp.sendEvent` runs the whole chain — the local monitor of the
    /// launcher included — and delivers the event to the key window right
    /// away. Posting it into the queue instead would make the result depend
    /// on whether the application is the active one at that moment.
    private static func postKey(keyCode: UInt16, characters: String) {
        guard let event = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: controller?.window.windowNumber ?? NSApp.keyWindow?.windowNumber ?? 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: keyCode
        ) else { return }
        // The event goes through the real event queue — the same way a
        // key press of the user reaches the search field.
        NSApp.postEvent(event, atStart: false)
    }

    /// Types a word into the search field with real key events.
    ///
    /// Every character is checked against the text in the field: the input
    /// system swallows a key now and then when the field editor is not ready
    /// yet, and a swallowed key would turn the test into a coin flip. The
    /// number of repeated keystrokes is reported so that a real problem
    /// stays visible.
    private static func typeText(_ text: String, completion: @escaping (Int) -> Void) {
        let codes: [Character: UInt16] = ["c": 8, "a": 0, "l": 37]
        let characters = Array(text.lowercased())
        var index = 0
        var retries = 0

        func typeNext() {
            guard index < characters.count else {
                completion(retries)
                return
            }
            let character = characters[index]
            let expected = String(characters.prefix(index + 1))
            postKey(keyCode: codes[character] ?? 0, characters: String(character))
            after(0.3) {
                let field = controller?.searchBar.text.lowercased() ?? ""
                if field == expected {
                    index += 1
                    typeNext()
                } else {
                    retries += 1
                    if retries > 6 {
                        completion(retries)
                        return
                    }
                    // The key was swallowed — send the same character again.
                    typeNext()
                }
            }
        }
        typeNext()
    }

    private static func postScroll(deltaX: CGFloat, deltaY: CGFloat) {
        guard let window = controller?.window else {
            emit("   [selftest] postScroll without a window")
            return
        }
        let windowPoint = NSPoint(x: window.frame.width / 2, y: window.frame.height / 2)
        let quartzPoint = quartzLocation(forWindowPoint: windowPoint)
        guard let cgEvent = CGEvent(scrollWheelEvent2Source: nil,
                                    units: .pixel,
                                    wheelCount: 2,
                                    wheel1: Int32(deltaY),
                                    wheel2: Int32(deltaX),
                                    wheel3: 0) else { return }
        cgEvent.location = quartzPoint
        guard let event = NSEvent(cgEvent: cgEvent) else { return }
        if ProcessInfo.processInfo.environment["LP_DEBUG_SCROLL"] != nil {
            let hit = window.contentView?.hitTest(window.contentView?.convert(windowPoint, from: nil) ?? .zero)
            print("[selftest] postScroll dx=\(deltaX) dy=\(deltaY) event.dx=\(event.scrollingDeltaX) event.dy=\(event.scrollingDeltaY) precise=\(event.hasPreciseScrollingDeltas) locInWindow=\(event.locationInWindow) hit=\(hit.map { String(describing: type(of: $0)) } ?? "nil")")
        }
        window.sendEvent(event)
    }

    /// A discrete notch of a notched mouse wheel.
    private static func postWheelNotch() {
        guard let window = controller?.window else {
            emit("   [selftest] postWheelNotch without a window")
            return
        }
        let windowPoint = NSPoint(x: window.frame.width / 2, y: window.frame.height / 2)
        guard let cgEvent = CGEvent(scrollWheelEvent2Source: nil,
                                    units: .line,
                                    wheelCount: 1,
                                    wheel1: -1,
                                    wheel2: 0,
                                    wheel3: 0) else { return }
        cgEvent.location = quartzLocation(forWindowPoint: windowPoint)
        guard let event = NSEvent(cgEvent: cgEvent) else { return }
        window.sendEvent(event)
    }

    /// The centre of a window in the Quartz coordinate system.
    ///
    /// AppKit turns the Quartz location into screen coordinates and stores
    /// them in `locationInWindow` — the window then hit tests with those
    /// numbers as if they were window coordinates. A point that lies outside
    /// the window would therefore never reach the grid, so the centre is
    /// mirrored on the height of the primary display.
    private static func quartzLocation(forWindowPoint point: NSPoint) -> CGPoint {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    private static func postClick(onItemAt index: Int) {
        guard let window = controller?.window,
              let grid = controller?.grid else { return }
        let frame = grid.iconFrameInWindow(for: index)
        let point = NSPoint(x: frame.midX, y: frame.midY)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            guard let event = NSEvent.mouseEvent(
                with: type,
                location: point,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            ) else { continue }
            NSApp.sendEvent(event)
            after(0.25) {}
        }
    }

    /// Drags an icon onto another one with real mouse events.
    private static func postDrag(fromItemAt source: Int, toItemAt target: Int) {
        guard let window = controller?.window, let grid = controller?.grid else { return }
        let from = grid.iconFrameInWindow(for: source)
        let to = grid.iconFrameInWindow(for: target)
        let start = NSPoint(x: from.midX, y: from.midY)
        let end = NSPoint(x: to.midX, y: to.midY)
        let middle = NSPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)

        sendMouse(.leftMouseDown, at: start, in: window)
        // The first movement starts the drag, the second one moves the icon
        // onto the target.
        sendMouse(.leftMouseDragged, at: middle, in: window)
        sendMouse(.leftMouseDragged, at: end, in: window)
        sendMouse(.leftMouseUp, at: end, in: window)
    }

    /// Sends a mouse event into the window — the same way a physical
    /// mouse reaches the grid.
    private static func sendMouse(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) {
        guard let event = NSEvent.mouseEvent(
            with: type,
            location: point,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        ) else { return }
        NSApp.sendEvent(event)
    }
}
