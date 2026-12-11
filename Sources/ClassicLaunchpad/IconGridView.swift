import AppKit

protocol IconGridViewDelegate: AnyObject {
    func iconGrid(_ grid: IconGridView, didRequestLaunch item: AppItem)
    func iconGrid(_ grid: IconGridView, didChangeSelection item: AppItem?)
    func iconGrid(_ grid: IconGridView, didChangePage page: Int)
    /// The user opened a folder.
    func iconGrid(_ grid: IconGridView, didOpenFolder entry: GridEntry)
    /// The user dragged an entry onto another one.
    func iconGrid(_ grid: IconGridView, didMoveEntry entry: GridEntry, onto target: GridEntry)
    /// The menu for a right click on an entry.
    func iconGrid(_ grid: IconGridView, menuFor entry: GridEntry) -> NSMenu?
    /// The menu for a right click on an empty part of the grid.
    func iconGridEmptyAreaMenu(_ grid: IconGridView) -> NSMenu?
}

/// The classic Launchpad grid: a fixed number of columns and rows per page,
/// one page dot per page, keyboard selection, paging by scroll gesture and
/// rearranging the icons by dragging them.
final class IconGridView: NSView {

    /// Icons per row. Classic Launchpad uses 7.
    var columns: Int = 7 {
        didSet {
            if columns != oldValue {
                needsDisplay = true
                needsLayout = true
                clampToPageCount()
            }
        }
    }

    /// Rows per page. Classic Launchpad uses 5.
    var rows: Int = 5 {
        didSet {
            if rows != oldValue {
                needsDisplay = true
                needsLayout = true
                clampToPageCount()
            }
        }
    }

    /// Edge length of an icon in points.
    ///
    /// The size is a setting of the user and never depends on the number of
    /// applications: a launcher that shrinks its icons as the grid grows
    /// ends up as a dense wall of unreadable tiles. More applications mean
    /// more pages — the icons stay as big as they are.
    var iconSize: CGFloat = 72 {
        didSet { if iconSize != oldValue { needsDisplay = true } }
    }

    /// Whether the application name is drawn below the icon.
    var showAppNames: Bool = true {
        didSet { if showAppNames != oldValue { needsDisplay = true } }
    }

    weak var delegate: IconGridViewDelegate?

    /// The entries currently shown (already filtered by the search).
    private(set) var entries: [GridEntry] = []

    private(set) var page: Int = 0
    private(set) var selectedIndex: Int = 0

    private let labelFont = NSFont.systemFont(ofSize: 11, weight: .medium)

    private var scrollAccumulator: CGFloat = 0
    private var lastScrollTimestamp: TimeInterval = 0
    private var mouseDownIndex: Int?

    // MARK: - Dragging

    /// Where the mouse was pressed — a drag starts when it moves far enough.
    private var dragStartPoint: NSPoint = .zero
    /// The entry that is being dragged.
    private var dragIndex: Int?
    /// The entry the dragged one would land on.
    private var dropIndex: Int?
    private var isDragging = false
    /// How far the mouse has to move before a click turns into a drag.
    private let dragThreshold: CGFloat = 6

    // MARK: - Content

    func setEntries(_ entries: [GridEntry]) {
        self.entries = entries
        self.selectedIndex = 0
        self.page = 0
        loadIconsForVisiblePages()
        needsDisplay = true
        delegate?.iconGrid(self, didChangeSelection: entries.first?.app)
    }

    var itemCount: Int { entries.count }
    var pageCount: Int { max(1, Int(ceil(Double(entries.count) / Double(itemsPerPage)))) }
    var itemsPerPage: Int { max(1, columns * rows) }

    /// The entry the selection is on.
    var selectedEntry: GridEntry? {
        guard selectedIndex >= 0, selectedIndex < entries.count else { return nil }
        return entries[selectedIndex]
    }

    /// The application the selection is on — nil when a folder is selected.
    var selectedItem: AppItem? {
        selectedEntry?.app
    }

    /// True once every icon of the current page has arrived — the point at
    /// which the launcher looks complete and is ready to be used.
    var currentPageItemsReady: Bool {
        let first = page * itemsPerPage
        let last = min(first + itemsPerPage, entries.count)
        // An empty page is not ready — the launcher would show nothing.
        guard last > first else { return false }
        for index in first..<last where !entries[index].isReady { return false }
        return true
    }

    /// Only the icons that are on screen are loaded; the rest follows when
    /// the user turns to the page that needs them.
    private func loadIconsForVisiblePages() {
        if LaunchEnvironment.isLegacy {
            // Old behaviour: every icon is loaded right away.
            for entry in entries { entry.loadIconIfNeeded() }
            return
        }
        let first = page * itemsPerPage
        let last = min(first + itemsPerPage, entries.count)
        guard last > first else { return }
        for index in first..<last {
            entries[index].loadIconIfNeeded()
        }
    }

    // MARK: - Selection & paging

    func select(_ index: Int) {
        guard !entries.isEmpty else { return }
        let clamped = max(0, min(index, entries.count - 1))
        let newPage = clamped / itemsPerPage
        selectedIndex = clamped
        if newPage != page {
            page = newPage
            loadIconsForVisiblePages()
            delegate?.iconGrid(self, didChangePage: page)
        }
        delegate?.iconGrid(self, didChangeSelection: selectedItem)
        needsDisplay = true
    }

    func moveSelection(by delta: Int) {
        guard !entries.isEmpty else { return }
        select(selectedIndex + delta)
    }

    func moveSelectionVertically(by rows: Int) {
        guard !entries.isEmpty else { return }
        select(selectedIndex + rows * columns)
    }

    func goToPage(_ newPage: Int) {
        let target = max(0, min(newPage, pageCount - 1))
        guard target != page else { return }
        page = target
        // Keep the selection on the new page.
        let first = target * itemsPerPage
        if selectedIndex < first || selectedIndex >= first + itemsPerPage {
            selectedIndex = min(first, max(0, entries.count - 1))
            delegate?.iconGrid(self, didChangeSelection: selectedItem)
        }
        loadIconsForVisiblePages()
        delegate?.iconGrid(self, didChangePage: page)
        needsDisplay = true
    }

    func nextPage() { goToPage(page + 1) }
    func previousPage() { goToPage(page - 1) }

    /// Keeps the page and the selection inside the grid.
    ///
    /// A bigger page holds more applications, so the page the user is on can
    /// suddenly be beyond the last one — and the range of the current page
    /// would be calculated backwards. The page is therefore clamped and the
    /// selection is moved onto the page that is shown.
    func clampToPageCount() {
        let lastPage = pageCount - 1
        if page > lastPage {
            page = lastPage
            delegate?.iconGrid(self, didChangePage: page)
        }
        let first = page * itemsPerPage
        if selectedIndex < first || selectedIndex >= first + itemsPerPage {
            selectedIndex = min(first, max(0, entries.count - 1))
            delegate?.iconGrid(self, didChangeSelection: selectedItem)
        }
    }

    func launchSelection() {
        guard let entry = selectedEntry else { return }
        if let item = entry.app {
            delegate?.iconGrid(self, didRequestLaunch: item)
        } else {
            delegate?.iconGrid(self, didOpenFolder: entry)
        }
    }

    // MARK: - Geometry

    private func cellSize() -> CGSize {
        CGSize(width: bounds.width / CGFloat(max(1, columns)),
               height: min(bounds.height / CGFloat(max(1, rows)), maxRowHeight))
    }

    /// Rows never grow past this height, so the block of icons stays centred
    /// in the available space instead of stretching to the bottom.
    private var maxRowHeight: CGFloat {
        // The row has to hold the halo, the icon and the name. It grows with
        // the icon, so a bigger icon never overlaps the row below it.
        max(132, contentHeight + 12)
    }

    /// Entries shown on the current page.
    private var itemsOnPage: Int {
        let first = page * itemsPerPage
        guard entries.count > first else { return 0 }
        return min(itemsPerPage, entries.count - first)
    }

    /// Rows the current page uses.
    private var rowsOnPage: Int {
        guard itemsOnPage > 0 else { return 0 }
        return Int(ceil(Double(itemsOnPage) / Double(max(1, columns))))
    }

    /// Height of the block of rows.
    private var blockHeight: CGFloat {
        cellSize().height * CGFloat(rowsOnPage)
    }

    /// Top edge of the block of rows — the block is centred vertically.
    private var blockTop: CGFloat {
        bounds.midY + blockHeight / 2
    }

    /// Number of entries in a row of the current page.
    private func count(inRow row: Int) -> Int {
        let start = row * max(1, columns)
        guard itemsOnPage > start else { return 0 }
        return min(max(1, columns), itemsOnPage - start)
    }

    /// Left edge of a row: a row that is not full is centred horizontally,
    /// so a short list (a search result) sits in the middle of the screen
    /// instead of hanging in the top left corner.
    private func rowOriginX(forRow row: Int) -> CGFloat {
        let width = CGFloat(count(inRow: row)) * cellSize().width
        return (bounds.width - width) / 2
    }

    /// Frame of the icon of the entry at the given global index.
    private func iconFrame(for index: Int) -> NSRect {
        let cell = cellSize()
        let position = index - page * itemsPerPage
        guard position >= 0, position < itemsOnPage else { return .zero }
        let column = position % max(1, columns)
        let row = position / max(1, columns)

        let centerX = rowOriginX(forRow: row) + (CGFloat(column) + 0.5) * cell.width
        let cellTop = blockTop - CGFloat(row) * cell.height
        // The selection halo, the icon and the label form one block, and the
        // block is centred in the cell: the space above the halo and the
        // space below the label are the same.
        let topPadding = max(2, (cell.height - fittedContentHeight) / 2)
        let haloTop = cellTop - topPadding

        return NSRect(x: centerX - iconSize / 2,
                      y: haloTop - highlightPadding - iconSize,
                      width: iconSize,
                      height: iconSize)
    }

    /// Frame of the icon of an entry, in window coordinates.
    func iconFrameInWindow(for index: Int) -> NSRect {
        convert(iconFrame(for: index), to: nil)
    }

    /// Space between the icon and the selection halo around it.
    private let defaultHighlightPadding: CGFloat = 10
    /// Space between the selection halo and the label below it.
    private let haloToLabelGap: CGFloat = 6
    /// Height of the label line.
    private let labelHeight: CGFloat = 16

    /// Total height of one grid cell's content: halo, icon, gap and label.
    ///
    /// This is the height the cell would like to have.
    private var contentHeight: CGFloat {
        var height = iconSize + defaultHighlightPadding * 2
        if showAppNames { height += haloToLabelGap + labelHeight }
        return height
    }

    /// How much of the content does not fit into the row.
    ///
    /// A big icon on a short screen does not fit — and the icons must not
    /// overlap each other. The gaps around the icon shrink first: the name of
    /// an application never lands on the icon of the row above.
    private var shrink: CGFloat {
        max(0, contentHeight - cellSize().height)
    }

    /// Space between the icon and the selection halo around it.
    private var highlightPadding: CGFloat {
        let gapLoss = min(shrink, haloToLabelGap - 1)
        let haloLoss = min(shrink - gapLoss, (defaultHighlightPadding - 2) * 2)
        return max(2, defaultHighlightPadding - haloLoss / 2)
    }

    /// Space between the selection halo and the label below it.
    private var labelGap: CGFloat {
        max(1, haloToLabelGap - min(shrink, haloToLabelGap - 1))
    }

    /// The height the content really takes in the cell.
    private var fittedContentHeight: CGFloat {
        var height = iconSize + highlightPadding * 2
        if showAppNames { height += labelGap + labelHeight }
        return height
    }

    /// Index of the entry under a point, if any.
    private func index(at point: NSPoint) -> Int? {
        let cell = cellSize()
        guard cell.width > 0, cell.height > 0, rowsOnPage > 0 else { return nil }

        let distanceFromTop = blockTop - point.y
        guard distanceFromTop >= 0, distanceFromTop < blockHeight else { return nil }
        let row = Int(distanceFromTop / cell.height)
        guard row < rowsOnPage else { return nil }

        let itemsInRow = count(inRow: row)
        guard itemsInRow > 0 else { return nil }
        let column = Int((point.x - rowOriginX(forRow: row)) / cell.width)
        guard column >= 0, column < itemsInRow else { return nil }

        let position = row * max(1, columns) + column
        let index = page * itemsPerPage + position
        guard index < entries.count else { return nil }
        return index
    }

    // MARK: - Drawing

    private var didMeasureFirstDraw = false

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let drawStart = ProcessInfo.processInfo.systemUptime
        context.saveGState()

        let first = page * itemsPerPage
        let last = min(first + itemsPerPage, entries.count)

        for index in first..<max(first, last) {
            let entry = entries[index]
            let frame = iconFrame(for: index)

            if index == selectedIndex {
                drawSelectionHighlight(around: frame)
            }

            switch entry.kind {
            case .application:
                if let icon = entry.icon {
                    icon.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1)
                } else {
                    drawPlaceholder(in: frame)
                }
            case .folder:
                drawFolder(in: frame, entry: entry)
            }

            if showAppNames {
                drawName(entry.name, below: frame)
            }
        }

        // The place the dragged icon would land.
        if isDragging, let dropIndex, dropIndex != dragIndex {
            drawDropIndicator(at: iconFrame(for: dropIndex))
        }

        context.restoreGState()
        if !didMeasureFirstDraw {
            didMeasureFirstDraw = true
            let duration = (ProcessInfo.processInfo.systemUptime - drawStart) * 1000
            StartupClock.mark(String(format: "first grid draw (%.0f ms)", duration))
        }
    }

    private func drawSelectionHighlight(around frame: NSRect) {
        let highlight = frame.insetBy(dx: -highlightPadding, dy: -highlightPadding)
        let path = NSBezierPath(roundedRect: highlight, xRadius: 12, yRadius: 12)
        NSColor.white.withAlphaComponent(0.28).setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.12).setStroke()
        path.lineWidth = 1
        path.stroke()
    }

    private func drawPlaceholder(in frame: NSRect) {
        let path = NSBezierPath(roundedRect: frame, xRadius: frame.width * 0.22, yRadius: frame.width * 0.22)
        NSColor.white.withAlphaComponent(0.16).setFill()
        path.fill()
    }

    /// A folder is drawn as a soft square with the icons of the applications
    /// it holds — the way the classic Launchpad draws it.
    private func drawFolder(in frame: NSRect, entry: GridEntry) {
        let shape = NSBezierPath(roundedRect: frame,
                                 xRadius: frame.width * 0.22,
                                 yRadius: frame.width * 0.22)
        NSColor.white.withAlphaComponent(0.20).setFill()
        shape.fill()
        NSColor.white.withAlphaComponent(0.30).setStroke()
        shape.lineWidth = 1
        shape.stroke()

        let apps = Array(entry.folderApps.prefix(4))
        guard !apps.isEmpty else {
            // An empty folder shows the symbol of the system.
            if let symbol = NSImage(systemSymbolName: "folder", accessibilityDescription: nil) {
                let configuration = NSImage.SymbolConfiguration(pointSize: frame.height * 0.42, weight: .regular)
                let configured = symbol.withSymbolConfiguration(configuration) ?? symbol
                configured.isTemplate = true
                NSColor.white.withAlphaComponent(0.55).set()
                let inset = frame.insetBy(dx: frame.width * 0.3, dy: frame.height * 0.3)
                configured.draw(in: inset)
            }
            return
        }

        // Up to four applications, laid out in a square.
        let side = frame.width * 0.33
        let gap = frame.width * 0.05
        let block = apps.count <= 1 ? CGFloat(apps.count) * side : 2 * side + gap
        let originX = frame.midX - block / 2
        let originY = frame.midY - block / 2
        for (position, item) in apps.enumerated() {
            let column = position % 2
            let row = position / 2
            let rect = NSRect(x: originX + CGFloat(column) * (side + gap),
                              y: originY + CGFloat(row) * (side + gap),
                              width: side,
                              height: side)
            if let icon = item.icon {
                icon.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1)
            } else {
                drawPlaceholder(in: rect)
            }
        }
    }

    /// The place the dragged icon would land.
    private func drawDropIndicator(at frame: NSRect) {
        let target = frame.insetBy(dx: -highlightPadding, dy: -highlightPadding)
        let path = NSBezierPath(roundedRect: target, xRadius: 12, yRadius: 12)
        NSColor.white.withAlphaComponent(0.16).setFill()
        path.fill()
        NSColor.white.withAlphaComponent(0.55).setStroke()
        path.lineWidth = 2
        path.stroke()
    }

    private func drawName(_ name: String, below iconFrame: NSRect) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail

        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.75)
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.shadowBlurRadius = 3

        let attributes: [NSAttributedString.Key: Any] = [
            .font: labelFont,
            .foregroundColor: NSColor.white,
            .paragraphStyle: paragraph,
            .shadow: shadow
        ]

        let cell = cellSize()
        let rect = NSRect(x: iconFrame.midX - cell.width / 2 + 10,
                          y: iconFrame.minY - highlightPadding - labelGap - labelHeight,
                          width: cell.width - 20,
                          height: labelHeight)
        NSAttributedString(string: name, attributes: attributes).draw(in: rect)
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        mouseDownIndex = index(at: point)
        dragStartPoint = point
        isDragging = false
        dragIndex = nil
        dropIndex = nil
        if let mouseDownIndex {
            select(mouseDownIndex)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let mouseDownIndex else { return }

        if !isDragging {
            let distance = hypot(point.x - dragStartPoint.x, point.y - dragStartPoint.y)
            guard distance > dragThreshold else { return }
            isDragging = true
            dragIndex = mouseDownIndex
        }

        dropIndex = index(at: point)
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let mouseDownIndex else { return }
        self.mouseDownIndex = nil

        if isDragging {
            // The mouse was dragged: the icon is moved, not launched.
            isDragging = false
            let source = dragIndex
            let target = dropIndex
            dragIndex = nil
            dropIndex = nil
            needsDisplay = true
            if let source, let target, source != target {
                delegate?.iconGrid(self, didMoveEntry: entries[source], onto: entries[target])
            }
            return
        }

        guard index(at: point) == mouseDownIndex else { return }
        launchSelection()
    }

    /// The right click opens the menu of the entry under the cursor.
    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let index = index(at: point) else {
            // An empty part of the grid still offers a menu: a new folder
            // can be created there as well.
            guard let menu = delegate?.iconGridEmptyAreaMenu(self) else { return }
            NSMenu.popUpContextMenu(menu, with: event, for: self)
            return
        }
        select(index)
        guard let menu = delegate?.iconGrid(self, menuFor: entries[index]) else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    // MARK: - Scrolling / paging

    override func scrollWheel(with event: NSEvent) {
        let deltaX = event.scrollingDeltaX
        let deltaY = event.scrollingDeltaY
        if ProcessInfo.processInfo.environment["LP_DEBUG_SCROLL"] != nil {
            print("[scroll] dx=\(deltaX) dy=\(deltaY) precise=\(event.hasPreciseScrollingDeltas) page=\(page) pages=\(pageCount) items=\(entries.count) cols=\(columns) rows=\(rows)")
        }
        let horizontal = abs(deltaX) > abs(deltaY)
        let value = horizontal ? deltaX : deltaY
        guard value != 0 else { return }

        if !event.hasPreciseScrollingDeltas {
            // Notched mouse wheel: one notch, one page.
            goToPage(page + (value > 0 ? -1 : 1))
            return
        }

        // Trackpad: accumulate until a flick is recognised.
        let now = event.timestamp
        if now - lastScrollTimestamp > 0.3 { scrollAccumulator = 0 }
        lastScrollTimestamp = now
        scrollAccumulator += value

        if abs(scrollAccumulator) > 45 {
            goToPage(page + (scrollAccumulator > 0 ? -1 : 1))
            scrollAccumulator = 0
        }
    }

    // MARK: - Updates

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.addObserver(
            self, selector: #selector(iconDidLoad(_:)),
            name: .appIconDidLoad, object: nil)
    }

    @objc private func iconDidLoad(_ notification: Notification) {
        needsDisplay = true
    }

    override var acceptsFirstResponder: Bool { true }
}
