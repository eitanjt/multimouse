import AppKit
import ScreenCaptureKit

/// Shows the private screen in an ordinary window. It only opens from the menu, and is only for looking. Main thread only.
final class Viewer: NSObject, NSWindowDelegate, SCStreamOutput, SCStreamDelegate {
    private var window: NSWindow?, stream: SCStream?, turn = 0
    private var display: CGDirectDisplayID?
    private var before: NSRunningApplication? // what the user was in, to go back to
    private var frame: CVPixelBuffer?        // kept while shown, so its memory is not reused

    func show(_ id: CGDirectDisplayID) {
        display = id
        if window == nil {
            let size = Desk.size, start = CGSize(width: 960, height: 960 * size.height / size.width)
            let w = NSWindow(contentRect: CGRect(origin: .zero, size: start), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            w.title = "Private Screen"; w.isReleasedWhenClosed = false; w.delegate = self
            w.contentAspectRatio = size; w.contentMinSize = CGSize(width: 480, height: 300)
            w.collectionBehavior = [.moveToActiveSpace, .fullScreenPrimary]
            let v = NSView(); v.wantsLayer = true
            v.layer!.backgroundColor = .black; v.layer!.contentsGravity = .resizeAspect
            w.contentView = v
            window = w
            // On the display where the user opened the menu.
            let at = NSEvent.mouseLocation, mine = Overlay.userScreens
            if let s = mine.first(where: { $0.frame.contains(at) }) ?? mine.first {
                w.setFrameOrigin(CGPoint(x: s.visibleFrame.midX - w.frame.width / 2, y: s.visibleFrame.midY - w.frame.height / 2))
            }
        }
        if let f = NSWorkspace.shared.frontmostApplication, f != .current { before = f }
        NSApp.activate(ignoringOtherApps: true)
        window!.makeKeyAndOrderFront(nil)
        start()
    }
    func close() { window?.close() }

    func windowWillClose(_ n: Notification) {
        stop(); window = nil
        if NSApp.isActive, let before { NSApp.yieldActivation(to: before); before.activate() } // macOS would leave the keyboard with us, without a window
    }
    func windowDidChangeOcclusionState(_ n: Notification) { // costs nothing while nobody can see it
        guard let w = window else { return }
        if w.occlusionState.contains(.visible) { start() } else { stop() }
    }

    private func start() {
        guard stream == nil, let id = display else { return }
        turn += 1
        let mine = turn
        Task { @MainActor in
            do {
                let c = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                guard let d = c.displays.first(where: { $0.displayID == id }) else { throw Failure("no display") }
                let cfg = Capture.config(CGSize(width: d.width, height: d.height), 1.5)
                cfg.minimumFrameInterval = CMTime(value: 1, timescale: 30)
                let s = SCStream(filter: SCContentFilter(display: d, excludingWindows: []), configuration: cfg, delegate: self)
                try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: .global(qos: .userInteractive))
                guard self.turn == mine, self.stream == nil else { return }
                self.stream = s
                try await s.startCapture()
                if self.stream !== s { try? await s.stopCapture() }
            } catch { if self.turn == mine { self.stream = nil } }
        }
    }
    private func stop() {
        turn += 1
        guard let s = stream else { return }
        stream = nil
        Task { try? await s.stopCapture() }
    }

    func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let px = b.imageBuffer else { return }
        DispatchQueue.main.async {
            guard self.stream === s, let layer = self.window?.contentView?.layer, let surface = CVPixelBufferGetIOSurface(px)?.takeUnretainedValue() else { return }
            CATransaction.begin(); CATransaction.setDisableActions(true)
            layer.contents = surface; self.frame = px
            CATransaction.commit()
        }
    }
    func stream(_ s: SCStream, didStopWithError error: Error) { DispatchQueue.main.async { if self.stream === s { self.stream = nil } } }
}
