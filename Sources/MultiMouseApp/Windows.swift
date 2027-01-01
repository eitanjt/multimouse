import AppKit
import ScreenCaptureKit
import Shared

struct Win {
    let id: Int, pid: pid_t, layer: Int, bounds: CGRect, onscreen: Bool, app: String, title: String, alpha: Double

    init?(_ d: [String: Any]) {
        guard let id = d[kCGWindowNumber as String] as? Int,
              let pid = d[kCGWindowOwnerPID as String] as? pid_t,
              let b = d[kCGWindowBounds as String] as? NSDictionary,
              let r = CGRect(dictionaryRepresentation: b) else { return nil }
        self.id = id; self.pid = pid; bounds = r
        layer = d[kCGWindowLayer as String] as? Int ?? 0
        onscreen = d[kCGWindowIsOnscreen as String] as? Bool ?? false
        app = d[kCGWindowOwnerName as String] as? String ?? ""
        title = d[kCGWindowName as String] as? String ?? ""
        alpha = d[kCGWindowAlpha as String] as? Double ?? 1
    }

    /// Normal, floating and panel windows, plus open menus (101).
    var isUsable: Bool {
        (0...8).contains(layer) || layer == 101 ? alpha > 0 && pid != getpid() && app != "Window Server" && app != "Dock" : false
    }

    var isMenu: Bool { layer == 101 }

    static func list(onscreenOnly: Bool) -> [Win] {
        let opt: CGWindowListOption = onscreenOnly ? [.optionOnScreenOnly, .excludeDesktopElements] : [.optionAll, .excludeDesktopElements]
        return ((CGWindowListCopyWindowInfo(opt, kCGNullWindowID) as? [[String: Any]]) ?? []).compactMap(Win.init)
    }
    static func get(_ id: Int) -> Win? {
        guard id > 0, id <= Int(UInt32.max) else { return nil }
        return ((CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(id)) as? [[String: Any]]) ?? [])
            .compactMap(Win.init).first { $0.id == id }
    }
    /// Also finds windows of a hidden app.
    static func any(_ id: Int) -> Win? { get(id) ?? list(onscreenOnly: false).first { $0.id == id } }
    /// Topmost usable window at a screen point.
    static func at(_ p: CGPoint) -> Win? { list(onscreenOnly: true).first { $0.isUsable && $0.bounds.contains(p) } }

    var info: WindowInfo {
        WindowInfo(id: id, app: app, title: title, width: bounds.width, height: bounds.height, visible: onscreen)
    }
}

enum Capture {
    static func config(_ size: CGSize, _ scale: Double) -> SCStreamConfiguration {
        let c = SCStreamConfiguration()
        c.width = max(1, Int((size.width * scale).rounded())); c.height = max(1, Int((size.height * scale).rounded()))
        c.ignoreShadowsSingleWindow = true; c.showsCursor = false; c.scalesToFit = true
        c.pixelFormat = kCVPixelFormatType_32BGRA
        return c
    }

    /// One window's own pixels, whatever covers it and whichever Space it is on, with the app's open menus drawn on top.
    static func window(_ w: Win, menus: [Win], scale: Double) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        func shot(_ win: Win) async throws -> CGImage? {
            guard let sc = content.windows.first(where: { Int($0.windowID) == win.id }) else { return nil }
            return try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: sc),
                                                              configuration: config(win.bounds.size, scale))
        }
        guard let base = try await shot(w) else { throw Failure("window \(w.id) cannot be captured") }
        guard !menus.isEmpty, let ctx = CGContext(data: nil, width: base.width, height: base.height, bitsPerComponent: 8, bytesPerRow: 0,
                                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return base }
        let h = CGFloat(base.height)
        ctx.draw(base, in: CGRect(x: 0, y: 0, width: base.width, height: base.height))
        for m in menus {
            guard let img = try? await shot(m) else { continue }
            let r = CGRect(x: (m.bounds.minX - w.bounds.minX) * scale, y: (m.bounds.minY - w.bounds.minY) * scale,
                           width: m.bounds.width * scale, height: m.bounds.height * scale)
            ctx.draw(img, in: CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height))
        }
        return ctx.makeImage() ?? base
    }

    /// The main display without MultiMouse's own drawing.
    static func screen(scale: Double) async throws -> CGImage {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let d = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else { throw Failure("no display") }
        let me = content.applications.filter { $0.processID == getpid() }
        return try await SCScreenshotManager.captureImage(
            contentFilter: SCContentFilter(display: d, excludingApplications: me, exceptingWindows: []),
            configuration: config(CGDisplayBounds(d.displayID).size, scale))
    }

    static func save(_ img: CGImage, _ path: String) throws {
        guard let png = NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:]) else { throw Failure("could not encode image") }
        try png.write(to: URL(fileURLWithPath: path))
    }

    /// macOS occasionally refuses a capture for no lasting reason, so try again before giving up.
    static func retrying<T>(_ f: @escaping () async throws -> T) throws -> T {
        for _ in 0..<2 { if let r = try? wait(f) { return r }; usleep(200_000) }
        return try wait(f)
    }

    /// Runs async work from an engine thread.
    static func wait<T>(_ f: @escaping () async throws -> T) throws -> T {
        let done = DispatchSemaphore(value: 0)
        let box = Box<T>()
        Task.detached { do { box.r = .success(try await f()) } catch { box.r = .failure(error) }; done.signal() }
        guard done.wait(timeout: .now() + 10) == .success, let r = box.r else { throw Failure("capture timed out") }
        return try r.get()
    }
    private final class Box<T>: @unchecked Sendable { var r: Result<T, Error>? }
}

struct Failure: Error, LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}
