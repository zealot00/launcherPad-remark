import AppKit
import Carbon.HIToolbox

final class AppDelegate: NSObject, NSApplicationDelegate {

    var launchImmediately = false
    var screenshotPath: String?
    var runSelfTest = false
    var benchmarkRepeats: Int? = nil
    var screenshotQuery: String = ""
    var screenshotPage: Int = 0
    var showPreferences = false
    var catalogDiff = false
    var preferencesScreenshotPath: String? = nil
    var setSettingsJSON: String? = nil
    var setLayoutJSON: String? = nil
    var printCatalog = false
    var printSettings = false
    /// Drives the menu bar item with real mouse events and writes a report.
    var statusItemTest = false
    var statusItemTestPath: String? = nil
    /// Prints the state of the launcher window after the start.
    var probeWindow = false
    var probeWindowPath: String = "/tmp/lp_probe.log"
    /// Checks the reopen event of the Dock.
    var reopenTest = false
    var reopenTestPath: String = "/tmp/reopen_test.log"
    /// The modes that drive the app from the command line do not install a
    /// menu bar item and do not take part in the single instance handling.
    var toolMode = false

    private let controller = LauncherController()
    private let statusItem = StatusItemController()
    private var hotKey = GlobalHotKey()
    private let store = SettingsStore.shared

    /// The name of the distributed notification that asks a running instance
    /// to show its window.
    static let showRequestName = NSNotification.Name("com.zealot.classiclaunchpad.show")

    private var instanceLock: InstanceLock?

    func applicationDidFinishLaunching(_ notification: Notification) {
        StartupClock.mark("did finish launching")

        if !toolMode, !claimSingleInstance() {
            // Another copy is already running — this one quits.
            return
        }

        if let json = setSettingsJSON {
            writeSettings(json)
            return
        }
        if let json = setLayoutJSON {
            writeLayout(json)
            return
        }
        if printCatalog {
            printCatalogFromDisk()
            return
        }
        if printSettings {
            printSettingsFromDisk()
            return
        }

        controller.start(screenshotPath: screenshotPath,
                         screenshotQuery: screenshotQuery,
                         screenshotPage: screenshotPage)

        // Left click on the menu bar icon switches the launcher, just like
        // the global hot key.
        statusItem.onToggle = { [weak self] in
            self?.controller.toggle()
        }
        // The menu item opens the launcher instead of switching it, so it can
        // never close a window that is already on screen.
        statusItem.onShow = { [weak self] in
            self?.controller.show()
        }
        statusItem.onOpenPreferences = { [weak self] in
            self?.openPreferences()
        }
        statusItem.onReload = { [weak self] in
            self?.reloadApps()
        }
        StartupClock.mark("menu wired")
        statusItem.install()
        StartupClock.mark("status item installed")
        controller.statusItemInstalled = statusItem.buttonFrame.width > 0
        controller.statusMenuItems = statusItem.menuItems

        hotKey.onTrigger = { [weak self] in
            self?.controller.toggle()
        }
        if toolMode {
            // The diagnostic modes run next to the installed application —
            // they use their own hot key, so both can be alive at the same
            // time.
            hotKey = GlobalHotKey(signature: GlobalHotKey.toolSignature)
        }
        registerHotKey()
        StartupClock.mark("hot key registered")

        // A changed hot key has to be registered again.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(settingsDidChange),
            name: .launcherSettingsDidChange,
            object: nil)

        if catalogDiff {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                let result = AppCatalog.catalogDifference()
                let without = AppCatalog.scanNow(spotlightEnabled: false)
                print("== Spotlight integration ==")
                print("with system index:    \(result.withIndex.count) apps")
                print("without system index: \(without.count) apps")
                print("only found with the index (\(result.onlyWithIndex.count)):")
                for item in result.onlyWithIndex {
                    print("  - \(item.name)  [\(item.url.path)]")
                }
                exit(0)
            }
        }

        if let repeats = benchmarkRepeats {
            // The benchmark shows the launcher itself and measures how
            // long it takes until it is usable.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                Benchmark.run(controller: self.controller, repeats: repeats)
            }
        }

        if runSelfTest {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                SelfTest.run(controller: self.controller)
            }
        }

        if statusItemTest {
            // The menu bar item has to be on screen before it can be clicked.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                StatusItemTest.run(controller: self.controller,
                                   statusItem: self.statusItem,
                                   path: self.statusItemTestPath) {
                    // The same thing the Carbon hot key does.
                    self.hotKey.onTrigger?()
                }
            }
        }

        if let path = preferencesScreenshotPath {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                PreferencesWindowController.shared.show()
                PreferencesWindowController.shared.captureScreenshot(to: path)
            }
        } else if showPreferences {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                self.openPreferences()
            }
        }

        if reopenTest {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                ReopenTest.run(controller: self.controller,
                               delegate: self,
                               path: self.reopenTestPath)
            }
        }

        if probeWindow {
            // The probe only watches — the launcher opens right away, like in
            // a normal start.
            if !FileManager.default.fileExists(atPath: probeWindowPath) {
                FileManager.default.createFile(atPath: probeWindowPath, contents: nil)
            }
            for delay in [0.4, 1.0, 2.0, 3.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    let line = "probe t=\(delay)s \(self.controller.windowState())"
                    print(line)
                    fflush(stdout)
                    if let handle = FileHandle(forWritingAtPath: self.probeWindowPath) {
                        handle.seekToEndOfFile()
                        handle.write(Data((line + "\n").utf8))
                        handle.closeFile()
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.6) { exit(0) }
        }

        if launchImmediately && !runSelfTest {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                self.controller.show()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotKey.unregister()
    }

    // MARK: - Reopen

    /// The user clicked the icon of the application in the Dock.
    ///
    /// The application lives in the menu bar and has no window of its own in
    /// the Dock — so the launcher has to appear here when it is hidden.
    ///
    /// The launcher is only *shown*, never hidden: hiding it here would run
    /// into a loop with the activation inside `show()`. The reopen event is
    /// the only trigger — becoming active for another reason (the
    /// preferences window for example) leaves the launcher alone.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showLauncherIfHidden()
        return true
    }

    /// Shows the launcher when it is hidden.
    private func showLauncherIfHidden() {
        guard !controller.isVisible else { return }
        controller.show()
    }

    /// Simulates the reopen event of the Dock — used by the self test.
    func simulateReopen(hasVisibleWindows: Bool) -> Bool {
        applicationShouldHandleReopen(NSApp, hasVisibleWindows: hasVisibleWindows)
    }

    // MARK: - Single instance

    /// Takes the role of the only running instance.
    ///
    /// Returns false when another copy of the launcher is already running —
    /// that one is woken up and this instance quits, so there is never more
    /// than one menu bar item and one global hot key.
    private func claimSingleInstance() -> Bool {
        let bundleIdentifier = Bundle.main.bundleIdentifier ?? "com.zealot.classiclaunchpad"

        let lock = InstanceLock(bundleIdentifier: bundleIdentifier)
        instanceLock = lock

        if !lock.isPrimary {
            wakeRunningInstance(pid: lock.runningInstancePID)
            NSLog("ClassicLaunchpad: another instance is already running (pid \(lock.runningInstancePID)) — this one quits")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { exit(0) }
            return false
        }

        // A copy that was started before this version existed cannot hold the
        // lock, but it must not run next to this one either.
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
        if let other = others.first {
            wakeRunningInstance(pid: other.processIdentifier)
            NSLog("ClassicLaunchpad: another instance is already running (pid \(other.processIdentifier)) — this one quits")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { exit(0) }
            return false
        }

        // The running instance shows its window when this one asks for it.
        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(showRequested(_:)),
            name: AppDelegate.showRequestName,
            object: nil)
        return true
    }

    /// Wakes the instance that is already running.
    private func wakeRunningInstance(pid: pid_t) {
        DistributedNotificationCenter.default().postNotificationName(
            AppDelegate.showRequestName, object: nil, deliverImmediately: true)
        if pid > 0, let running = NSRunningApplication(processIdentifier: pid) {
            running.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        }
    }

    /// A second instance asked for the window.
    @objc private func showRequested(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            self?.controller.show()
        }
    }

    private func reloadApps() {
        controller.reload()
    }

    /// Writes a settings JSON into the user defaults — the same place the
    /// preferences window writes to.
    private func writeSettings(_ json: String) {
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(LauncherSettings.self, from: data) else {
            print("could not decode the settings JSON")
            exit(1)
        }
        SettingsStore.shared.update { $0 = decoded }
        let stored = SettingsStore.shared.settings
        print("settings written: \(stored.columns)x\(stored.rows), \(Int(stored.iconSize)) pt, "
              + "names=\(stored.showAppNames), spotlight=\(stored.spotlightIntegration), "
              + "hotKey=\(stored.hotKeyDisplayName)")
        exit(0)
    }

    /// Writes a layout JSON into the user defaults — the same place the
    /// launcher keeps the arrangement of the user.
    private func writeLayout(_ json: String) {
        guard let data = json.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(LauncherLayout.self, from: data) else {
            print("could not decode the layout JSON")
            exit(1)
        }
        LayoutStore.shared.update { $0 = decoded }
        let stored = LayoutStore.shared.layout
        print("layout written: \(stored.folders.count) folders, \(stored.rootOrder.count) entries, page \(stored.rootPage)")
        exit(0)
    }

    /// Prints the applications the launcher found.
    ///
    /// The list is compared with the one of the system launcher — the system
    /// keeps its own in the database of the Dock.
    private func printCatalogFromDisk() {
        let items = AppCatalog.scanNow(spotlightEnabled: store.settings.spotlightIntegration)
        print("== \(items.count) applications ==")
        for item in items {
            print("\(item.name)\t\(item.bundleID)\t\(item.url.path)")
        }
        exit(0)
    }

    /// Prints the settings that were read from the user defaults — this is
    /// what a restarted application sees.
    private func printSettingsFromDisk() {
        let settings = SettingsStore.shared.settings
        print("== settings read from the user defaults ==")
        print("columns=\(settings.columns) rows=\(settings.rows) iconSize=\(Int(settings.iconSize)) "
              + "showAppNames=\(settings.showAppNames) spotlight=\(settings.spotlightIntegration) "
              + "hotKey=\(settings.hotKeyDisplayName)")
        exit(0)
    }

    private func openPreferences() {
        PreferencesWindowController.shared.show()
    }

    @objc private func settingsDidChange() {
        registerHotKey()
    }

    /// Registers the hot key from the current settings.
    private func registerHotKey() {
        let settings = store.settings
        controller.hotKeyRegistered = hotKey.register(keyCode: settings.hotKeyKeyCode,
                                                      modifiers: settings.hotKeyModifiers)
        if !controller.hotKeyRegistered {
            NSLog("ClassicLaunchpad: the global hot key \(settings.hotKeyDisplayName) could not be registered")
        }
    }
}
