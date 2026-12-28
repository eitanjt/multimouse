import AppKit
import ScreenCaptureKit

/// A live picture of one window. Frames only arrive when the window changes, so an idle one costs nothing.
final class Ghost: NSObject, SCStreamOutput, SCStreamDelegate {
    let window: Int, size: CGSize
    private var stream: SCStream?
    private let onFrame: (IOSurfaceRef) -> Void
    private let lock = NSLock()
    private var print: Int?
    /// Fingerprint of the latest frame, to tell whether the content moved. nil until the first frame.
    var fingerprint: Int? { lock.lock(); defer { lock.unlock() }; return print }
    // Main thread only.
    private(set) var failed = false
    private var stopped = false

    init(_ w: Win, onFrame: @escaping (IOSurfaceRef) -> Void) {
        window = w.id; size = w.bounds.size; self.onFrame = onFrame
        super.init()
        Task { @MainActor in
            do {
                let c = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard let sc = c.windows.first(where: { Int($0.windowID) == w.id }) else { throw Failure("no window") }
                let cfg = Capture.config(w.bounds.size, 1)
                cfg.minimumFrameInterval = CMTime(value: 1, timescale: 12)
                let s = SCStream(filter: SCContentFilter(desktopIndependentWindow: sc), configuration: cfg, delegate: self)
                try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: .global(qos: .userInteractive))
                try await s.startCapture()
                if self.stopped { try? await s.stopCapture() } else { self.stream = s }
            } catch { self.failed = true }
        }
    }
    func stop() {
        stopped = true
        guard let s = stream else { return }
        stream = nil
        Task { try? await s.stopCapture() }
    }
    func stream(_ stream: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let px = b.imageBuffer, let surface = CVPixelBufferGetIOSurface(px)?.takeUnretainedValue() else { return }
        let p = Self.fingerprint(px)
        lock.lock(); print = p; lock.unlock()
        DispatchQueue.main.async { if !self.stopped { self.onFrame(surface) } }
    }
    /// Samples every third pixel, skipping the title bar and edges, which change when a window gains or loses focus.
    private static func fingerprint(_ px: CVPixelBuffer) -> Int {
        CVPixelBufferLockBaseAddress(px, .readOnly); defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(px) else { return 0 }
        let w = CVPixelBufferGetWidth(px), h = CVPixelBufferGetHeight(px), row = CVPixelBufferGetBytesPerRow(px)
        var v = 5381
        for y in stride(from: min(60, h / 4), to: h - 8, by: 3) {
            let line = (base + y * row).assumingMemoryBound(to: UInt32.self)
            for x in stride(from: 8, to: w - 8, by: 3) { v = v &* 33 &+ Int(line[x]) }
        }
        return v
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) { DispatchQueue.main.async { self.failed = true } }
}
