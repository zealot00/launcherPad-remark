import AppKit

/// Drives the menu bar item with real mouse events and checks that the
/// launcher can be opened and closed again and again — in the state the
/// application is in after the first click: active.
///
/// The events are `NSEvent`s that are posted to the application's own event
/// queue, so they travel the same way as a click of the user: the status
/// bar button receives a real `mouseDown` / `mouseUp` pair and the local
/// monitor of the app sees the real event. No accessibility permission is
/// needed for that.
///
/// The state is read from the window itself (`NSWindow.isVisible`), not from
/// an internal flag, and every click is counted: a click may switch the
/// launcher exactly once.
enum StatusItemTest {

    private static var report: [String] = []
    private static var reportPath: String?
    private static var failures = 0

    static func run(controller: LauncherController,
                    statusItem: StatusItemController,
                    path: String?,
                    simulateHotKey: @escaping () -> Void) {
        reportPath = path
        log("== menu bar item: repeated open / close ==")

        guard let button = statusItem.button, let window = button.window else {
            log("FAIL: the status bar button has no window")
            finish(exitCode: 1)
            return
        }
        log("status item carries a menu: \(statusItem.hasMenu) (expected false)")
        log("button target set: \(button.target != nil), action set: \(button.action != nil)")

        statusItem.onMenuWillPresent = { log("right click reached the menu presenter") }
        statusItem.onMenuDidClose = { log("the menu was presented and closed again") }
        controller.onTrace = { log("      trace: \($0)") }

        startWatchdog()

        // --- the helpers that drive the application ---
        func leftClick() { postClick(to: button, in: window, down: .leftMouseDown, up: .leftMouseUp) }
        func escape() { postEscape(to: controller.window) }
        func visible() -> Bool { controller.window.isVisible }
        func hidden() -> Bool { !controller.window.isVisible }

        var steps: [(name: String, act: () -> Void, expect: () -> Bool, toggles: Int)] = []

        // Round 1: open, close with Escape, open again — the click after the
        // close is the one that broke.
        steps.append(("1  left click opens the launcher", leftClick, visible, 1))
        steps.append(("2  Esc hides the launcher", escape, hidden, 0))
        steps.append(("3  left click opens it again", leftClick, visible, 1))

        // Round 2: the same, with a second Escape.
        steps.append(("4  Esc hides the launcher", escape, hidden, 0))
        steps.append(("5  left click opens it again", leftClick, visible, 1))
        steps.append(("6  Esc hides the launcher", escape, hidden, 0))

        // Round 3: the same, one more time.
        steps.append(("7  left click opens it again", leftClick, visible, 1))
        steps.append(("8  Esc hides the launcher", escape, hidden, 0))
        steps.append(("9  left click opens it again", leftClick, visible, 1))

        // Variant 1: hidden with the hot key, opened with the click.
        steps.append(("10 the hot key hides the launcher", simulateHotKey, hidden, 1))
        steps.append(("11 left click opens it again", leftClick, visible, 1))

        // Variant 2: two clicks in a row switch the launcher.
        steps.append(("12 left click hides the launcher", leftClick, hidden, 1))
        steps.append(("13 left click opens it again", leftClick, visible, 1))
        steps.append(("14 left click hides the launcher", leftClick, hidden, 1))
        steps.append(("15 left click opens it again", leftClick, visible, 1))

        // And the menu is still reachable with the right button.
        steps.append(("16 the right click opens the menu", {
            StatusItemTest.dismissMenuAfter(seconds: 1.0)
            StatusItemTest.postClick(to: button, in: window, down: .rightMouseDown, up: .rightMouseUp)
        }, { statusItem.menuPresentationCount > 0 }, 0))

        // The application has to be active — that is the state the user is in
        // after the first click, and the state the previous version failed in.
        NSApp.activate(ignoringOtherApps: true)
        NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            log("app active: \(NSApp.isActive), app hidden: \(NSApp.isHidden)")
            StatusItemTest.run(steps: steps, index: 0, controller: controller, statusItem: statusItem)
        }
    }

    // MARK: - Steps

    private static func run(steps: [(name: String, act: () -> Void, expect: () -> Bool, toggles: Int)],
                            index: Int,
                            controller: LauncherController,
                            statusItem: StatusItemController) {
        guard index < steps.count else {
            log("monitor switches: \(statusItem.catchSwitchCount), action switches: \(statusItem.actionSwitchCount), toggles: \(controller.toggleCount)")
            log(failures == 0 ? "== all \(steps.count) steps passed ==" : "== \(failures) of \(steps.count) steps FAILED ==")
            finish(exitCode: failures == 0 ? 0 : 1)
            return
        }
        let step = steps[index]
        let togglesBefore = controller.toggleCount
        let preVisible = controller.window.isVisible
        let preHidden = NSApp.isHidden
        step.act()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            let ok = step.expect()
            let toggles = controller.toggleCount - togglesBefore
            let visible = controller.window.isVisible
            let onScreen = self.onScreenWindowCount(pid: Int(ProcessInfo.processInfo.processIdentifier))
            let state = "visible=\(visible) preVisible=\(preVisible) preAppHidden=\(preHidden) appHidden=\(NSApp.isHidden) appActive=\(NSApp.isActive)"
            if ok, toggles == step.toggles {
                log("PASS  \(step.name) — \(state), toggles=\(toggles), windows in the list: \(onScreen)")
            } else {
                failures += 1
                log("FAIL  \(step.name) — \(state), toggles=\(toggles) (expected \(step.toggles)), windows in the list: \(onScreen)")
            }
            StatusItemTest.run(steps: steps, index: index + 1, controller: controller, statusItem: statusItem)
        }
    }

    /// How many of the own windows the window server knows about. The list
    /// is empty without the screen recording permission — the visibility of
    /// the window is read from the window itself.
    static func onScreenWindowCount(pid: Int) -> Int {        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.filter { ($0[kCGWindowOwnerPID as String] as? Int ?? -1) == pid }.count
    }

    // MARK: - Events

    /// Posts a real mouse down / mouse up pair to the status bar button.
    private static func postClick(to button: NSStatusBarButton, in window: NSWindow,
                                  down: NSEvent.EventType, up: NSEvent.EventType) {
        let location = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        let timestamp = ProcessInfo.processInfo.systemUptime
        for type in [down, up] {
            guard let event = NSEvent.mouseEvent(with: type,
                                                 location: location,
                                                 modifierFlags: [],
                                                 timestamp: timestamp,
                                                 windowNumber: window.windowNumber,
                                                 context: nil,
                                                 eventNumber: 0,
                                                 clickCount: 1,
                                                 pressure: 1) else { continue }
            NSApp.postEvent(event, atStart: false)
        }
    }

    /// Posts the escape key to the launcher window — the local key monitor
    /// of the app reacts to it exactly like a key of the user.
    static func postEscape(to window: NSWindow) {
        let event = NSEvent.keyEvent(with: .keyDown,
                                     location: .zero,
                                     modifierFlags: [],
                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: window.windowNumber,
                                     context: nil,
                                     characters: "\u{1B}",
                                     charactersIgnoringModifiers: "\u{1B}",
                                     isARepeat: false,
                                     keyCode: 53)
        if let event { NSApp.postEvent(event, atStart: false) }
    }

    /// Closes the menu again after a moment — the escape key is posted from
    /// a background thread, because the modal menu session blocks the main
    /// run loop.
    private static func dismissMenuAfter(seconds: TimeInterval) {
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: seconds)
            let event = NSEvent.keyEvent(with: .keyDown,
                                          location: .zero,
                                          modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: 0,
                                          context: nil,
                                          characters: "\u{1B}",
                                          charactersIgnoringModifiers: "\u{1B}",
                                          isARepeat: false,
                                          keyCode: 53)
            if let event { NSApp.postEvent(event, atStart: false) }
        }
    }

    /// Writes a note into the report and quits, if the menu never closes.
    private static func startWatchdog() {
        Thread.detachNewThread {
            Thread.sleep(forTimeInterval: 25)
            if let reportPath,
               let handle = FileHandle(forWritingAtPath: reportPath) {
                handle.seekToEndOfFile()
                handle.write(Data("TIMEOUT: the test did not finish\n".utf8))
                handle.closeFile()
            }
            exit(3)
        }
    }

    // MARK: - Report

    private static func log(_ line: String) {
        report.append(line)
        print(line)
        fflush(stdout)
        writeReport()
    }

    private static func writeReport() {
        guard let reportPath else { return }
        let text = report.joined(separator: "\n") + "\n"
        try? text.write(to: URL(fileURLWithPath: reportPath), atomically: true, encoding: .utf8)
    }

    private static func finish(exitCode: Int32) {
        writeReport()
        exit(exitCode)
    }
}
