import AppKit
import ScreenCaptureKit

/// A live picture of one window. Frames only arrive when the window changes, so an idle one costs nothing.
/// It always holds the whole window: following the pointer is then a matter of moving a layer, not of capturing again.
final class Feed: NSObject, SCStreamOutput, SCStreamDelegate {
    struct Frame {
        let pixels: CVPixelBuffer
        let crop: CGRect     // the used part of the image, 0 to 1
        let place: CGRect    // what it shows, in points from the window's top left corner
    }
    let window: Int, size: CGSize
    static let maxPixels = 5e6
    private let scale: Double, pid: pid_t
    private var stream: SCStream?
    private let onFrame: () -> Void
    private let lock = NSLock()
    private var frame: Frame?, print: Int?   // guarded by lock
    // Main thread only.
    private(set) var failedAt: Double?
    private var stopped = false

    /// `scale`: pixels per window point, no more than what is shown.
    init(_ w: Win, scale: Double, onFrame: @escaping () -> Void) {
        window = w.id; pid = w.pid; size = w.bounds.size; self.onFrame = onFrame
        self.scale = min(scale, sqrt(Self.maxPixels / max(1, size.width * size.height)))
        super.init()
        Task { @MainActor in
            do {
                let c = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                guard let sc = c.windows.first(where: { Int($0.windowID) == w.id }) else { throw Failure("no window") }
                let cfg = Capture.config(w.bounds.size, self.scale)
                cfg.minimumFrameInterval = CMTime(value: 1, timescale: 30)
                let s = SCStream(filter: SCContentFilter(desktopIndependentWindow: sc), configuration: cfg, delegate: self)
                try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: .global(qos: .userInteractive))
                try await s.startCapture()
                if self.stopped { try? await s.stopCapture() } else { self.stream = s }
            } catch { self.failedAt = now() }
        }
    }
    func stop() {
        stopped = true
        guard let s = stream else { return }
        stream = nil
        Task { try? await s.stopCapture() }
    }

    /// The latest frame, nil until there is one.
    var image: Frame? { lock.lock(); defer { lock.unlock() }; return frame }

    /// Fingerprint of the latest frame, to tell whether the content moved. nil until the first frame.
    /// Worked out only when asked for, which is while scrolling.
    var fingerprint: Int? {
        lock.lock(); defer { lock.unlock() }
        if print == nil, let frame { print = Self.fingerprint(frame.pixels, scale) }
        return print
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let px = b.imageBuffer else { return }
        let f = locate(px, (CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first ?? [:])
        lock.lock(); frame = f; print = nil; lock.unlock()
        DispatchQueue.main.async { if !self.stopped { self.onFrame() } }
    }
    func stream(_ stream: SCStream, didStopWithError error: Error) { DispatchQueue.main.async { self.failedAt = now() } }

    /// An open menu or sheet belongs to the picture. If it sticks out of the window, macOS shrinks everything to fit
    /// and tells the new size but not the position, so that is worked out from the app's windows.
    private func locate(_ px: CVPixelBuffer, _ info: [SCStreamFrameInfo: Any]) -> Frame {
        let whole = CGRect(origin: .zero, size: size), unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        guard let k = info[.contentScale] as? Double, let f = info[.scaleFactor] as? Double, k > 0, let d = info[.contentRect] as? NSDictionary,
              let r = CGRect(dictionaryRepresentation: d), r.width > 0, r.height > 0 else { return Frame(pixels: px, crop: unit, place: whole) }
        let w = CGFloat(CVPixelBufferGetWidth(px)) / f, h = CGFloat(CVPixelBufferGetHeight(px)) / f
        let crop = CGRect(x: r.minX / w, y: r.minY / h, width: r.width / w, height: r.height / h)
        let total = CGSize(width: r.width / k, height: r.height / k)
        if total.width - size.width < 2, total.height - size.height < 2 { return Frame(pixels: px, crop: crop, place: whole) }
        let list = Win.list(onscreenOnly: true)
        guard let me = list.first(where: { $0.id == window })?.bounds else { return Frame(pixels: px, crop: crop, place: whole) }
        let all = [me] + list.filter { $0.pid == pid && $0.id != window }.map(\.bounds)
        /// Where the whole starts on one axis: at some window's edge, ending at another's, with ours inside.
        func start(_ lo: (CGRect) -> CGFloat, _ hi: (CGRect) -> CGFloat, _ length: CGFloat) -> CGFloat {
            let s = all.map(lo).first { a in a <= lo(me) && a + length >= hi(me) - 2 && all.contains { abs(hi($0) - a - length) < 2 } }
            return (s ?? lo(me)) - lo(me)
        }
        let origin = CGPoint(x: start(\.minX, \.maxX, total.width), y: start(\.minY, \.maxY, total.height))
        return Frame(pixels: px, crop: crop, place: CGRect(origin: origin, size: total))
    }

    /// Samples every third pixel, skipping the title bar and edges, which change when a window gains or loses focus.
    private static func fingerprint(_ px: CVPixelBuffer, _ scale: Double) -> Int {
        CVPixelBufferLockBaseAddress(px, .readOnly); defer { CVPixelBufferUnlockBaseAddress(px, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(px) else { return 0 }
        let w = CVPixelBufferGetWidth(px), h = CVPixelBufferGetHeight(px), row = CVPixelBufferGetBytesPerRow(px)
        let edge = max(1, Int(8 * scale))
        var v = 5381
        for y in stride(from: min(Int(60 * scale), h / 4), to: h - edge, by: 3) {
            let line = (base + y * row).assumingMemoryBound(to: UInt32.self)
            for x in stride(from: edge, to: w - edge, by: 3) { v = v &* 33 &+ Int(line[x]) }
        }
        return v
    }
}
