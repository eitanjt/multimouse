import AppKit

/// A small window in the corner that follows a pointer working in a window the user cannot see.
/// The pointer stays in the middle and the window's picture slides underneath. Main thread only.
final class Pip {
    static let size = CGSize(width: 340, height: 220), gap: CGFloat = 14
    static let zoom: CGFloat = 0.75          // text stays readable, with some room around the pointer
    private static let margin: CGFloat = 30  // room for the shadow
    static var backing: CGFloat { NSScreen.screens.map(\.backingScaleFactor).max() ?? 2 }
    /// Whether these windows appear at all. The user decides this in the menu.
    static var wanted: Bool {
        get { UserDefaults.standard.object(forKey: "pip") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "pip") }
    }

    let panel: NSPanel
    var window: CGRect                       // the followed window, in screen points
    private(set) var shown = false
    private var spot = CGRect.zero           // where the panel is, or is moving to
    private let world = CALayer(), picture = CALayer(), pointer: Pointer, caption = CALayer(), text = CATextLayer()
    private let color: NSColor, scale = Pip.backing
    private var frame: Feed.Frame?           // kept while on screen, so its memory is not reused for a newer frame
    private let center = CGPoint(x: Pip.size.width / 2, y: Pip.size.height / 2)

    init(name: String, task: String?, color: NSColor, window: CGRect) {
        self.window = window; self.color = color
        pointer = Pointer(color: color, scale: scale)
        let m = Self.margin, box = CGRect(origin: .zero, size: Self.size)
        panel = .overlay(CGRect(x: 0, y: 0, width: box.width + 2 * m, height: box.height + 2 * m))
        panel.alphaValue = 0
        let root = CALayer(), shadow = CALayer(), clip = CALayer()
        root.frame = CGRect(origin: CGPoint(x: m, y: m), size: box.size); root.isGeometryFlipped = true
        shadow.frame = box
        shadow.shadowPath = CGPath(roundedRect: box, cornerWidth: 18, cornerHeight: 18, transform: nil)
        shadow.shadowOpacity = 0.4; shadow.shadowRadius = 12; shadow.shadowOffset = CGSize(width: 0, height: 5)
        clip.frame = box; clip.masksToBounds = true; clip.cornerRadius = 18; clip.cornerCurve = .continuous
        clip.backgroundColor = NSColor(white: 0.13, alpha: 1).cgColor // seen past the edges of the window
        clip.borderWidth = 2; clip.borderColor = color.cgColor
        world.anchorPoint = .zero; world.addSublayer(picture)
        picture.contentsGravity = .resize; picture.zPosition = -1
        caption.cornerRadius = 9; caption.backgroundColor = color.cgColor
        text.contentsScale = scale; text.truncationMode = .end
        caption.addSublayer(text)
        for l in [world, pointer.tail, pointer.arrow, caption] { clip.addSublayer(l) }
        root.addSublayer(shadow); root.addSublayer(clip)
        panel.contentView!.layer!.addSublayer(root)
        pointer.arrow.position = center
        label(name, task)
    }

    func label(_ name: String, _ task: String?) {
        let ink = color.ink, s = NSMutableAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .bold), .foregroundColor: ink])
        if let task { s.append(NSAttributedString(string: "  " + task, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: ink])) }
        let sz = s.size(), h = ceil(sz.height), w = min(ceil(sz.width) + 1, Self.size.width - 36)
        text.string = s
        text.frame = CGRect(x: 8, y: 3, width: w, height: h)
        caption.frame = CGRect(x: 10, y: Self.size.height - h - 16, width: w + 16, height: h + 6)
    }

    func show(_ image: Feed.Frame) {
        guard image.pixels !== frame?.pixels, let surface = CVPixelBufferGetIOSurface(image.pixels)?.takeUnretainedValue() else { return }
        picture.contents = surface; picture.contentsRect = image.crop
        let p = image.place, z = Self.zoom
        picture.frame = CGRect(x: p.minX * z, y: p.minY * z, width: p.width * z, height: p.height * z)
        frame = image
    }
    var ready: Bool { frame != nil }

    /// Slides the picture so that the screen point `p` is in the middle.
    func track(_ p: CGPoint, trail: [CGPoint]) {
        let z = Self.zoom
        func px(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale } // whole pixels keep text sharp
        world.position = CGPoint(x: px(center.x - (p.x - window.minX) * z), y: px(center.y - (p.y - window.minY) * z))
        pointer.drawTail(trail.map { CGPoint(x: center.x + ($0.x - p.x) * z, y: center.y + ($0.y - p.y) * z) } + [center])
    }

    func press(at p: CGPoint, right: Bool, count: Int) {
        pointer.dip()
        // Part of the picture, so it stays where the click was when the pointer moves on.
        ripple(in: world, at: CGPoint(x: (p.x - window.minX) * Self.zoom, y: (p.y - window.minY) * Self.zoom), color: color, right: right, count: count)
    }

    /// Bottom right corner of the visible part, in AppKit coordinates.
    func place(_ corner: CGPoint) {
        let m = Self.margin
        let f = CGRect(x: corner.x - Self.size.width - m, y: corner.y - m, width: panel.frame.width, height: panel.frame.height)
        guard f != spot || !shown else { return }
        spot = f
        if shown {
            NSAnimationContext.runAnimationGroup { $0.duration = 0.25; panel.animator().setFrame(f, display: false) }
        } else {
            shown = true
            panel.setFrame(f, display: false); panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { $0.duration = 0.2; panel.animator().alphaValue = 1 }
        }
    }
    func close() {
        guard shown else { return }
        let p = panel
        NSAnimationContext.runAnimationGroup({ $0.duration = 0.2; p.animator().alphaValue = 0 }, completionHandler: { p.orderOut(nil) })
    }
}
