import AppKit

/// All notes, in a panel that drops from the menu bar icon. It is plain on purpose: on macOS 27
/// a title bar and stock controls keep about 10 MB for as long as the app runs, even once closed.
final class LibraryPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { close() }
    /// A window without a close button would only beep.
    override func performClose(_ sender: Any?) { close() }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { super.performKeyEquivalent(with: event) || KeyCommands.perform(event) }
}

final class LibraryController: NSWindowController, NSTextFieldDelegate, NSWindowDelegate {
    private static let size = NSSize(width: 340, height: 480), corner: CGFloat = 14
    let grid = FlippedView()
    let scroll = NSScrollView()
    let search = NSTextField()
    let filter = PillTabs()
    let empty = label("", size: 13, color: secondaryInk)
    /// Every note in the current list. Only rows near the visible part have a card.
    private(set) var rows: [StickyNote] = []
    private var realized: [UUID: NoteCard] = [:]
    var cards: [NoteCard] { rows.compactMap { realized[$0.id] } }
    private static let cardHeight: CGFloat = 74, cardGap: CGFloat = 6, pitch = cardHeight + cardGap
    /// Rows kept ready above and below the visible part.
    private static let spareRows = 4
    private var outsideClicks: Any?

    init() {
        let panel = LibraryPanel(contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        super.init(window: panel)
        panel.title = "Notes"; panel.delegate = self
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = true
        panel.level = .popUpMenu; panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false; panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let backdrop = NSVisualEffectView(frame: NSRect(origin: .zero, size: Self.size))
        backdrop.material = .popover; backdrop.blendingMode = .behindWindow; backdrop.state = .active
        backdrop.maskImage = Self.mask
        panel.contentView = backdrop
        // A calm base under the text: the blur alone lets a colorful wallpaper wash out small print.
        backdrop.addSubview(SurfaceView(fill: NSColor.windowBackgroundColor.withAlphaComponent(0.62), radius: Self.corner, frame: backdrop.bounds))
        let content = FlippedView(frame: backdrop.bounds); backdrop.addSubview(content)

        let width = Self.size.width
        let box = SurfaceView(fill: NSColor.labelColor.withAlphaComponent(0.07), radius: 8)
        box.frame = NSRect(x: 12, y: 12, width: width - 24 - 62, height: 30)
        let glass = IconStrip([.init(glyph: .search, title: "") {}]); glass.tint = .secondaryLabelColor; glass.isDecoration = true
        glass.frame = NSRect(x: 5, y: 4, width: 20, height: 22); box.addSubview(glass)
        search.frame = NSRect(x: 28, y: 7, width: box.frame.width - 36, height: 17)
        search.isBordered = false; search.drawsBackground = false; search.focusRingType = .none
        search.font = .systemFont(ofSize: 13); search.placeholderString = "Search"; search.usesSingleLineMode = true
        search.cell?.isScrollable = true; search.delegate = self; search.setAccessibilityLabel("Search notes and attachments")
        box.addSubview(search); content.addSubview(box)

        let actions = IconStrip([
            .init(glyph: .settings, title: "Settings (⌘,)") { AppDelegate.shared.showPreferences() },
            .init(glyph: .add, title: "New note (\(HotKeyManager.display(NoteStore.shared.preferences)))") { AppDelegate.shared.createNote() }
        ], itemWidth: 28)
        actions.tint = .labelColor
        actions.frame = NSRect(x: width - 12 - 56, y: 13, width: 56, height: 28); content.addSubview(actions)

        filter.frame = NSRect(x: 12, y: 52, width: width - 24, height: 26)
        filter.onSelect = { [weak self] _ in self?.scroll.contentView.scroll(to: .zero); self?.refresh() }
        content.addSubview(filter)

        scroll.frame = NSRect(x: 0, y: 88, width: width, height: Self.size.height - 88)
        scroll.drawsBackground = false; scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.documentView = grid
        scroll.scrollerStyle = .overlay; scroll.automaticallyAdjustsContentInsets = false; scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 6, right: 0)
        content.addSubview(scroll)
        empty.alignment = .center; empty.frame = NSRect(x: 20, y: 88 + (Self.size.height - 88) / 2 - 24, width: width - 40, height: 18); content.addSubview(empty)

        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(layoutCards), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }
    /// Rounds the blur itself, which a corner radius on the layer would not.
    private static let mask: NSImage = {
        let side = corner * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: corner, yRadius: corner).fill(); return true
        }
        image.capInsets = NSEdgeInsets(top: corner, left: corner, bottom: corner, right: corner); image.resizingMode = .stretch
        return image
    }()
    func refresh() {
        let store = NoteStore.shared
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        rows = store.notes.filter {
            (filter.selectedSegment == 2 || (filter.selectedSegment == 1 ? $0.hidden : !$0.hidden)) &&
            (query.isEmpty || $0.text.localizedCaseInsensitiveContains(query) || $0.title.localizedCaseInsensitiveContains(query) || $0.attachments.contains { $0.name.localizedCaseInsensitiveContains(query) })
        }.sorted { $0.modified > $1.modified }
        let visible = store.notes.filter { !$0.hidden }.count, hidden = store.notes.count - visible
        filter.titles = ["Desktop  \(visible)", "Hidden  \(hidden)", "All  \(store.notes.count)"]
        empty.stringValue = !query.isEmpty ? "No matches" : filter.selectedSegment == 1 ? "No hidden notes" : "No notes"
        empty.isHidden = !rows.isEmpty
        layoutRows()
    }
    @objc func layoutRows() {
        grid.frame = NSRect(x: 0, y: 0, width: max(280, scroll.contentSize.width), height: max(scroll.contentSize.height - 6, CGFloat(rows.count) * Self.pitch))
        layoutCards()
    }
    /// Builds the cards that have come into view and drops the ones that have left it.
    @objc private func layoutCards() {
        let visible = scroll.documentVisibleRect
        let first = max(0, Int(visible.minY / Self.pitch) - Self.spareRows)
        let last = min(rows.count, Int(visible.maxY / Self.pitch) + 1 + Self.spareRows)
        let focused = focusedCard
        var wanted: [UUID: NoteCard] = [:]
        for index in first..<max(first, last) { place(rows[index], at: index, into: &wanted) }
        // A card with keyboard focus stays, however far the list scrolls.
        if let id = focused?.note?.id, wanted[id] == nil, let index = rows.firstIndex(where: { $0.id == id }) { place(rows[index], at: index, into: &wanted) }
        let previous = realized; realized = wanted
        if let focused, let id = focused.note?.id, let card = wanted[id], card !== focused { window?.makeFirstResponder(card) }
        for (id, card) in previous where wanted[id] !== card { card.removeFromSuperview() }
    }
    private func place(_ note: StickyNote, at index: Int, into wanted: inout [UUID: NoteCard]) {
        let card = realized[note.id].flatMap { $0.note == note ? $0 : nil } ?? NoteCard(note: note)
        let frame = rowFrame(index)
        if card.frame != frame { card.frame = frame }
        if card.superview == nil { grid.addSubview(card) }
        wanted[note.id] = card
    }
    private func rowFrame(_ index: Int) -> NSRect { NSRect(x: 12, y: CGFloat(index) * Self.pitch, width: grid.bounds.width - 24, height: Self.cardHeight) }
    private var focusedCard: NoteCard? {
        var view = window?.firstResponder as? NSView
        while let current = view { if let card = current as? NoteCard { return card }; view = current.superview }
        return nil
    }
    func focusRow(_ index: Int) {
        guard rows.indices.contains(index) else { return }
        grid.scrollToVisible(rowFrame(index).insetBy(dx: 0, dy: -8)); layoutCards()
        window?.makeFirstResponder(realized[rows[index].id])
    }
    func moveFocus(from card: NoteCard, by offset: Int) {
        guard let index = rows.firstIndex(where: { $0.id == card.note?.id }) else { return }
        focusRow(max(0, min(rows.count - 1, index + offset)))
    }
    func controlTextDidChange(_ obj: Notification) { refresh() }
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        // ↓ moves into the list, Return opens the first result, Tab goes to the next tab.
        case #selector(NSResponder.moveDown(_:)): focusRow(0); return !rows.isEmpty
        case #selector(NSResponder.insertNewline(_:)):
            if let first = rows.first, !search.stringValue.isEmpty { open(first.id) }
            return true
        case #selector(NSResponder.insertTab(_:)): filter.step(1); return true
        case #selector(NSResponder.insertBacktab(_:)): filter.step(-1); return true
        case #selector(NSResponder.cancelOperation(_:)):
            if search.stringValue.isEmpty { close() } else { search.stringValue = ""; refresh() }
            return true
        default: return false
        }
    }
    func open(_ id: UUID) { close(); AppDelegate.shared.reveal(id) }
    /// Hangs the panel under `icon` (in screen coordinates), kept inside that screen.
    func present(under icon: NSRect?) {
        guard let window else { return }
        refresh()
        let screen = icon.flatMap { icon in NSScreen.screens.first { $0.frame.intersects(icon) } } ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            let middle = icon?.midX ?? visible.maxX
            let x = min(max(middle - Self.size.width / 2, visible.minX + 8), visible.maxX - Self.size.width - 8)
            window.setFrame(NSRect(x: x, y: visible.maxY - 6 - Self.size.height, width: Self.size.width, height: Self.size.height), display: false)
        }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(search)
        if outsideClicks == nil {
            outsideClicks = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.close() }
        }
    }
    /// Another window took over, unless it is this app asking a question about a note in the list.
    /// It closes a moment later: closing while the keyboard changes hands would leave the note that
    /// was clicked without it.
    func windowDidResignKey(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            if let self, self.window?.isKeyWindow == false, NSApp.modalWindow == nil { self.close() }
        }
    }
    func windowWillClose(_ notification: Notification) {
        if let outsideClicks { NSEvent.removeMonitor(outsideClicks) }
        outsideClicks = nil
        if AppDelegate.shared.library === self { AppDelegate.shared.library = nil; AppDelegate.shared.libraryClosed = Date() }
    }
    deinit { NotificationCenter.default.removeObserver(self) }
}

/// Tabs with a pill that slides to the chosen one. The render server moves it.
final class PillTabs: NSView {
    var titles: [String] = [] { didSet { if oldValue != titles { restyle() } } }
    var selectedSegment = 0 { didSet { if oldValue != selectedSegment { restyle(sliding: true) } } }
    var onSelect: ((Int) -> Void)?
    private let pill = CALayer()
    private var texts: [CATextLayer] = []
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true; layer?.cornerRadius = 8; layer?.cornerCurve = .continuous
        pill.cornerRadius = 6; pill.cornerCurve = .continuous; layer?.addSublayer(pill)
        setAccessibilityElement(true); setAccessibilityRole(.radioGroup); setAccessibilityLabel("Show")
    }
    required init?(coder: NSCoder) { fatalError() }
    private func cell(_ index: Int) -> NSRect {
        let width = bounds.width / CGFloat(max(1, titles.count))
        return NSRect(x: CGFloat(index) * width, y: 0, width: width, height: bounds.height)
    }
    private func restyle(sliding: Bool = false) {
        while texts.count < titles.count {
            let text = CATextLayer(); text.alignmentMode = .center; text.truncationMode = .end
            text.actions = ["contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "foregroundColor": NSNull()]
            layer?.addSublayer(text); texts.append(text)
        }
        CATransaction.begin(); defer { CATransaction.commit() }
        CATransaction.setDisableActions(!sliding)
        CATransaction.setAnimationDuration(0.18); CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.06).cgColor
            pill.backgroundColor = NSColor.labelColor.withAlphaComponent(0.13).cgColor
            pill.frame = cell(selectedSegment).insetBy(dx: 2, dy: 2)
            for (index, text) in texts.enumerated() where index < titles.count {
                let chosen = index == selectedSegment
                text.contentsScale = window?.backingScaleFactor ?? 2
                text.string = NSAttributedString(string: titles[index], attributes: [.font: NSFont.systemFont(ofSize: 12, weight: chosen ? .semibold : .regular), .foregroundColor: chosen ? NSColor.labelColor : NSColor.secondaryLabelColor])
                text.frame = cell(index).insetBy(dx: 4, dy: 0).offsetBy(dx: 0, dy: -5.5)
            }
        }
    }
    override func layout() { super.layout(); restyle() }
    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); restyle() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); restyle() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        choose(max(0, min(titles.count - 1, Int(point.x / max(1, cell(0).width)))))
    }
    func step(_ offset: Int) { choose((selectedSegment + offset + titles.count) % max(1, titles.count)) }
    private func choose(_ index: Int) { guard index != selectedSegment else { return }; selectedSegment = index; onSelect?(index) }

    private final class Tab: NSAccessibilityElement {
        weak var tabs: PillTabs?
        var index = 0
        override func accessibilityPerformPress() -> Bool { tabs?.choose(index); return tabs != nil }
    }
    private var elements: [Tab] = []
    override func accessibilityChildren() -> [Any]? {
        while elements.count < titles.count {
            let tab = Tab(); tab.tabs = self; tab.index = elements.count
            tab.setAccessibilityRole(.radioButton); tab.setAccessibilityParent(self); elements.append(tab)
        }
        for (index, tab) in elements.enumerated() {
            tab.setAccessibilityLabel(titles[index]); tab.setAccessibilityValue(index == selectedSegment ? 1 : 0)
            tab.setAccessibilityFrameInParentSpace(cell(index))
        }
        return elements
    }
}

final class NoteCard: NSView {
    let note: StickyNote?
    private var pointer: PointerTracker?
    private var hovering = false
    /// Built the first time the card is pointed at or focused.
    private(set) var controls: IconStrip?
    /// Hidden notes can be deleted in one click, without a question.
    private(set) var deleteButton: IconStrip?
    private static let snoozeFormatter: DateFormatter = { let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate("EEEjmm"); return f }()
    private static let relative: RelativeDateTimeFormatter = { let f = RelativeDateTimeFormatter(); f.unitsStyle = .short; return f }()
    private static let buttonWidth: CGFloat = 26
    init(note: StickyNote?) {
        self.note = note; super.init(frame: .zero)
        pointer = PointerTracker(self) { [weak self] in self?.hovering = $0; self?.updateControls() }
        setAccessibilityElement(true); setAccessibilityRole(.button); setAccessibilityLabel(note?.title ?? "New note")
        guard let note else { return }
        setAccessibilityHelp(note.hidden ? "Hidden note. Press to show it on the desktop." : "Press to bring this note forward for editing.")
        setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: "Copy") { [weak self] in self?.copyText(); return true },
            NSAccessibilityCustomAction(name: note.hidden ? "Show" : "Hide") { NoteStore.shared.update(note.id) { $0.hidden.toggle() }; return true },
            NSAccessibilityCustomAction(name: "Delete") { AppDelegate.shared.confirmDelete(note.id); return true }
        ])
        if note.hidden {
            let trash = IconStrip([.init(glyph: .trash, title: "Delete now") { NoteStore.shared.delete(note.id) }], itemWidth: Self.buttonWidth)
            trash.tint = .systemRed; addSubview(trash); deleteButton = trash
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    private func copyText() {
        guard let note else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(note.text, forType: .string)
        controls?.show(.done, at: 0)
    }
    private func ensureControls() {
        guard let note, controls == nil else { return }
        let strip = IconStrip([
            .init(glyph: .copy, title: "Copy note") { [weak self] in self?.copyText() },
            .init(glyph: note.hidden ? .show : .hide, title: note.hidden ? "Show note" : "Hide note") { NoteStore.shared.update(note.id) { $0.hidden.toggle() } },
            .init(glyph: .options, title: "More actions") { [weak self] in self?.showMenu() }
        ], itemWidth: Self.buttonWidth)
        strip.tint = .labelColor; addSubview(strip); controls = strip; needsLayout = true
    }
    private var controlsWidth: CGFloat { (controls?.isHidden == false ? 3 : 0) * Self.buttonWidth + (deleteButton == nil ? 0 : Self.buttonWidth) }
    override var acceptsFirstResponder: Bool { true }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10).fill() }
    override func becomeFirstResponder() -> Bool { showControls(true); return true }
    override func resignFirstResponder() -> Bool { DispatchQueue.main.async { [weak self] in self?.updateControls() }; return true }
    func showControls(_ show: Bool) {
        if show { ensureControls() }
        controls?.isHidden = !show; needsDisplay = true
    }
    func updateControls() { showControls(hovering || window?.firstResponder === self) }
    override func layout() {
        super.layout()
        let y = (bounds.height - 26) / 2, trash = deleteButton == nil ? 0 : Self.buttonWidth
        deleteButton?.frame = NSRect(x: bounds.width - 8 - trash, y: y, width: Self.buttonWidth, height: 26)
        controls?.frame = NSRect(x: bounds.width - 8 - trash - 3 * Self.buttonWidth, y: y, width: 3 * Self.buttonWidth, height: 26)
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func accessibilityPerformPress() -> Bool { if let note { AppDelegate.shared.library?.open(note.id) }; return true }
    override func mouseUp(with event: NSEvent) { if bounds.contains(convert(event.locationInWindow, from: nil)) { _ = accessibilityPerformPress() } }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(self) }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 49, 76: _ = accessibilityPerformPress()
        case 125: AppDelegate.shared.library?.moveFocus(from: self, by: 1)
        case 126:
            if AppDelegate.shared.library?.rows.first?.id == note?.id { window?.makeFirstResponder(AppDelegate.shared.library?.search) }
            else { AppDelegate.shared.library?.moveFocus(from: self, by: -1) }
        case 51, 117: if let note { AppDelegate.shared.confirmDelete(note.id) }
        default: super.keyDown(with: event)
        }
    }
    func showMenu() {
        guard let menu = menu(for: NSApp.currentEvent ?? NSEvent()) else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: bounds.width - 40, y: bounds.minY + 14), in: self)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        guard let note else { return nil }
        let menu = NSMenu()
        let open = ClosureMenuItem(note.hidden ? "Show on Desktop" : "Open") { AppDelegate.shared.library?.open(note.id) }
        menu.addItem(open)
        let copy = ClosureMenuItem("Copy Text") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(note.text, forType: .string) }
        menu.addItem(copy)
        if !note.hidden {
            let hide = ClosureMenuItem("Hide") { NoteStore.shared.update(note.id) { $0.hidden = true } }
            menu.addItem(hide)
        }
        menu.addItem(.separator())
        let delete = ClosureMenuItem(note.hidden || note.isBlank ? "Delete" : "Delete…") { AppDelegate.shared.confirmDelete(note.id) }
        menu.addItem(delete)
        return menu
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        guard let note else { return }
        let focused = window?.firstResponder === self
        let card = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        NSColor.labelColor.withAlphaComponent(hovering || focused ? 0.085 : 0.04).setFill(); card.fill()
        NSColor.labelColor.withAlphaComponent(0.06).setStroke(); card.lineWidth = 1; card.stroke()

        // A miniature of the note itself: paper color, folded corner, a few ink lines.
        let chip = NSRect(x: 12, y: (bounds.height - 40) / 2, width: 34, height: 40)
        let fold: CGFloat = 8
        let paper = NSBezierPath()
        paper.move(to: NSPoint(x: chip.minX + 4, y: chip.minY)); paper.line(to: NSPoint(x: chip.maxX - 4, y: chip.minY))
        paper.curve(to: NSPoint(x: chip.maxX, y: chip.minY + 4), controlPoint1: NSPoint(x: chip.maxX - 2, y: chip.minY), controlPoint2: NSPoint(x: chip.maxX, y: chip.minY + 2))
        paper.line(to: NSPoint(x: chip.maxX, y: chip.maxY - fold)); paper.line(to: NSPoint(x: chip.maxX - fold, y: chip.maxY))
        paper.line(to: NSPoint(x: chip.minX + 4, y: chip.maxY))
        paper.curve(to: NSPoint(x: chip.minX, y: chip.maxY - 4), controlPoint1: NSPoint(x: chip.minX + 2, y: chip.maxY), controlPoint2: NSPoint(x: chip.minX, y: chip.maxY - 2))
        paper.line(to: NSPoint(x: chip.minX, y: chip.minY + 4))
        paper.curve(to: NSPoint(x: chip.minX + 4, y: chip.minY), controlPoint1: NSPoint(x: chip.minX, y: chip.minY + 2), controlPoint2: NSPoint(x: chip.minX + 2, y: chip.minY))
        paper.close()
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow(); shadow.shadowColor = NSColor.black.withAlphaComponent(0.18); shadow.shadowBlurRadius = 2; shadow.shadowOffset = NSSize(width: 0, height: -1); shadow.set()
        note.theme.paper.withAlphaComponent(note.hidden ? 0.55 : 1).setFill(); paper.fill()
        NSGraphicsContext.restoreGraphicsState()
        note.theme.ink.withAlphaComponent(0.18).setStroke(); paper.lineWidth = 0.5; paper.stroke()
        let corner = NSBezierPath(); corner.move(to: NSPoint(x: chip.maxX, y: chip.maxY - fold)); corner.line(to: NSPoint(x: chip.maxX - fold, y: chip.maxY - fold)); corner.line(to: NSPoint(x: chip.maxX - fold, y: chip.maxY)); corner.close()
        note.theme.ink.withAlphaComponent(0.16).setFill(); corner.fill()
        note.theme.ink.withAlphaComponent(0.32).setFill()
        for (index, width) in [16.0, 20, 12].enumerated() { NSBezierPath(roundedRect: NSRect(x: chip.minX + 6, y: chip.maxY - 14 - CGFloat(index) * 6, width: width, height: 2), xRadius: 1, yRadius: 1).fill() }
        if note.hidden {
            let line = CGMutablePath(), area = CGMutablePath()
            (note.snoozedUntil == nil ? Glyph.hide : .snooze).draw(at: CGPoint(x: chip.midX - 8, y: chip.minY + 1), stroke: line, fill: area)
            NSGraphicsContext.current?.cgContext.setStrokeColor(note.theme.ink.withAlphaComponent(0.7).cgColor)
            NSGraphicsContext.current?.cgContext.setLineWidth(1.25); NSGraphicsContext.current?.cgContext.addPath(line); NSGraphicsContext.current?.cgContext.strokePath()
        }

        let textX: CGFloat = 58
        // Semantic secondary colors use vibrancy in native controls. Custom-drawn
        // text needs opaque colors or it can turn nearly black on a dark sidebar.
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let secondaryInk = NSColor(calibratedWhite: dark ? 0.82 : 0.35, alpha: 1)
        let tertiaryInk = NSColor(calibratedWhite: dark ? 0.73 : 0.43, alpha: 1)
        let available = bounds.width - textX - (controlsWidth > 0 ? controlsWidth + 14 : 12)
        let style = NSMutableParagraphStyle(); style.lineBreakMode = .byTruncatingTail
        let title = note.text.allSatisfy(\.isWhitespace) ? "Empty note" : note.title
        let body = note.subtitle
        let preview = body.isEmpty ? note.attachments.map(\.name).joined(separator: ", ") : body
        // With nothing between them, the title and date move together to the middle.
        let gap: CGFloat = preview.isEmpty ? 9 : 0
        (title as NSString).draw(in: NSRect(x: textX, y: bounds.height - 29 - gap, width: available, height: 18), withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: note.text.isEmpty ? secondaryInk : primaryInk, .paragraphStyle: style])
        if !preview.isEmpty { (preview as NSString).draw(in: NSRect(x: textX, y: bounds.height - 47, width: available, height: 16), withAttributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: secondaryInk, .paragraphStyle: style]) }
        var meta = [Date().timeIntervalSince(note.modified) < 60 ? "Edited just now" : "Edited " + Self.relative.localizedString(for: note.modified, relativeTo: Date())]
        if !note.attachments.isEmpty { meta.append("\(note.attachments.count) \(note.attachments.count == 1 ? "file" : "files")") }
        if note.stackID != nil { meta.append("Stacked") }
        if note.pinned { meta.append("Above apps") }
        if note.dockEdge != nil { meta.append("Side note") }
        if note.hidden, let wake = note.snoozedUntil { meta.insert("Snoozed until " + Self.snoozeFormatter.string(from: wake), at: 0) }
        (meta.joined(separator: " · ") as NSString).draw(in: NSRect(x: textX, y: 10 + gap, width: available, height: 15), withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: tertiaryInk, .paragraphStyle: style])
    }
}

