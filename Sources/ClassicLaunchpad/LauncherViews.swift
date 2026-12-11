import AppKit

/// The search field at the top of the launcher, drawn the way the classic
/// Launchpad draws it: a translucent rounded capsule with a magnifying glass.
final class SearchBarView: NSView {

    let textField = NSTextField()
    var onTextChange: ((String) -> Void)?
    var onSubmit: (() -> Void)?
    /// Scroll gestures over the search field still turn the pages.
    var onScroll: ((NSEvent) -> Void)?

    private let magnifier = NSImage(systemSymbolName: "magnifyingglass",
                                    accessibilityDescription: nil)
    private let clearImage = NSImage(systemSymbolName: "xmark.circle.fill",
                                     accessibilityDescription: nil)
    private var clearButtonRect = NSRect.zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setUp()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setUp()
    }

    private func setUp() {
        wantsLayer = true

        textField.isBezeled = false
        textField.drawsBackground = false
        textField.isEditable = true
        textField.isSelectable = true
        textField.font = NSFont.systemFont(ofSize: 13)
        textField.textColor = NSColor.black.withAlphaComponent(0.85)
        textField.focusRingType = .none
        textField.alignment = .left
        textField.delegate = self
        textField.setContentHuggingPriority(.defaultHigh, for: .vertical)
        textField.cell?.usesSingleLineMode = true
        addSubview(textField)
    }

    override func layout() {
        super.layout()
        let inset: CGFloat = 34
        // A borderless NSTextField draws its text (and the caret) against the
        // TOP of its frame, so the frame is sized to exactly one line and
        // centred in the capsule — otherwise the caret sits too high.
        let lineHeight = SearchBarView.lineHeight(for: textField.font ?? NSFont.systemFont(ofSize: 13))
        textField.frame = NSRect(x: inset,
                                 y: (bounds.height - lineHeight) / 2,
                                 width: max(0, bounds.width - inset - 26),
                                 height: lineHeight)
        let size: CGFloat = 13
        clearButtonRect = NSRect(x: bounds.maxX - 24, y: (bounds.height - size) / 2,
                                 width: size, height: size)
    }

    /// Height of one line of text, used to centre the text field.
    static func lineHeight(for font: NSFont) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading)
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        NSColor.white.withAlphaComponent(0.28).setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.22).setStroke()
        path.lineWidth = 1
        path.stroke()

        if let magnifier {
            let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            let configured = magnifier.withSymbolConfiguration(configuration) ?? magnifier
            configured.isTemplate = true
            NSColor.black.withAlphaComponent(0.55).set()
            configured.draw(in: NSRect(x: 12, y: (bounds.height - 14) / 2, width: 14, height: 14))
        }

        if !textField.stringValue.isEmpty, let clearImage {
            let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
            let configured = clearImage.withSymbolConfiguration(configuration) ?? clearImage
            configured.isTemplate = true
            NSColor.black.withAlphaComponent(0.4).set()
            configured.draw(in: clearButtonRect)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        onScroll?(event)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if clearButtonRect.contains(point), !textField.stringValue.isEmpty {
            textField.stringValue = ""
            onTextChange?("")
            textField.becomeFirstResponder()
            return
        }
        window?.makeFirstResponder(textField)
    }

    func focusSearchField() {
        window?.makeFirstResponder(textField)
    }

    var text: String {
        get { textField.stringValue }
        set { textField.stringValue = newValue }
    }
}

extension SearchBarView: NSTextFieldDelegate {
    func controlTextDidChange(_ notification: Notification) {
        onTextChange?(textField.stringValue)
        needsDisplay = true
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            onSubmit?()
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            return true
        }
        return false
    }
}

/// The row of page dots at the bottom of the launcher.
final class PageDotsView: NSView {

    var pageCount: Int = 1 {
        didSet {
            pageCount = max(1, pageCount)
            needsDisplay = true
        }
    }

    var currentPage: Int = 0 {
        didSet { needsDisplay = true }
    }

    private let dotDiameter: CGFloat = 7
    private let dotSpacing: CGFloat = 12

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard pageCount > 1 else { return }
        let totalWidth = CGFloat(pageCount - 1) * dotSpacing + dotDiameter
        var x = bounds.midX - totalWidth / 2
        let y = bounds.midY - dotDiameter / 2

        for index in 0..<pageCount {
            let rect = NSRect(x: x, y: y, width: dotDiameter, height: dotDiameter)
            let path = NSBezierPath(ovalIn: rect)
            if index == currentPage {
                NSColor.white.withAlphaComponent(0.92).setFill()
            } else {
                NSColor.white.withAlphaComponent(0.42).setFill()
            }
            path.fill()
            x += dotSpacing
        }
    }
}

/// The bar between the search field and the grid: the name of the folder
/// that is open and the way back to the root page.
final class FolderHeaderView: NSView {

    /// The name of the folder — nil hides the whole bar.
    var folderName: String? {
        didSet {
            needsDisplay = true
            backRect = .zero
        }
    }

    /// Called when the user clicks the arrow.
    var onBack: (() -> Void)?

    /// The area of the arrow — only a click on it goes back.
    private var backRect: NSRect = .zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let name = folderName, !name.isEmpty else { return }

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let textSize = (name as NSString).size(withAttributes: attributes)

        let arrowWidth: CGFloat = 16
        let gap: CGFloat = 8
        let total = arrowWidth + gap + textSize.width
        let originX = bounds.midX - total / 2

        // The arrow back to the root page.
        let arrow = NSBezierPath()
        let size: CGFloat = 5
        let center = NSPoint(x: originX + arrowWidth / 2, y: bounds.midY)
        arrow.move(to: NSPoint(x: center.x + size, y: center.y + size))
        arrow.line(to: NSPoint(x: center.x - size, y: center.y))
        arrow.line(to: NSPoint(x: center.x + size, y: center.y - size))
        NSColor.white.withAlphaComponent(0.85).setStroke()
        arrow.lineWidth = 2
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        arrow.stroke()

        backRect = NSRect(x: originX - 4, y: bounds.minY, width: arrowWidth + 8, height: bounds.height)

        // The name of the folder.
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.7)
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.shadowBlurRadius = 3
        var withShadow = attributes
        withShadow[.shadow] = shadow
        (name as NSString).draw(at: NSPoint(x: originX + arrowWidth + gap, y: bounds.midY - textSize.height / 2),
                                withAttributes: withShadow)
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard backRect.contains(point) else { return }
        onBack?()
    }
}

/// Root view: blurred wallpaper, search bar, icon grid and page dots.
final class LauncherRootView: NSView {

    let backgroundView = NSImageView()
    let searchBar = SearchBarView()
    let folderHeader = FolderHeaderView()
    let grid = IconGridView()
    let dots = PageDotsView()

    /// Space reserved at the bottom for the page dots and the Dock.
    private let bottomReserve: CGFloat = 150
    private let menuBarHeight: CGFloat = 30
    private let topOffset: CGFloat = 44
    private let searchHeight: CGFloat = 30

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true

        backgroundView.imageScaling = .scaleProportionallyUpOrDown
        backgroundView.image = nil
        addSubview(backgroundView)

        addSubview(searchBar)
        addSubview(folderHeader)
        addSubview(grid)
        addSubview(dots)

        searchBar.onScroll = { [weak self] event in
            self?.grid.scrollWheel(with: event)
        }
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func layout() {
        super.layout()
        backgroundView.frame = bounds

        let searchWidth: CGFloat = 320
        let searchY = bounds.maxY - menuBarHeight - topOffset - searchHeight
        searchBar.frame = NSRect(x: bounds.midX - searchWidth / 2,
                                 y: searchY,
                                 width: searchWidth,
                                 height: searchHeight)

        // The bar with the name of the folder sits between the search
        // field and the grid — it only takes room when a folder is open.
        let headerVisible = folderHeader.folderName != nil
        let headerHeight: CGFloat = 22
        folderHeader.frame = NSRect(x: 0, y: searchY - headerHeight - 6,
                                    width: bounds.width, height: headerHeight)
        folderHeader.isHidden = !headerVisible

        let gridTop = headerVisible ? searchY - headerHeight - 16 : searchY - 22
        grid.frame = NSRect(x: 0, y: bottomReserve, width: bounds.width,
                            height: max(120, gridTop - bottomReserve))

        dots.frame = NSRect(x: 0, y: 92, width: bounds.width, height: 16)
    }

    /// Scrolls over the empty area below the grid still turn the pages.
    override func scrollWheel(with event: NSEvent) {
        grid.scrollWheel(with: event)
    }

    func setBackground(_ image: NSImage?) {
        backgroundView.image = image
        needsDisplay = true
    }
}
