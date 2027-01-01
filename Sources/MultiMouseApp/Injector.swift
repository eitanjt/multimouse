import AppKit
import IOKit

private let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
func symbol<T>(_ name: String, _ type: T.Type) -> T? {
    (dlsym(skyLight, name) ?? dlsym(UnsafeMutableRawPointer(bitPattern: -2), name)).map { unsafeBitCast($0, to: type) }
}

/// Posts input straight to one process and window. The real cursor is never involved.
final class Injector {
    private typealias SetLocation = @convention(c) (CGEvent, CGPoint) -> Void
    private let setWindowLocation: SetLocation?
    private let source = CGEventSource(stateID: .privateState)
    private let lock = NSLock()
    private var eventNumber: Int64 = 1000

    // Private: without it a background window sees every click at a bogus position.
    init() { setWindowLocation = symbol("CGEventSetWindowLocation", SetLocation.self) }
    var available: Bool { setWindowLocation != nil }

    /// Tells an app that it became active (or stopped being active) on one window. Only the app is told:
    /// the system's frontmost app, and so the user's keyboard, stay where they are.
    func setActive(_ on: Bool, _ win: Win) {
        guard let getPSN = Self.getPSN, let post = Self.postRecord else { return }
        var psn: UInt64 = 0
        guard getPSN(win.pid, &psn) == 0 else { return }
        var rec = [UInt8](repeating: 0, count: 0xf8)
        rec[0x04] = 0xf8; rec[0x08] = 0x0d; rec[0x8a] = on ? 1 : 2
        withUnsafeBytes(of: UInt32(win.id).littleEndian) { for i in 0..<4 { rec[0x3c + i] = $0[i] } }
        _ = post(&psn, &rec)
        usleep(20000)
    }
    /// Makes an app the active one again with only this window coming forward, not all of its windows.
    func bringBack(_ pid: pid_t, _ window: Int) {
        var psn: UInt64 = 0
        if let getPSN = Self.getPSN, let front = Self.setFront, getPSN(pid, &psn) == 0, front(&psn, UInt32(window), 0x200) == 0 { return } // 0x200: as if the user did it
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }
    /// Hands a window one raw mouse-button record. `point` nil leaves the location blank, which only makes the window key.
    private func button(_ type: UInt8, _ win: Win, at point: CGPoint?, number: Int64) {
        guard let getPSN = Self.getPSN, let post = Self.postRecord else { return }
        var psn: UInt64 = 0
        guard getPSN(win.pid, &psn) == 0 else { return }
        var rec = [UInt8](repeating: 0, count: 0xf8)
        rec.withUnsafeMutableBytes { b in
            b[0x04] = 0xf8; b[0x08] = type; b[0x3a] = 0x10
            b.storeBytes(of: UInt32(win.id), toByteOffset: 0x3c, as: UInt32.self)
            guard let p = point else { for i in 0x20..<0x30 { b[i] = 0xff }; return }
            b.storeBytes(of: Double(win.bounds.minX + p.x), toByteOffset: 0x10, as: Double.self)
            b.storeBytes(of: Double(win.bounds.minY + p.y), toByteOffset: 0x18, as: Double.self)
            b.storeBytes(of: Double(p.x), toByteOffset: 0x20, as: Double.self)
            b.storeBytes(of: Double(p.y), toByteOffset: 0x28, as: Double.self)
            b.storeBytes(of: Int16(truncatingIfNeeded: number & 0x7fff), toByteOffset: 0x8a, as: Int16.self)
            b.storeBytes(of: Int32(1), toByteOffset: 0x8c, as: Int32.self)
            b[0x90] = type == 25 ? 0xff : 0
        }
        _ = post(&psn, &rec)
    }

    /// iPhone Mirroring scrolls wherever the phone's own pointer was last, for example on the tab bar after a tap there.
    /// A middle click moves that pointer without opening anything. Found by mirroir-mcp, pull request 115 (Apache-2.0).
    func park(_ win: Win, _ local: CGPoint) {
        button(1, win, at: nil, number: 0); button(2, win, at: nil, number: 0) // key window, nothing clicked
        let n = nextEventNumber()
        button(25, win, at: local, number: n); usleep(15000)
        button(26, win, at: local, number: n); usleep(30000)
    }

    private static let getPSN = symbol("GetProcessForPID", (@convention(c) (pid_t, UnsafeMutablePointer<UInt64>) -> Int32).self)
    private static let setFront = symbol("_SLPSSetFrontProcessWithOptions", (@convention(c) (UnsafeMutablePointer<UInt64>, UInt32, UInt32) -> Int32).self)
    private static let postRecord = symbol("SLPSPostEventRecordTo", (@convention(c) (UnsafeMutablePointer<UInt64>, UnsafeMutablePointer<UInt8>) -> Int32).self)

    func nextEventNumber() -> Int64 { lock.lock(); defer { lock.unlock() }; eventNumber += 1; return eventNumber }

    private func stamp(_ e: CGEvent, _ win: Win, _ local: CGPoint) {
        for f: UInt32 in [51, 91, 92] { e.setIntegerValueField(CGEventField(rawValue: f)!, value: Int64(win.id)) }
        e.location = CGPoint(x: win.bounds.minX + local.x, y: win.bounds.minY + local.y)
        e.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) // otherwise 0
        setWindowLocation?(e, local)
    }

    enum Phase { case move, down, drag, up }

    func mouse(_ phase: Phase, _ win: Win, _ local: CGPoint, button: CGMouseButton = .left, count: Int = 1,
               flags: CGEventFlags = [], number: Int64 = 0, delta: CGPoint = .zero) {
        let type: CGEventType
        switch (phase, button) {
        case (.move, _): type = .mouseMoved
        case (.down, .left): type = .leftMouseDown
        case (.down, .right): type = .rightMouseDown
        case (.down, _): type = .otherMouseDown
        case (.up, .left): type = .leftMouseUp
        case (.up, .right): type = .rightMouseUp
        case (.up, _): type = .otherMouseUp
        case (.drag, .left): type = .leftMouseDragged
        case (.drag, .right): type = .rightMouseDragged
        case (.drag, _): type = .otherMouseDragged
        }
        guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: .zero, mouseButton: button) else { return }
        if phase != .move {
            e.setIntegerValueField(.mouseEventClickState, value: Int64(count))
            e.setIntegerValueField(.mouseEventNumber, value: number)
            e.setDoubleValueField(.mouseEventPressure, value: phase == .up ? 0 : 1)
        }
        e.setIntegerValueField(.mouseEventDeltaX, value: Int64(delta.x.rounded()))
        e.setIntegerValueField(.mouseEventDeltaY, value: Int64(delta.y.rounded()))
        e.flags = flags
        stamp(e, win, local)
        e.postToPid(win.pid)
    }

    enum ScrollPhase: Int64 { case began = 1, changed = 2, ended = 4 }

    /// One step of a trackpad-style scroll. Some apps, such as iPhone Mirroring, ignore plain wheel events.
    func scroll(_ win: Win, _ local: CGPoint, dx: Int32, dy: Int32, phase: ScrollPhase, flags: CGEventFlags) {
        guard let e = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else { return }
        e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        e.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase.rawValue)
        e.setIntegerValueField(.scrollWheelEventMomentumPhase, value: 0)
        e.flags = flags
        stamp(e, win, local)
        e.postToPid(win.pid)
    }

    /// The registry id of a real trackpad. iPhone Mirroring is picky about scrolls that name no device.
    /// Looked up each time, since a Bluetooth trackpad gets a new id when it reconnects.
    private func trackpadID() -> UInt64? {
        for name in ["AppleMultitouchDevice", "AppleHIDKeyboardEventDriverV2", "IOHIDEventService"] {
            var it: io_iterator_t = 0
            guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(name), &it) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(it) }
            while case let dev = IOIteratorNext(it), dev != 0 {
                defer { IOObjectRelease(dev) }
                var id: UInt64 = 0
                guard IORegistryEntryGetRegistryEntryID(dev, &id) == KERN_SUCCESS, id != 0 else { continue }
                if name != "AppleMultitouchDevice" { return id }
                // A Touch Bar is a multitouch device too, but not a pointer.
                let pairs = IORegistryEntryCreateCFProperty(dev, "DeviceUsagePairs" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [[String: Any]] ?? []
                if pairs.contains(where: { $0["DeviceUsagePage"] as? Int == 1 && [1, 2].contains($0["DeviceUsage"] as? Int ?? 0) }) { return id }
            }
        }
        return nil
    }

    /// A whole two-finger scroll carrying the fields a real trackpad sends: source device, line deltas and velocity.
    /// Field numbers were worked out by the mirroir-mcp project (Apache-2.0), github.com/jfarcand/mirroir-mcp.
    /// `dx`/`dy` move the content. A flick ends with a momentum tail.
    func trackpad(_ win: Win, _ local: CGPoint, dx: Double, dy: Double, duration: Double, flick: Bool, flags: CGEventFlags) {
        let device = trackpadID()
        func post(_ x: Int32, _ y: Int32, vx: Double = 0, vy: Double = 0, phase: Int64, momentum: Int64 = 0) {
            guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: y, wheel2: x, wheel3: 0) else { return }
            func int(_ f: UInt32, _ v: Int64) { e.setIntegerValueField(CGEventField(rawValue: f)!, value: v) }
            func dbl(_ f: UInt32, _ v: Double) { e.setDoubleValueField(CGEventField(rawValue: f)!, value: v) }
            let line = 10.2 // points
            func lines(_ p: Int32) -> Int64 { let n = Int64(Double(p) / line); return n == 0 && abs(p) >= 5 ? (p < 0 ? -1 : 1) : n }
            e.flags = flags
            stamp(e, win, local)
            int(88, 1); int(45, 1); int(137, 1)
            if let device { int(87, Int64(bitPattern: device)) }
            let ticks = mach_absolute_time()
            e.timestamp = ticks
            int(169, Int64(ticks)); int(58, Int64(ticks)); int(101, 4); int(40, Int64(win.pid))
            int(11, lines(y)); int(12, lines(x))
            int(93, Int64(Double(y) / line * 65536)); int(94, Int64(Double(x) / line * 65536))
            dbl(176, -Double(y) / line); dbl(175, -Double(x) / line)
            dbl(178, -vy); dbl(177, -vx)
            int(99, phase); int(123, momentum); int(173, momentum)
            int(96, Int64(y)); int(97, Int64(x)) // last: writing line deltas resets these
            e.postToPid(win.pid)
        }
        // How much of the distance each frame carries.
        let frames = max(5, Int(duration / 0.016))
        var weights = flick ? (1...frames).map(Double.init) : [Double](repeating: 1, count: frames)
        if flick { var m = Double(frames); for _ in 0..<70 { m *= 0.94; weights.append(m) } }
        let sum = weights.reduce(0, +)
        var part = 0.0, sentX = 0.0, sentY = 0.0, vx = 0.0, vy = 0.0
        post(0, 0, phase: 128) // fingers rest on the trackpad
        usleep(50_000)
        for (i, w) in weights.enumerated() {
            part += w
            let x = (dx * part / sum).rounded() - sentX, y = (dy * part / sum).rounded() - sentY
            sentX += x; sentY += y
            if i == frames { post(0, 0, phase: 4); usleep(16000) }
            if i < frames {
                vx = x * 1.75; vy = y * 1.75
                post(Int32(x), Int32(y), vx: vx, vy: vy, phase: i == 0 ? 1 : 2)
                usleep(UInt32(duration / Double(frames) * 1e6))
            } else {
                vx *= 0.94; vy *= 0.94
                post(Int32(x), Int32(y), vx: vx, vy: vy, phase: 0, momentum: i == frames ? 1 : 2)
                usleep(16000)
            }
        }
        if flick { post(0, 0, phase: 0, momentum: 3); return }
        // Fingers that stop before they lift leave no momentum behind.
        for _ in 0..<8 { post(0, 0, phase: 2); usleep(16000) }
        post(0, 0, phase: 4)
    }

    func key(_ code: CGKeyCode, text: String?, _ win: Win, flags: CGEventFlags) {
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
            if let text { let u = Array(text.utf16); e.keyboardSetUnicodeString(stringLength: u.count, unicodeString: u) }
            e.flags = flags
            e.setIntegerValueField(CGEventField(rawValue: 51)!, value: Int64(win.id))
            e.postToPid(win.pid)
            usleep(4000)
        }
    }
}

enum Keys {
    static let codes: [String: CGKeyCode] = {
        var m: [String: CGKeyCode] = [
            "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "esc": 53, "escape": 53,
            "forwarddelete": 117, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
            "left": 123, "right": 124, "down": 125, "up": 126,
            "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100, "f9": 101, "f10": 109, "f11": 103, "f12": 111,
            "-": 27, "=": 24, "[": 33, "]": 30, "\\": 42, ";": 41, "'": 39, ",": 43, ".": 47, "/": 44, "`": 50, "plus": 24, "minus": 27,
        ]
        let rows: [(String, [CGKeyCode])] = [
            ("asdfghjklzxcvb", [0, 1, 2, 3, 5, 4, 38, 40, 37, 6, 7, 8, 9, 11]),
            ("qweryt", [12, 13, 14, 15, 16, 17]), ("123465", [18, 19, 20, 21, 22, 23]),
            ("978", [25, 26, 28]), ("0", [29]), ("ouip", [31, 32, 34, 35]), ("nm", [45, 46]),
        ]
        for (s, c) in rows { for (ch, k) in zip(s, c) { m[String(ch)] = k } }
        return m
    }()

    static func flags(_ mods: [String]) throws -> CGEventFlags {
        var f: CGEventFlags = []
        for m in mods {
            switch m.lowercased() {
            case "cmd", "command": f.insert(.maskCommand)
            case "shift": f.insert(.maskShift)
            case "alt", "opt", "option": f.insert(.maskAlternate)
            case "ctrl", "control": f.insert(.maskControl)
            case "fn": f.insert(.maskSecondaryFn)
            default: throw Failure("unknown modifier '\(m)' (use cmd, shift, alt, ctrl, fn)")
            }
        }
        return f
    }
}
