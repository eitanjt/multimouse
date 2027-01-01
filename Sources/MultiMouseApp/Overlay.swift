import AppKit

struct Motion {
    var from: CGPoint, to: CGPoint, start: Double, duration: Double, bow: CGFloat
    func at(_ t: Double) -> CGPoint {
        guard duration > 0 else { return to }
        let u = min(1, max(0, (t - start) / duration))
        let s = CGFloat(u * u * u * (u * (u * 6 - 15) + 10))
        let dx = to.x - from.x, dy = to.y - from.y
        let b = bow * 4 * s * (1 - s) // sideways bulge, so moves look like a hand rather than a ruler
        return CGPoint(x: from.x + dx * s - dy * b, y: from.y + dy * s + dx * b)
    }
    var end: Double { start + duration }
}

func now() -> Double { CACurrentMediaTime() }

/// One transparent, click-through panel per display. Main thread only.
final class Overlay: NSObject {
    private final class Screen {
        let panel: NSPanel, root = CALayer(), origin: CGPoint
        var sprites: [String: Sprite] = [:]
        init(_ s: NSScreen, primaryHeight: CGFloat) {
            origin = CGPoint(x: s.frame.minX, y: primaryHeight - s.frame.maxY)
            panel = .overlay(s.frame)
            let v = panel.contentView!
            root.frame = v.bounds; root.isGeometryFlipped = true
            root.contentsScale = s.backingScaleFactor
            v.layer!.addSublayer(root)
            panel.setFrame(s.frame, display: false)
        }
    }

    private final class Sprite {
        let body = CALayer(), pointer: Pointer
        private let pill = CALayer()
        init(name: String, task: String?, color: NSColor, scale: CGFloat) {
            pointer = Pointer(color: color, scale: scale)
            body.addSublayer(pill); body.addSublayer(pointer.arrow)
            label(name, task, color, scale)
        }
        /// Who on the first line, what for on the second.
        func label(_ name: String, _ task: String?, _ color: NSColor, _ scale: CGFloat) {
            let ink = color.ink
            var lines = [NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: ink])]
            if let task { lines.append(NSAttributedString(string: task, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: ink])) }
            pill.sublayers?.forEach { $0.removeFromSuperlayer() }
            var y: CGFloat = 3, width: CGFloat = 0
            for l in lines {
                let sz = l.size(), t = CATextLayer()
                t.string = l; t.contentsScale = scale
                t.frame = CGRect(x: 8, y: y, width: ceil(sz.width) + 1, height: ceil(sz.height))
                pill.addSublayer(t)
                y += ceil(sz.height); width = max(width, ceil(sz.width))
            }
            pill.frame = CGRect(x: 13, y: 16, width: width + 17, height: y + 3)
            pill.cornerRadius = task == nil ? (y + 3) / 2 : 9; pill.backgroundColor = color.cgColor
            pill.shadowOpacity = 0.25; pill.shadowRadius = 2; pill.shadowOffset = CGSize(width: 0, height: 1)
        }
        func remove() { body.removeFromSuperlayer(); pointer.tail.removeFromSuperlayer() }
    }

    private struct Model {
        var color: NSColor, task: String?, motion: Motion, trail: [(p: CGPoint, t: Double)] = [], visible = true, pip: Pip? = nil
    }

    private var screens: [Screen] = []
    private var models: [String: Model] = [:]
    private var pips: [String] = []          // names, from the corner up
    private var link: CADisplayLink?
    private let tailLife = 0.4
    /// The private screen, where the user cannot see anything.
    private(set) static var hidden: CGDirectDisplayID?
    func hide(_ id: CGDirectDisplayID?) { Self.hidden = id; arrange() }
    static var userScreens: [NSScreen] {
        NSScreen.screens.filter { ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value != hidden || hidden == nil }
    }

    override init() {
        super.init()
        rebuild()
        NotificationCenter.default.addObserver(self, selector: #selector(rebuild), name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    @objc private func rebuild() {
        link?.invalidate(); link = nil
        screens.forEach { $0.panel.orderOut(nil) }
        let h = NSScreen.screens.first?.frame.height ?? 0
        screens = NSScreen.screens.map { Screen($0, primaryHeight: h) }
        for (n, m) in models { addSprites(n, m.color, m.task) }
        updatePanels(); arrange()
        link = screens.first?.panel.contentView?.displayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }
    private func updatePanels() {
        for s in screens { if models.isEmpty { s.panel.orderOut(nil) } else { s.panel.orderFrontRegardless() } }
    }
    private func addSprites(_ name: String, _ color: NSColor, _ task: String?) {
        for s in screens {
            s.sprites[name]?.remove()
            let sp = Sprite(name: name, task: task, color: color, scale: s.panel.backingScaleFactor)
            s.sprites[name] = sp
            s.root.addSublayer(sp.pointer.tail); s.root.addSublayer(sp.body)
        }
    }

    func add(_ name: String, color: NSColor, task: String?, at p: CGPoint) {
        setPip(name, window: nil, image: nil)
        models[name] = Model(color: color, task: task, motion: Motion(from: p, to: p, start: 0, duration: 0, bow: 0))
        addSprites(name, color, task); updatePanels(); wake()
    }
    func remove(_ name: String) {
        setPip(name, window: nil, image: nil)
        models[name] = nil
        for s in screens { s.sprites.removeValue(forKey: name)?.remove() }
        updatePanels()
    }
    func setTask(_ name: String, _ task: String?) {
        guard let m = models[name] else { return }
        models[name]!.task = task
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for s in screens { s.sprites[name]?.label(name, task, m.color, s.panel.backingScaleFactor) }
        m.pip?.label(name, task)
        CATransaction.commit()
    }
    func move(_ name: String, _ m: Motion) { models[name]?.motion = m; wake() }
    /// Whether the pointer itself is drawn over the screen.
    func setVisible(_ name: String, _ v: Bool) {
        guard let m = models[name], m.visible != v else { return }
        models[name]!.visible = v; wake()
    }

    /// Follows the pointer in a small window in the corner. It appears with the first image and goes when `window` is nil.
    func setPip(_ name: String, window: CGRect?, image: Feed.Frame?) {
        guard let m = models[name] else { return }
        guard let window else {
            guard let pip = m.pip else { return }
            models[name]!.pip = nil; pips.removeAll { $0 == name }
            pip.close(); arrange()
            return
        }
        CATransaction.begin(); CATransaction.setDisableActions(true); defer { CATransaction.commit() }
        let pip = m.pip ?? Pip(name: name, task: m.task, color: m.color, window: window)
        if m.pip == nil { models[name]!.pip = pip; pips.append(name); wake() }
        if pip.window != window { pip.window = window; arrange(); wake() } // it may be on another display now
        if let image { pip.show(image) }
        if pip.ready, !pip.shown { pip.track(m.motion.at(now()), trail: []); arrange() }
    }
    /// A new frame of a window that is already being followed.
    func setImage(_ name: String, _ image: Feed.Frame) {
        guard let pip = models[name]?.pip else { return }
        setPip(name, window: pip.window, image: image)
    }

    /// Stacks the small windows from the bottom right corner up, then in columns to the left, each on its window's display,
    /// or on the main one if that is the private screen.
    private func arrange() {
        var used: [NSScreen: Int] = [:]
        let h = NSScreen.screens.first?.frame.height ?? 0
        for name in pips {
            guard let pip = models[name]?.pip, pip.ready else { continue }
            let w = pip.window, box = CGRect(x: w.minX, y: h - w.maxY, width: w.width, height: w.height)
            func shared(_ s: NSScreen) -> CGFloat { let r = s.frame.intersection(box); return r.isNull ? 0 : r.width * r.height }
            let mine = Self.userScreens
            guard let screen = mine.filter({ shared($0) > 0 }).max(by: { shared($0) < shared($1) }) ?? mine.first else { continue }
            let area = screen.visibleFrame.insetBy(dx: Pip.gap, dy: Pip.gap), i = used[screen, default: 0]
            let rows = max(1, Int((area.height + Pip.gap) / (Pip.size.height + Pip.gap)))
            used[screen] = i + 1
            pip.place(CGPoint(x: area.maxX - CGFloat(i / rows) * (Pip.size.width + Pip.gap), y: area.minY + CGFloat(i % rows) * (Pip.size.height + Pip.gap)))
        }
    }

    func press(_ name: String, at p: CGPoint, right: Bool, count: Int) {
        guard let m = models[name] else { return }
        m.pip?.press(at: p, right: right, count: count)
        guard m.visible else { return }
        for s in screens {
            s.sprites[name]?.pointer.dip()
            ripple(in: s.root, at: CGPoint(x: p.x - s.origin.x, y: p.y - s.origin.y), color: m.color, right: right, count: count)
        }
    }

    private func wake() { link?.isPaused = false }

    @objc private func tick() {
        let t = now()
        var busy = false
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for name in models.keys {
            var m = models[name]!
            let p = m.motion.at(t)
            m.trail.removeAll { t - $0.t > tailLife }
            if m.trail.last.map({ hypot($0.p.x - p.x, $0.p.y - p.y) > 0.5 }) ?? true { m.trail.append((p, t)) }
            if t < m.motion.end || m.trail.count > 1 { busy = true }
            models[name] = m
            if let pip = m.pip { pip.track(p, trail: m.trail.map(\.p)) }
            for s in screens {
                guard let sp = s.sprites[name] else { continue }
                sp.body.isHidden = !m.visible
                guard m.visible else { sp.pointer.tail.isHidden = true; continue }
                sp.body.position = CGPoint(x: p.x - s.origin.x, y: p.y - s.origin.y)
                sp.pointer.drawTail(m.trail.map { CGPoint(x: $0.p.x - s.origin.x, y: $0.p.y - s.origin.y) } + [sp.body.position])
            }
        }
        CATransaction.commit()
        if !busy { link?.isPaused = true }
    }
}

/// The arrow and the ribbon it leaves behind.
final class Pointer {
    let arrow = CAShapeLayer(), tail = CAGradientLayer()
    private let mask = CAShapeLayer()
    init(color: NSColor, scale: CGFloat) {
        tail.mask = mask; mask.fillColor = .black
        tail.colors = [color.withAlphaComponent(0).cgColor, color.withAlphaComponent(0.75).cgColor]
        let p = CGMutablePath()
        p.addLines(between: [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 17), CGPoint(x: 4.6, y: 13), CGPoint(x: 11.8, y: 12.4)])
        p.closeSubpath()
        arrow.path = p; arrow.fillColor = color.cgColor; arrow.strokeColor = .white; arrow.lineWidth = 1.5; arrow.lineJoin = .round
        arrow.shadowOpacity = 0.35; arrow.shadowRadius = 2; arrow.shadowOffset = CGSize(width: 0, height: 1)
        arrow.contentsScale = scale; mask.contentsScale = scale
    }
    /// The arrow dips as if a finger pushed it.
    func dip() {
        let a = CAKeyframeAnimation(keyPath: "transform.scale")
        a.values = [1, 0.68, 1.08, 1]; a.keyTimes = [0, 0.3, 0.7, 1]; a.duration = 0.28
        arrow.add(a, forKey: "dip")
    }
    /// A ribbon that tapers from the arrow back to nothing.
    func drawTail(_ pts: [CGPoint]) {
        guard pts.count > 2, let head = pts.last, let end = pts.first, hypot(head.x - end.x, head.y - end.y) > 2 else { tail.isHidden = true; return }
        var left: [CGPoint] = [], right: [CGPoint] = []
        for i in pts.indices {
            let a = pts[max(0, i - 1)], b = pts[min(pts.count - 1, i + 1)]
            let d = max(0.001, hypot(b.x - a.x, b.y - a.y)), w = 5 * CGFloat(i) / CGFloat(pts.count - 1)
            let n = CGPoint(x: -(b.y - a.y) / d * w, y: (b.x - a.x) / d * w)
            left.append(CGPoint(x: pts[i].x + 3 + n.x, y: pts[i].y + 5 + n.y))
            right.append(CGPoint(x: pts[i].x + 3 - n.x, y: pts[i].y + 5 - n.y))
        }
        let path = CGMutablePath(); path.addLines(between: left + right.reversed()); path.closeSubpath()
        let box = path.boundingBox.insetBy(dx: -1, dy: -1)
        var tr = CGAffineTransform(translationX: -box.minX, y: -box.minY)
        tail.isHidden = false
        tail.frame = box
        mask.frame = CGRect(origin: .zero, size: box.size); mask.path = path.copy(using: &tr)
        tail.startPoint = CGPoint(x: (end.x - box.minX) / box.width, y: (end.y - box.minY) / box.height)
        tail.endPoint = CGPoint(x: (head.x - box.minX) / box.width, y: (head.y - box.minY) / box.height)
    }
}

/// A left click sends out one filled circle, and the second press of a double click a larger one.
/// A right click draws two hollow rounded squares, so the two are easy to tell apart.
func ripple(in layer: CALayer, at p: CGPoint, color: NSColor, right: Bool, count: Int) {
    for wave in 0..<(right ? 2 : 1) {
        let r = CAShapeLayer(), size: CGFloat = right ? 40 : count > 1 ? 58 : 40
        let box = CGRect(x: -size / 2, y: -size / 2, width: size, height: size)
        r.path = right ? CGPath(roundedRect: box, cornerWidth: 9, cornerHeight: 9, transform: nil) : CGPath(ellipseIn: box, transform: nil)
        r.position = p
        r.fillColor = right ? nil : color.withAlphaComponent(0.4).cgColor
        r.strokeColor = color.cgColor; r.lineWidth = right ? 3 : 2.5
        r.shadowColor = .white; r.shadowOpacity = 0.8; r.shadowRadius = 1.5; r.shadowOffset = .zero // stands out on any background
        r.opacity = 0
        layer.insertSublayer(r, at: 0)
        let sc = CABasicAnimation(keyPath: "transform.scale"); sc.fromValue = 0.2; sc.toValue = 1.1
        let op = CAKeyframeAnimation(keyPath: "opacity"); op.values = [1, 1, 0]; op.keyTimes = [0, 0.55, 1]
        let g = CAAnimationGroup(); g.animations = [sc, op]; g.duration = 0.55
        g.beginTime = CACurrentMediaTime() + Double(wave) * 0.16
        g.timingFunction = CAMediaTimingFunction(name: .easeOut)
        r.add(g, forKey: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { r.removeFromSuperlayer() }
    }
}

extension NSPanel {
    /// Transparent, click-through and above everything, on every Space.
    static func overlay(_ frame: CGRect) -> NSPanel {
        let p = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.screenSaverWindow)))
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.backgroundColor = .clear; p.isOpaque = false; p.hasShadow = false
        p.ignoresMouseEvents = true; p.hidesOnDeactivate = false; p.animationBehavior = .none
        let v = NSView(frame: NSRect(origin: .zero, size: frame.size))
        v.wantsLayer = true
        p.contentView = v
        return p
    }
}

extension NSColor {
    /// Black or white, whichever reads better on this color.
    var ink: NSColor {
        let c = usingColorSpace(.sRGB)!
        return 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent > 0.62 ? .black : .white
    }
}
