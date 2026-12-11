import AppKit
import Carbon.HIToolbox

/// Captures a key combination for the global hot key.
final class HotKeyRecorderView: NSView {

    /// Called with the new combination. `nil` means "not accepted".
    var onCapture: ((UInt32, UInt32) -> Void)?

    private var isRecording = false
    private var displayText: String = ""
    private var hint: String?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        displayText = SettingsStore.shared.settings.hotKeyDisplayName
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        displayText = SettingsStore.shared.settings.hotKeyDisplayName
    }

    func refresh() {
        displayText = SettingsStore.shared.settings.hotKeyDisplayName
        hint = nil
        needsDisplay = true
    }

    override var acceptsFirstResponder: Bool { true }

    override func becomeFirstResponder() -> Bool {
        isRecording = true
        hint = "按下新的组合键"
        needsDisplay = true
        return true
    }

    override func resignFirstResponder() -> Bool {
        isRecording = false
        hint = nil
        needsDisplay = true
        return true
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else { return }
        let carbonModifiers = HotKeyRecorderView.carbonModifiers(from: event.modifierFlags)
        guard carbonModifiers != 0 else {
            // A shortcut needs at least one modifier, otherwise it would
            // swallow a plain key of every application.
            hint = "请至少按一个修饰键（⌥ / ⌘ / ⌃ / ⇧）"
            needsDisplay = true
            return
        }
        isRecording = false
        hint = nil
        onCapture?(UInt32(event.keyCode), carbonModifiers)
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6)
        NSColor.controlBackgroundColor.setFill()
        path.fill()
        NSColor.separatorColor.setStroke()
        path.lineWidth = 1
        path.stroke()

        let text = hint ?? displayText
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 13),
            .foregroundColor: hint == nil ? NSColor.labelColor : NSColor.secondaryLabelColor
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        let origin = NSPoint(x: bounds.midX - size.width / 2,
                             y: bounds.midY - size.height / 2)
        (text as NSString).draw(at: origin, withAttributes: attributes)
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        if flags.contains(.shift) { mask |= UInt32(shiftKey) }
        if flags.contains(.option) { mask |= UInt32(optionKey) }
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        return mask
    }
}

/// The preferences window: hot key, grid layout, icon size, application
/// names and the Spotlight integration.
final class PreferencesWindowController: NSObject, NSWindowDelegate {

    static let shared = PreferencesWindowController()

    private var window: NSWindow?
    private let store = SettingsStore.shared

    private let hotKeyView = HotKeyRecorderView(frame: NSRect(x: 0, y: 0, width: 160, height: 26))
    private let columnsPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let rowsPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let iconSizeSlider = NSSlider(frame: .zero)
    private let iconSizeLabel = NSTextField(labelWithString: "72 pt")
    private let namesSwitch = NSSwitch()
    private let spotlightSwitch = NSSwitch()
    private let statusLabel = NSTextField(labelWithString: "")

    private override init() {
        super.init()
    }

    /// Renders the preferences window into a PNG file.
    ///
    /// The whole window is captured — frame view with title bar and the
    /// window background. Capturing the content view alone would leave the
    /// background transparent, and the black labels would disappear in every
    /// viewer that draws the image on a dark backdrop.
    func captureScreenshot(to path: String) {
        // The window is brought to the front first: an inactive window draws
        // its controls in the grey "unfocused" look.
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
            guard let window = self.window else {
                NSLog("ClassicLaunchpad: no preferences window")
                exit(1)
            }
            let view = window.contentView?.superview ?? window.contentView!
            view.layoutSubtreeIfNeeded()
            view.displayIfNeeded()
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                NSLog("ClassicLaunchpad: could not create bitmap rep")
                exit(1)
            }
            view.cacheDisplay(in: view.bounds, to: rep)
            guard let data = rep.representation(using: .png, properties: [:]) else {
                NSLog("ClassicLaunchpad: could not encode preferences screenshot")
                exit(1)
            }
            try? data.write(to: URL(fileURLWithPath: path))
            NSLog("ClassicLaunchpad: preferences screenshot written to \(path) "
                  + "(\(rep.pixelsWide)x\(rep.pixelsHigh))")
            exit(0)
        }
    }

    func show() {
        if window == nil { build() }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        refreshControls()
    }

    /// Whether the preferences window is on screen.
    var isOpen: Bool { window?.isVisible ?? false }

    /// Number of adjustable controls in the window: hot key, columns, rows,
    /// icon size, application names and the Spotlight integration.
    var controlCount: Int {
        [hotKeyView, columnsPopUp, rowsPopUp, iconSizeSlider, namesSwitch, spotlightSwitch].count
    }

    // MARK: - Building the window

    private func build() {
        let panel = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 460, height: 392),
                             styleMask: [.titled, .closable],
                             backing: .buffered,
                             defer: false)
        panel.title = "Classic Launchpad 偏好设置"
        panel.isReleasedWhenClosed = false
        panel.delegate = self
        panel.center()

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 14
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        stack.translatesAutoresizingMaskIntoConstraints = false

        stack.addArrangedSubview(row(title: "唤出快捷键", control: hotKeyView,
                                    note: "全局快捷键，点击菜单栏图标后也可打开"))
        stack.addArrangedSubview(row(title: "每页列数", control: columnsPopUp))
        stack.addArrangedSubview(row(title: "每页行数", control: rowsPopUp))
        stack.addArrangedSubview(iconSizeRow())
        stack.addArrangedSubview(switchRow(title: "显示应用名称", control: namesSwitch))
        stack.addArrangedSubview(switchRow(
            title: "聚焦搜索集成",
            control: spotlightSwitch,
            note: "开启时额外检索系统应用索引（外部磁盘、其他位置的 App）；关闭后只列出本地目录中的应用"))
        stack.addArrangedSubview(statusLabel)

        let buttons = NSStackView()
        buttons.orientation = .horizontal
        buttons.spacing = 12
        let reset = NSButton(title: "恢复默认", target: self, action: #selector(resetDefaults))
        let done = NSButton(title: "完成", target: self, action: #selector(closeWindow))
        done.keyEquivalent = "\r"
        buttons.addArrangedSubview(reset)
        buttons.addArrangedSubview(done)
        buttons.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView()
        // The content view draws the window background itself: the window
        // paints its background below the content view, and a capture of the
        // content alone would end up transparent.
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        container.addSubview(stack)
        container.addSubview(buttons)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            stack.topAnchor.constraint(equalTo: container.topAnchor),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            buttons.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -20),
            buttons.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -16),
            buttons.topAnchor.constraint(greaterThanOrEqualTo: stack.bottomAnchor, constant: 12)
        ])
        panel.contentView = container

        configureControls()
        window = panel
    }

    private func row(title: String, control: NSView, note: String? = nil) -> NSView {
        let label = NSTextField(labelWithString: title)
        label.font = NSFont.systemFont(ofSize: 13)
        label.alignment = .right

        let stack = NSStackView(views: [label, control])
        stack.orientation = .horizontal
        stack.spacing = 12
        stack.alignment = .centerY

        let container = NSStackView(views: [stack])
        container.orientation = .vertical
        container.spacing = 3
        container.alignment = .leading
        container.addArrangedSubview(stack)

        if let note {
            let noteLabel = NSTextField(labelWithString: note)
            noteLabel.font = NSFont.systemFont(ofSize: 11)
            noteLabel.textColor = .secondaryLabelColor
            noteLabel.lineBreakMode = .byWordWrapping
            noteLabel.maximumNumberOfLines = 2
            noteLabel.preferredMaxLayoutWidth = 400
            container.addArrangedSubview(noteLabel)
        }

        label.widthAnchor.constraint(equalToConstant: 96).isActive = true
        return container
    }

    private func switchRow(title: String, control: NSView, note: String? = nil) -> NSView {
        row(title: title, control: control, note: note)
    }

    private func iconSizeRow() -> NSView {
        let label = NSTextField(labelWithString: "图标大小")
        label.font = NSFont.systemFont(ofSize: 13)
        label.alignment = .right
        label.widthAnchor.constraint(equalToConstant: 96).isActive = true

        iconSizeSlider.minValue = 48
        iconSizeSlider.maxValue = 104
        iconSizeSlider.isContinuous = true
        iconSizeSlider.target = self
        iconSizeSlider.action = #selector(iconSizeChanged(_:))
        iconSizeSlider.widthAnchor.constraint(equalToConstant: 150).isActive = true

        iconSizeLabel.font = NSFont.systemFont(ofSize: 12)
        iconSizeLabel.textColor = .secondaryLabelColor
        iconSizeLabel.widthAnchor.constraint(equalToConstant: 46).isActive = true

        let stack = NSStackView(views: [label, iconSizeSlider, iconSizeLabel])
        stack.orientation = .horizontal
        stack.spacing = 12
        stack.alignment = .centerY

        let container = NSStackView(views: [stack])
        container.orientation = .vertical
        container.spacing = 3
        container.alignment = .leading
        return container
    }

    private func configureControls() {
        for value in 4...10 {
            columnsPopUp.addItem(withTitle: "\(value) 列")
        }
        for value in 2...8 {
            rowsPopUp.addItem(withTitle: "\(value) 行")
        }
        columnsPopUp.target = self
        columnsPopUp.action = #selector(layoutChanged)
        rowsPopUp.target = self
        rowsPopUp.action = #selector(layoutChanged)
        namesSwitch.target = self
        namesSwitch.action = #selector(namesChanged)
        spotlightSwitch.target = self
        spotlightSwitch.action = #selector(spotlightChanged)

        hotKeyView.onCapture = { [weak self] keyCode, modifiers in
            self?.hotKeyCaptured(keyCode: keyCode, modifiers: modifiers)
        }
    }

    private func refreshControls() {
        let settings = store.settings
        columnsPopUp.selectItem(withTitle: "\(settings.columns) 列")
        rowsPopUp.selectItem(withTitle: "\(settings.rows) 行")
        iconSizeSlider.doubleValue = settings.iconSize
        iconSizeLabel.stringValue = "\(Int(settings.iconSize)) pt"
        namesSwitch.state = settings.showAppNames ? .on : .off
        spotlightSwitch.state = settings.spotlightIntegration ? .on : .off
        hotKeyView.refresh()
        statusLabel.stringValue = ""
    }

    // MARK: - Actions

    @objc private func layoutChanged() {
        let columns = columnsPopUp.indexOfSelectedItem + 4
        let rows = rowsPopUp.indexOfSelectedItem + 2
        store.update { $0.columns = columns; $0.rows = rows }
    }

    @objc private func iconSizeChanged(_ sender: NSSlider) {
        let value = (sender.doubleValue / 4).rounded() * 4
        iconSizeLabel.stringValue = "\(Int(value)) pt"
        store.update { $0.iconSize = value }
    }

    @objc private func namesChanged() {
        let on = namesSwitch.state == .on
        store.update { $0.showAppNames = on }
    }

    @objc private func spotlightChanged() {
        let on = spotlightSwitch.state == .on
        store.update { $0.spotlightIntegration = on }
    }

    private func hotKeyCaptured(keyCode: UInt32, modifiers: UInt32) {
        store.update { $0.hotKeyKeyCode = keyCode; $0.hotKeyModifiers = modifiers }
        hotKeyView.refresh()
    }

    @objc private func resetDefaults() {
        store.resetToDefaults()
        refreshControls()
    }

    @objc private func closeWindow() {
        window?.orderOut(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window?.makeFirstResponder(nil)
    }
}
