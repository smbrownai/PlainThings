import AppKit

@MainActor
final class CursorBlinkController {
    private(set) var rate: CursorBlinkRate = .normal
    private(set) var active = false
    private(set) var visible = false
    private var timer: Timer?
    var onChange: ((Bool) -> Void)?
    var isRunning: Bool { timer != nil }

    isolated deinit { timer?.invalidate() }

    func configure(rate: CursorBlinkRate) {
        guard self.rate != rate else { return }
        self.rate = rate; setActive(active, restart: true)
    }
    func setActive(_ active: Bool, restart: Bool = false) {
        guard active != self.active || restart else { return }
        self.active = active; timer?.invalidate(); timer = nil
        let wasVisible = visible; visible = active
        if visible != wasVisible { onChange?(visible) }
        if active, let interval = rate.interval {
            let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            self.timer = timer; RunLoop.main.add(timer, forMode: .common)
        }
    }
    func tick() {
        guard active, rate.interval != nil else { return }
        visible.toggle(); onChange?(visible)
    }
}

final class EditorCursorView: NSView {
    var color: NSColor = .textInsertionPointColor { didSet { needsDisplay = true } }
    var shape: CursorShape = .line { didSet { needsDisplay = true } }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isOpaque: Bool { false }
    override func draw(_ dirtyRect: NSRect) {
        (shape == .block ? color.withAlphaComponent(0.32) : color).setFill()
        bounds.fill()
    }
    static func drawingRect(for caret: NSRect, shape: CursorShape, font: NSFont) -> NSRect {
        let width = shape == .line ? 2.0 : max(2, (" " as NSString).size(withAttributes: [.font: font]).width)
        if shape == .underline { return NSRect(x: caret.minX, y: max(caret.minY, caret.maxY - 2), width: width, height: min(2, max(1, caret.height))) }
        return NSRect(x: caret.minX, y: caret.minY, width: width, height: max(1, caret.height))
    }
}
