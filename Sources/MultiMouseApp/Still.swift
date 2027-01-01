import AppKit
import ScreenCaptureKit

/// Covers part of the screen with a picture of itself, so that windows can change places underneath without the user seeing it.
/// The panel is not opaque: macOS then does not count the windows below as covered, and they draw as if they were visible.
enum Still {
    private static let level = 9                // above normal and floating windows, below menus and the Dock
    private static let shadow: CGFloat = 60     // a window's shadow reaches this far outside it
    private static let turn = NSLock()          // a picture taken during another one's turn would show what that one hides

    /// Runs `f` behind a picture of what is now on screen around `w`. Without the permission to capture, it just runs.
    static func over(_ w: Win, _ f: () throws -> Void) rethrows { try over(w.bounds.insetBy(dx: -shadow, dy: -shadow), f) }
    static func over<T>(_ r: CGRect, _ f: () throws -> T) rethrows -> T {
        turn.lock(); defer { turn.unlock() }
        let panels = CGPreflightScreenCaptureAccess() ? show(around: r) : []
        defer {
            if !panels.isEmpty {
                usleep(40_000) // the windows below are back in place, but may not be on the screen yet
                DispatchQueue.main.async { panels.forEach { $0.orderOut(nil) } }
            }
        }
        return try f()
    }

    private static func show(around r: CGRect) -> [NSPanel] {
        let shots = (try? Capture.wait { try await shoot(r) }) ?? []
        guard !shots.isEmpty else { return [] }
        let up = DispatchSemaphore(value: 0)
        var panels: [NSPanel] = []
        DispatchQueue.main.async {
            let top = NSScreen.screens.first?.frame.maxY ?? 0
            panels = shots.map { image, at in
                let p = NSPanel.overlay(CGRect(x: at.minX, y: top - at.maxY, width: at.width, height: at.height))
                p.level = NSWindow.Level(rawValue: level)
                p.contentView?.layer?.contents = image
                p.orderFrontRegardless()
                return p
            }
            CATransaction.flush()
            up.signal()
        }
        up.wait()
        usleep(50_000) // until it is on the screen
        return panels
    }

    /// One picture per display that `r` touches, without the windows that stay above the panel.
    private static func shoot(_ r: CGRect) async throws -> [(CGImage, CGRect)] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let above = content.windows.filter { $0.owningApplication?.processID == getpid() || $0.windowLayer >= level }
        var out: [(CGImage, CGRect)] = []
        for d in content.displays {
            let screen = CGDisplayBounds(d.displayID), part = r.intersection(screen).integral
            guard !part.isNull, part.width > 1, part.height > 1 else { continue }
            let filter = SCContentFilter(display: d, excludingWindows: above)
            let c = Capture.config(part.size, Double(filter.pointPixelScale))
            c.sourceRect = part.offsetBy(dx: -screen.minX, dy: -screen.minY)
            out.append((try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: c), part))
        }
        return out
    }
}
