import AppKit

/// Icons drawn as paths on a 16 pt square, all with the same line weight. SF Symbols would
/// keep their parsed artwork in memory for as long as the app runs.
enum Glyph {
    case copy, snooze, hide, show, attach, appearance, options, done, add, settings, search, trash
    /// Lines to stroke and areas to fill, y pointing up.
    func draw(at origin: CGPoint, stroke: CGMutablePath, fill: CGMutablePath) {
        let move = CGAffineTransform(translationX: origin.x, y: origin.y)
        func line(_ points: [(CGFloat, CGFloat)]) { stroke.addLines(between: points.map { CGPoint(x: $0.0, y: $0.1) }, transform: move) }
        switch self {
        case .copy:
            stroke.addRoundedRect(in: CGRect(x: 2.75, y: 2.75, width: 7.5, height: 7.5), cornerWidth: 1.8, cornerHeight: 1.8, transform: move)
            stroke.move(to: CGPoint(x: 5.75, y: 13.25), transform: move)
            stroke.addLine(to: CGPoint(x: 11.45, y: 13.25), transform: move)
            stroke.addArc(center: CGPoint(x: 11.45, y: 11.45), radius: 1.8, startAngle: .pi / 2, endAngle: 0, clockwise: true, transform: move)
            stroke.addLine(to: CGPoint(x: 13.25, y: 5.75), transform: move)
        case .snooze:
            stroke.move(to: CGPoint(x: 13.1, y: 6.7), transform: move)
            stroke.addArc(center: CGPoint(x: 7.9, y: 7.9), radius: 5.35, startAngle: -0.227, endAngle: 1.79, clockwise: true, transform: move)
            stroke.addCurve(to: CGPoint(x: 13.1, y: 6.7), control1: CGPoint(x: 4.9, y: 9.6), control2: CGPoint(x: 8.9, y: 4.6), transform: move)
        case .hide: line([(3.5, 8), (12.5, 8)])
        case .attach:
            stroke.move(to: CGPoint(x: 12.9, y: 8.3), transform: move)
            stroke.addLine(to: CGPoint(x: 8.1, y: 3.5), transform: move)
            stroke.addCurve(to: CGPoint(x: 3.4, y: 8.2), control1: CGPoint(x: 5, y: 0.6), control2: CGPoint(x: 0.6, y: 5.2), transform: move)
            stroke.addLine(to: CGPoint(x: 8.3, y: 13), transform: move)
            stroke.addCurve(to: CGPoint(x: 11.5, y: 9.8), control1: CGPoint(x: 10.4, y: 14.9), control2: CGPoint(x: 13.4, y: 11.9), transform: move)
            stroke.addLine(to: CGPoint(x: 6.9, y: 5.2), transform: move)
            stroke.addCurve(to: CGPoint(x: 5.2, y: 6.9), control1: CGPoint(x: 5.8, y: 4.2), control2: CGPoint(x: 4.2, y: 5.8), transform: move)
            stroke.addLine(to: CGPoint(x: 9.5, y: 11.2), transform: move)
        case .appearance:
            stroke.addEllipse(in: CGRect(x: 2.75, y: 2.75, width: 10.5, height: 10.5), transform: move)
            fill.move(to: CGPoint(x: 8, y: 13.25), transform: move)
            fill.addArc(center: CGPoint(x: 8, y: 8), radius: 5.25, startAngle: .pi / 2, endAngle: -.pi / 2, clockwise: true, transform: move)
            fill.closeSubpath()
        case .options:
            for x in [3.0, 7, 11] { fill.addEllipse(in: CGRect(x: x, y: 7, width: 2, height: 2), transform: move) }
        case .done: line([(3.4, 8.2), (6.6, 5), (12.6, 11.2)])
        case .add: line([(8, 3.2), (8, 12.8)]); line([(3.2, 8), (12.8, 8)])
        case .settings:
            line([(2.6, 10.8), (7.6, 10.8)]); line([(11.6, 10.8), (13.4, 10.8)])
            line([(2.6, 5.2), (4.4, 5.2)]); line([(8.4, 5.2), (13.4, 5.2)])
            stroke.addEllipse(in: CGRect(x: 7.7, y: 8.9, width: 3.8, height: 3.8), transform: move)
            stroke.addEllipse(in: CGRect(x: 4.5, y: 3.3, width: 3.8, height: 3.8), transform: move)
        case .search:
            stroke.addEllipse(in: CGRect(x: 2.8, y: 4.8, width: 8, height: 8), transform: move)
            line([(9.7, 5.9), (13, 2.6)])
        case .show:
            stroke.move(to: CGPoint(x: 1.8, y: 8), transform: move)
            stroke.addCurve(to: CGPoint(x: 14.2, y: 8), control1: CGPoint(x: 4.6, y: 12.9), control2: CGPoint(x: 11.4, y: 12.9), transform: move)
            stroke.addCurve(to: CGPoint(x: 1.8, y: 8), control1: CGPoint(x: 11.4, y: 3.1), control2: CGPoint(x: 4.6, y: 3.1), transform: move)
            stroke.addEllipse(in: CGRect(x: 6.1, y: 6.1, width: 3.8, height: 3.8), transform: move)
        case .trash:
            line([(3, 11.8), (13, 11.8)]); line([(6.3, 11.8), (6.3, 13.4), (9.7, 13.4), (9.7, 11.8)])
            line([(4.3, 11.8), (4.9, 2.9), (11.1, 2.9), (11.7, 11.8)])
        }
    }
}

/// A row of icon buttons in one view, where stock buttons would each bring their own. The icons are
/// drawn once into its bitmap; the window server would redraw shape layers each time a note moves.
/// Every icon is still a separate button to VoiceOver and to the keyboard.
final class IconStrip: NSView, NSViewToolTipOwner {
    struct Item { var glyph: Glyph; var title: String; let action: () -> Void }
    let itemWidth: CGFloat
    private(set) var items: [Item]
    var tint = NSColor.black { didSet { if oldValue != tint { recolor() } } }
    /// Showing and hiding by opacity: hiding the view would make AppKit rebuild its hit areas each time.
    var isShown = true { didSet { if oldValue != isShown { layer?.opacity = isShown ? 1 : 0; if !isShown { hovered = nil; pressed = nil } } } }
    override func isAccessibilityHidden() -> Bool { !isShown }
    /// Only a picture: no clicks, no highlight, nothing for VoiceOver.
    var isDecoration = false
    /// A button that is busy: its icon makes room for a spinner and it ignores clicks.
    private(set) var busy: Int?
    private let highlight = CALayer()
    private var hovered: Int? { didSet { if oldValue != hovered { updateHighlight() } } }
    private var pressed: Int? { didSet { if oldValue != pressed { updateHighlight() } } }
    private var spinner: NSProgressIndicator?
    private var tracking: NSTrackingArea?

    init(_ items: [Item], itemWidth: CGFloat = 20) {
        self.items = items; self.itemWidth = itemWidth
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        highlight.actions = ["position": NSNull(), "bounds": NSNull()]; layer?.addSublayer(highlight)
        highlight.cornerRadius = 5; highlight.cornerCurve = .continuous; highlight.opacity = 0
        setAccessibilityElement(false)
        recolor()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func cell(_ index: Int) -> NSRect { NSRect(x: CGFloat(index) * itemWidth, y: 0, width: itemWidth, height: bounds.height) }
    private func index(at event: NSEvent) -> Int? {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return nil }
        return min(items.count - 1, Int(point.x / itemWidth))
    }
    override func layout() {
        super.layout()
        needsDisplay = true
        removeAllToolTips()
        for index in items.indices where !isDecoration { addToolTip(cell(index), owner: self, userData: nil) }
    }
    override func setFrameSize(_ size: NSSize) { let changed = size != frame.size; super.setFrameSize(size); if changed { needsLayout = true } }
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let stroke = CGMutablePath(), fill = CGMutablePath()
        for (index, item) in items.enumerated() where index != busy {
            item.glyph.draw(at: CGPoint(x: cell(index).midX - 8, y: bounds.midY - 8), stroke: stroke, fill: fill)
        }
        // One see-through layer, so that lines which cross do not darken.
        context.setAlpha(0.85); context.beginTransparencyLayer(auxiliaryInfo: nil)
        tint.setStroke(); tint.setFill()
        context.setLineWidth(1.25); context.setLineCap(.round); context.setLineJoin(.round)
        context.addPath(stroke); context.strokePath()
        context.addPath(fill); context.fillPath()
        context.endTransparencyLayer()
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); recolor() }
    private func recolor() { effectiveAppearance.performAsCurrentDrawingAppearance(applyTint) }
    private func applyTint() {
        needsDisplay = true
        highlight.backgroundColor = tint.withAlphaComponent(0.12).cgColor
    }
    private func updateHighlight() {
        CATransaction.begin(); defer { CATransaction.commit() }
        guard let index = pressed ?? hovered else { highlight.opacity = 0; return }
        // It fades in and out, but follows the pointer from icon to icon without a trail.
        if pressed != nil { CATransaction.setDisableActions(true) }
        highlight.frame = cell(index).insetBy(dx: 0.5, dy: 1)
        highlight.backgroundColor = tint.withAlphaComponent(pressed != nil && pressed == hovered ? 0.24 : 0.12).cgColor
        highlight.opacity = 1
    }

    func show(_ glyph: Glyph, at index: Int) { items[index].glyph = glyph; needsDisplay = true }
    func rename(_ index: Int, _ title: String) { items[index].title = title }
    func setBusy(_ index: Int?) {
        guard busy != index else { return }
        busy = index; needsDisplay = true
        guard let index else { spinner?.stopAnimation(nil); spinner?.removeFromSuperview(); spinner = nil; return }
        let spinner = NSProgressIndicator(frame: NSRect(x: cell(index).midX - 7, y: bounds.midY - 7, width: 14, height: 14))
        spinner.style = .spinning; spinner.controlSize = .small; spinner.setAccessibilityLabel(items[index].title)
        addSubview(spinner); spinner.startAnimation(nil); self.spinner = spinner
    }
    private func perform(_ index: Int) { if index != busy { items[index].action() } }

    // MARK: Pointer
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }  // It follows the view's size by itself.
        let area = NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseEnteredAndExited, .mouseMoved, .inVisibleRect], owner: self)
        addTrackingArea(area); tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hovered = holdsPointer && !isDecoration ? index(at: event) : nil }
    override func mouseMoved(with event: NSEvent) { hovered = isDecoration ? nil : index(at: event) }
    override func mouseExited(with event: NSEvent) { hovered = nil }
    override func viewDidHide() { super.viewDidHide(); hovered = nil; pressed = nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
    override func mouseDown(with event: NSEvent) { pressed = index(at: event); hovered = pressed }
    override func mouseDragged(with event: NSEvent) { hovered = index(at: event) }
    override func mouseUp(with event: NSEvent) {
        let target = pressed; pressed = nil
        if let target, target == index(at: event) { perform(target) }
    }
    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        items[max(0, min(items.count - 1, Int(point.x / itemWidth)))].title
    }

    // MARK: Keyboard, when full keyboard access is on
    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }
    override func becomeFirstResponder() -> Bool { hovered = hovered ?? 0; return true }
    override func resignFirstResponder() -> Bool { hovered = nil; return true }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: hovered = max(0, (hovered ?? 0) - 1)
        case 124: hovered = min(items.count - 1, (hovered ?? -1) + 1)
        case 36, 49, 76: if let hovered { perform(hovered) }
        default: super.keyDown(with: event)
        }
    }

    // MARK: VoiceOver
    private final class Button: NSAccessibilityElement {
        weak var controls: IconStrip?
        var index = 0
        override func accessibilityPerformPress() -> Bool { controls?.perform(index); return controls != nil }
    }
    private lazy var buttons: [Button] = items.indices.map { index in
        let button = Button(); button.controls = self; button.index = index
        button.setAccessibilityRole(.button); button.setAccessibilityParent(self)
        return button
    }
    override func hitTest(_ point: NSPoint) -> NSView? { isDecoration || !isShown ? nil : super.hitTest(point) }
    override func accessibilityChildren() -> [Any]? {
        if isDecoration || !isShown { return [] }
        for (index, button) in buttons.enumerated() {
            button.setAccessibilityLabel(items[index].title); button.setAccessibilityEnabled(index != busy)
            button.setAccessibilityFrameInParentSpace(cell(index))
        }
        return buttons
    }
}

private extension CGMutablePath {
    func addLines(between points: [CGPoint], transform: CGAffineTransform) {
        guard let first = points.first else { return }
        move(to: first, transform: transform)
        for point in points.dropFirst() { addLine(to: point, transform: transform) }
    }
}
