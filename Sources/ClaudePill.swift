// What the Claude item looks like: the crab, the session dots and the fixed-size box they sit in.
import AppKit

/// Our own little crab, drawn on a pixel grid in Claude's clay colour.
/// Snaps its claws and shuffles its legs while Claude works, sits still when it's your turn.
final class CrabView: NSView {
    static let clay = NSColor(srgbRed: 0.85, green: 0.47, blue: 0.34, alpha: 1)
    static let cell: CGFloat = 2
    static let frames: [[String]] = [
        ["#.#.....#.#",
         ".#.......#.",
         ".#########.",
         ".##.###.##.",
         ".#########.",
         "..#######..",
         ".#.#...#.#."],
        ["...........",
         "##.......##",
         ".#########.",
         ".##.###.##.",
         ".#########.",
         "..#######..",
         "..#.#.#.#.."],
    ]
    static let size = NSSize(width: CGFloat(frames[0][0].count) * cell, height: CGFloat(frames[0].count) * cell)

    var working = false { didSet { if working != oldValue { updateTimer() } } }
    private var step = 0
    private var timer: Timer?

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { Self.size }

    override func draw(_ dirtyRect: NSRect) {
        Self.clay.setFill()
        for (y, row) in Self.frames[step].enumerated() {
            for (x, c) in row.enumerated() where c == "#" {
                NSRect(x: CGFloat(x) * Self.cell, y: CGFloat(y) * Self.cell, width: Self.cell, height: Self.cell).fill()
            }
        }
    }

    private func updateTimer() {
        timer?.invalidate(); timer = nil
        guard working else { step = 0; needsDisplay = true; return }
        timer = Timer.scheduledTimer(withTimeInterval: 0.32, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.step = 1 - self.step
            self.needsDisplay = true
        }
    }
    deinit { timer?.invalidate() }
}

/// One dot per session, the shown one bright. Draws nothing for a single session.
final class SessionDots: NSView {
    var count = 0 { didSet { if count != oldValue { needsDisplay = true } } }
    var current = 0 { didSet { if current != oldValue { needsDisplay = true } } }
    static let dot: CGFloat = 4, gap: CGFloat = 4, most = 6

    var width: CGFloat {
        guard count > 1 else { return 0 }
        let n = CGFloat(min(count, Self.most))
        return n * Self.dot + (n - 1) * Self.gap
    }

    override func draw(_ dirtyRect: NSRect) {
        guard count > 1 else { return }
        // With more sessions than dots the row scrolls along, keeping the shown one in sight.
        let first = max(0, min(current - Self.most / 2, count - Self.most))
        for i in 0..<min(count, Self.most) {
            NSColor(white: 1, alpha: first + i == current ? 0.95 : 0.3).setFill()
            NSBezierPath(ovalIn: NSRect(x: CGFloat(i) * (Self.dot + Self.gap), y: bounds.midY - Self.dot / 2,
                                        width: Self.dot, height: Self.dot)).fill()
        }
    }
}

/// The Claude item: a box of one fixed size, so nothing next to it moves whatever it says.
/// Crab, then two lines (the conversation's title over what Claude is doing), then the dots.
final class ClaudePill: NSView {
    static let width: CGFloat = 215
    let crab = CrabView()
    let dots = SessionDots()
    private let clip = NSView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let stateLabel = NSTextField(labelWithString: "")
    var onTap: (() -> Void)?
    var onSwipe: ((Int) -> Void)?   // +1 next, -1 previous
    var onHold: (() -> Void)?
    private var holdTimer: Timer?
    private var held = false
    private let fixedWidth: Bool

    var lit = false { didSet { if lit != oldValue { paint() } } }
    private var pressed = false { didSet { if pressed != oldValue { paint() } } }
    var touching: Bool { pressed }
    private var startX: CGFloat = 0
    private var swiped = false

    /// `fixedWidth` false is for the list of sessions, where the boxes share the bar between them.
    init(fixedWidth: Bool = true) {
        self.fixedWidth = fixedWidth
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 30))
        allowedTouchTypes = [.direct]
        wantsLayer = true
        layer?.cornerRadius = 6
        translatesAutoresizingMaskIntoConstraints = false
        if fixedWidth { widthAnchor.constraint(equalToConstant: Self.width).isActive = true }
        heightAnchor.constraint(equalToConstant: 30).isActive = true

        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.textColor = .white
        stateLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        stateLabel.textColor = NSColor(white: 1, alpha: 0.6)
        for l in [titleLabel, stateLabel] {
            l.lineBreakMode = .byTruncatingTail
            l.cell?.truncatesLastVisibleLine = true
            clip.addSubview(l)
        }
        clip.wantsLayer = true
        clip.layer?.masksToBounds = true
        addSubview(crab); addSubview(clip); addSubview(dots)
        paint()
    }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize { NSSize(width: fixedWidth ? Self.width : NSView.noIntrinsicMetric, height: 30) }

    override func layout() {
        super.layout()
        let c = CrabView.size
        crab.frame = NSRect(x: 9, y: ((bounds.height - c.height) / 2).rounded(), width: c.width, height: c.height)
        let dotsWidth = dots.width
        dots.frame = NSRect(x: bounds.width - 9 - dotsWidth, y: 0, width: dotsWidth, height: bounds.height)
        let left = crab.frame.maxX + 8
        let right = dotsWidth > 0 ? dots.frame.minX - 7 : bounds.width - 9
        clip.frame = NSRect(x: left, y: 0, width: right - left, height: bounds.height)
        titleLabel.frame = NSRect(x: 0, y: 14, width: clip.bounds.width, height: 15)
        stateLabel.frame = NSRect(x: 0, y: 1, width: clip.bounds.width, height: 14)
    }

    /// `slide` +1 / -1 pushes the old lines out the way the finger went; 0 just swaps them.
    func show(title: String, state: String, dim: Bool, slide: Int, unhurried: Bool = false) {
        if slide != 0 {
            let t = CATransition()
            t.type = .push
            t.subtype = slide > 0 ? .fromRight : .fromLeft
            t.duration = unhurried ? 0.6 : 0.28
            t.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            clip.layer?.add(t, forKey: "slide")
        }
        if titleLabel.stringValue != title { titleLabel.stringValue = title }
        if stateLabel.stringValue != state { stateLabel.stringValue = state }
        titleLabel.textColor = NSColor(white: 1, alpha: dim ? 0.75 : 1)
    }

    func setDots(count: Int, current: Int) {
        let before = dots.width
        dots.count = count; dots.current = current
        if dots.width != before { needsLayout = true }
    }

    /// Never the clay colour: a turn that just ended only makes the box a little brighter.
    private func paint() {
        CATransaction.begin(); CATransaction.setAnimationDuration(pressed ? 0.08 : 0.35)
        layer?.backgroundColor = NSColor(white: 1, alpha: pressed ? 0.28 : lit ? 0.2 : 0.08).cgColor
        CATransaction.commit()
    }

    override func touchesBegan(with event: NSEvent) {
        guard let t = event.touches(matching: .began, in: self).first else { return }
        startX = t.location(in: self).x
        swiped = false
        held = false
        pressed = true
        holdTimer?.invalidate()
        if onHold != nil {
            holdTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
                guard let self, self.pressed, !self.swiped else { return }
                self.held = true
                self.pressed = false
                self.onHold?()
            }
        }
    }

    override func touchesMoved(with event: NSEvent) {
        guard !swiped, let t = event.touches(matching: .moved, in: self).first else { return }
        let dx = t.location(in: self).x - startX
        if abs(dx) > 22 {
            swiped = true
            pressed = false
            holdTimer?.invalidate()
            onSwipe?(dx < 0 ? 1 : -1)
        }
    }

    override func touchesEnded(with event: NSEvent) {
        holdTimer?.invalidate()
        pressed = false
        if !swiped && !held { onTap?() }
    }

    override func touchesCancelled(with event: NSEvent) { holdTimer?.invalidate(); pressed = false }
    deinit { holdTimer?.invalidate() }
}
