import AppKit

/// A transparent view on top of the menu bar button that decides what a
/// click is.
///
/// The button of a status item handles the click in its own tracking loop.
/// That loop is fragile: when the click activates the application, the
/// mouse up can get lost — and a button that is still waiting for its
/// mouse up does not send its action any more, so the launcher would open
/// only once. This view does not track the mouse at all: the mouse down
/// arms the click, the mouse up finishes it, and a timer finishes it as
/// well if the mouse up never arrives.
private final class StatusButtonCatcher: NSView {

    /// The left click.
    var onClick: (() -> Void)?
    /// The right click.
    var onRightClick: (() -> Void)?

    private var armed = false
    private var fallback: Timer?

    override func mouseDown(with event: NSEvent) {
        armed = true
        fallback?.invalidate()
        fallback = Timer.scheduledTimer(withTimeInterval: 0.35, repeats: false) { [weak self] _ in
            self?.finishClick()
        }
    }

    override func mouseUp(with event: NSEvent) {
        finishClick()
    }

    override func rightMouseDown(with event: NSEvent) {
        onRightClick?()
    }

    override func rightMouseUp(with event: NSEvent) {}

    private func finishClick() {
        guard armed else { return }
        armed = false
        fallback?.invalidate()
        fallback = nil
        onClick?()
    }
}

/// The menu bar resident entry point: a small grid glyph that switches the
/// launcher, plus a short menu.
///
/// The left mouse button switches the launcher — exactly like the global hot
/// key. The menu is opened with the right mouse button, because a status
/// item that carries a menu would swallow the left click and only show the
/// menu.
///
/// The click is caught by a view that sits on top of the button. The button
/// of a status item handles the click in a tracking loop of its own, and
/// that loop breaks when the click activates the application: the mouse up
/// gets lost and the button never sends its action again — the launcher
/// would open only once.
final class StatusItemController: NSObject {

    private var statusItem: NSStatusItem!
    private let menu = NSMenu()
    private var catcher: StatusButtonCatcher?
    private var buttonWatch: Timer?
    /// When the launcher was switched the last time.
    private var lastSwitch: Date?

    /// Frame of the menu bar button — non zero once the item is installed.
    var buttonFrame: NSRect { statusItem?.button?.frame ?? .zero }

    /// The button itself, so the self test can send real mouse events to it.
    var button: NSStatusBarButton? { statusItem?.button }

    /// Whether the status item carries a menu. It must not: a status item
    /// with a menu swallows the left click and would only open the menu.
    var hasMenu: Bool { statusItem?.menu != nil }

    /// The items of the menu bar menu.
    var menuItems: [NSMenuItem] { menu.items }

    /// How often the menu was opened.
    private(set) var menuPresentationCount = 0

    /// How often the menu was closed again.
    private(set) var menuDismissCount = 0

    /// How often the launcher was switched by the click catcher.
    private(set) var catchSwitchCount = 0

    /// How often the launcher was switched by the action of the button.
    private(set) var actionSwitchCount = 0

    /// Called right before the menu is opened — used by the self test.
    var onMenuWillPresent: (() -> Void)?

    /// Called after the menu was closed again — used by the self test.
    var onMenuDidClose: (() -> Void)?

    var onToggle: (() -> Void)?
    var onShow: (() -> Void)?
    var onOpenPreferences: (() -> Void)?
    var onReload: (() -> Void)?
    var onQuit: (() -> Void)?

    func install() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        buildMenu()
        attachToButton()

        // The system can replace the button of a status item when the menu
        // bar changes. A replaced button has neither target nor action and
        // would not react to a click any more — so the button is checked
        // from time to time.
        buttonWatch = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.attachToButton()
        }
    }

    /// Puts the click catcher on the button and gives the button its target
    /// and its action again.
    ///
    /// It does nothing when the button is still the same — the image of the
    /// button must not be set again and again, that would make the menu bar
    /// flicker.
    private func attachToButton() {
        guard let button = statusItem?.button else { return }
        guard catcher?.superview !== button else { return }

        catcher?.removeFromSuperview()
        button.image = StatusItemController.makeIcon()
        button.image?.isTemplate = true
        button.toolTip = "Classic Launchpad (⌥Space)"

        // The status item deliberately has no menu: a status item with a
        // menu swallows the left click and would only open the menu.
        statusItem.menu = nil

        let catcher = StatusButtonCatcher(frame: button.bounds)
        catcher.autoresizingMask = [.width, .height]
        catcher.onClick = { [weak self] in
            guard let self else { return }
            self.catchSwitchCount += 1
            self.switchLauncher()
        }
        catcher.onRightClick = { [weak self] in self?.presentMenuFromStatusItem() }
        button.addSubview(catcher)
        self.catcher = catcher

        // The action of the button is only the fallback for the case that
        // the catcher is not on the button any more.
        button.target = self
        button.action = #selector(statusItemClicked(_:))
        button.sendAction(on: [.leftMouseUp])
    }

    private func buildMenu() {
        let show = NSMenuItem(title: "打开 Classic Launchpad", action: #selector(showLauncher), keyEquivalent: "")
        show.target = self
        menu.addItem(show)

        let preferences = NSMenuItem(title: "偏好设置…", action: #selector(openPreferences), keyEquivalent: ",")
        preferences.target = self
        menu.addItem(preferences)

        menu.addItem(.separator())

        let reload = NSMenuItem(title: "重新扫描应用", action: #selector(reloadApps), keyEquivalent: "")
        reload.target = self
        menu.addItem(reload)

        menu.addItem(.separator())

        let quit = NSMenuItem(title: "退出 Classic Launchpad", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
    }

    // MARK: - Clicks

    /// Switches the launcher — once per click.
    ///
    /// The short guard is the last line of defence: two paths that report
    /// the same click would otherwise switch the launcher twice, which looks
    /// like a click that does nothing at all.
    private func switchLauncher() {
        let now = Date()
        if let lastSwitch, now.timeIntervalSince(lastSwitch) < 0.15 { return }
        lastSwitch = now
        onToggle?()
    }

    /// The action of the menu bar button — the fallback for the case that
    /// the click catcher is not on the button any more.
    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        actionSwitchCount += 1
        switchLauncher()
    }

    private func presentMenuFromStatusItem() {
        guard let button = statusItem?.button else { return }
        menuPresentationCount += 1
        onMenuWillPresent?()
        // The menu is presented from the next run loop turn: opening it
        // inside the event dispatch would nest a modal session into the
        // event dispatch itself.
        DispatchQueue.main.async {
            self.presentMenu(from: button)
        }
    }

    private func presentMenu(from sender: NSStatusBarButton) {
        // The menu drops down under the button.
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: 0), in: sender)
        menuDismissCount += 1
        onMenuDidClose?()
    }

    @objc private func showLauncher() {
        onShow?()
    }

    @objc private func openPreferences() {
        onOpenPreferences?()
    }

    @objc private func reloadApps() {
        onReload?()
    }

    @objc private func quit() {
        onQuit?()
        NSApp.terminate(nil)
    }

    deinit {
        buttonWatch?.invalidate()
    }

    /// Draws a small launch-pad-like grid of squares for the menu bar.
    static func makeIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let side: CGFloat = 4.6
            let gap: CGFloat = 1.6
            let originX = (rect.width - (side * 3 + gap * 2)) / 2
            let originY = (rect.height - (side * 3 + gap * 2)) / 2
            NSColor.black.setFill()
            for row in 0..<3 {
                for column in 0..<3 {
                    let square = NSRect(x: originX + CGFloat(column) * (side + gap),
                                        y: originY + CGFloat(2 - row) * (side + gap),
                                        width: side,
                                        height: side)
                    NSBezierPath(roundedRect: square, xRadius: 1.2, yRadius: 1.2).fill()
                }
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
