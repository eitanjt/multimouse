import AppKit
import Shared
import VirtualDisplay

/// The private screen: a display that exists only in software, where agents work without covering, raising or flashing
/// anything on the user's own screens. It opens with the first window that needs it and stays until the user closes it
/// or quits, because macOS may rearrange windows each time a display comes or goes.
final class Desk {
    static let size = CGSize(width: 1920, height: 1200)

    /// A window that was moved here, and where it belongs.
    struct Parked: Codable { let pid: pid_t, window: Int, frame: CGRect, above: [Int] }

    private let gate = NSLock()              // one opening, closing or move at a time
    private let lock = NSLock()              // guards what follows
    private var display: MMVirtualDisplay?
    private var parked: [Int: Parked] = [:]
    private var own: [String: [Int]] = [:]   // windows opened for a session, by its name
    private var taking: Int?                 // the window on its way here
    private var arranged: [CGRect] = []      // the user's displays when the private one was last put in place
    private var broken = false               // it did not work here, and trying again would only make the screen blink
    private let journal = Paths.support.appendingPathComponent("parked.json")
    var onChange: () -> Void = {}            // called on the main thread when the screen opens or closes

    private func locked<T>(_ f: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try f() }

    var id: CGDirectDisplayID? { locked { display?.displayID } }
    /// nil while there is no private screen. Asked anew each time, as macOS moves displays when others come and go.
    var bounds: CGRect? { id.map(CGDisplayBounds).flatMap { $0.isEmpty ? nil : $0 } }
    func holds(_ w: Win) -> Bool { bounds?.contains(CGPoint(x: w.bounds.midX, y: w.bounds.midY)) ?? false }

    /// Whether sessions should work here. The user decides this in the menu.
    static var wanted: Bool {
        get { UserDefaults.standard.object(forKey: "privateScreen") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "privateScreen") }
    }

    /// macOS moves no windows while the Mac is locked.
    static var macLocked: Bool { (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true }

    // MARK: the display

    private static func online() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32), n: UInt32 = 0
        return CGGetOnlineDisplayList(32, &ids, &n) == .success ? Array(ids.prefix(Int(n))) : []
    }
    private static func wait(_ seconds: Double, _ done: () -> Bool) -> Bool {
        let limit = now() + seconds
        while !done() { guard now() < limit else { return false }; usleep(20_000) }
        return true
    }

    /// The user's own displays as they are now.
    private struct Layout {
        struct Screen { let id: CGDirectDisplayID, bounds: CGRect, mirrors: CGDirectDisplayID, mode: CGDisplayMode? }
        let screens: [Screen], main = CGMainDisplayID()
        init(without: CGDirectDisplayID?) {
            screens = Desk.online().filter { $0 != without }.map {
                Screen(id: $0, bounds: CGDisplayBounds($0), mirrors: CGDisplayMirrorsDisplay($0), mode: CGDisplayCopyDisplayMode($0))
            }
        }
        /// Touching the user's screens at a single point, so that the pointer cannot wander in.
        var corner: CGPoint {
            let right = screens.map(\.bounds.maxX).max() ?? 0
            return CGPoint(x: right, y: screens.filter { $0.bounds.maxX == right }.map(\.bounds.maxY).max() ?? 0)
        }
        /// Whether nothing about the user's displays has changed.
        var intact: Bool {
            CGMainDisplayID() == main && screens.allSatisfy { CGDisplayBounds($0.id) == $0.bounds && CGDisplayMirrorsDisplay($0.id) == $0.mirrors }
        }
        /// Puts `new` at the corner and everything else back as it was. With only a built-in screen, macOS may make
        /// the new display the main one and mirror the user's screen onto it. Lasts for this login only.
        func arrange(_ new: CGDirectDisplayID) -> Bool {
            var c: CGDisplayConfigRef?
            guard CGBeginDisplayConfiguration(&c) == .success, let c else { return false }
            if CGDisplayIsInMirrorSet(new) != 0 { CGConfigureDisplayMirrorOfDisplay(c, new, kCGNullDirectDisplay) }
            for s in screens where s.mirrors == kCGNullDirectDisplay {
                if CGDisplayMirrorsDisplay(s.id) != kCGNullDirectDisplay { CGConfigureDisplayMirrorOfDisplay(c, s.id, kCGNullDirectDisplay) }
                if let m = s.mode, CGDisplayBounds(s.id).size != s.bounds.size { CGConfigureDisplayWithDisplayMode(c, s.id, m, nil) }
                CGConfigureDisplayOrigin(c, s.id, Int32(s.bounds.minX), Int32(s.bounds.minY))
            }
            CGConfigureDisplayOrigin(c, new, Int32(corner.x), Int32(corner.y))
            return CGCompleteDisplayConfiguration(c, .forSession) == .success
        }
    }

    private static let sorry = "macOS did not add a private screen next to yours"

    /// Opens the private screen unless it is there already. Takes a second or so.
    private func open() throws {
        if let id = self.id {
            if Self.online().contains(id) { return }
            locked { display = nil }
        }
        guard !Self.macLocked else { throw Failure("the Mac is locked") }
        guard !locked({ broken }) else { throw Failure(Self.sorry) }
        let before = Layout(without: nil), frames = Frames(self), size = Self.size
        defer { frames.keep() }
        guard let d = MMVirtualDisplay(name: "MultiMouse", width: UInt32(size.width), height: UInt32(size.height), serial: 1) else {
            locked { broken = true }
            throw Failure("this macOS version cannot make a private screen")
        }
        let id = d.displayID
        func sized() -> Bool { CGDisplayBounds(id).size == size }
        let ok = [true, false].contains { retina in
            // Applied again once it is there: macOS first restores the size it remembers for this display.
            guard d.applyWidth(UInt32(size.width), height: UInt32(size.height), retina: retina),
                  Self.wait(5, { Self.online().contains(id) }) else { return false }
            if Self.wait(0.5, sized) { return true }
            return d.applyWidth(UInt32(size.width), height: UInt32(size.height), retina: retina) && Self.wait(1.5, sized)
        }
        func apart() -> Bool { CGDisplayIsInMirrorSet(id) == 0 && !before.screens.contains { $0.bounds.intersects(CGDisplayBounds(id)) } }
        // macOS may rearrange things a moment later, so it has to hold.
        let placed = ok && (0..<3).contains { _ in
            guard before.arrange(id), Self.wait(1, { before.intact && apart() }) else { return false }
            usleep(300_000)
            return before.intact && apart()
        }
        guard placed else { locked { broken = true }; throw Failure(Self.sorry) } // `d` goes, and the display with it
        locked { display = d; arranged = before.screens.map(\.bounds) }
        DispatchQueue.main.async { self.onChange() }
    }

    /// Returns every window and removes the display. `quitting`: nothing runs afterwards, so tidy up before returning.
    func close(quitting: Bool = false) {
        gate.lock(); defer { gate.unlock() }
        guard id != nil else { return }
        let back = locked { Array(parked.keys) }
        for w in back { giveBack(w) }
        if !back.isEmpty { usleep(300_000) } // else macOS remembers them as part of this display, and moves them there the next time it opens
        let frames = Frames(self)
        // Windows that were opened here have no other place; macOS moves them to the user's screen.
        locked { display = nil; own = [:] }
        if !quitting, locked({ !parked.isEmpty }) { locked { parked = [:] }; recover() }
        frames.keep(quitting ? 1.5 : 9, wait: quitting)
        DispatchQueue.main.async { self.onChange() }
    }

    /// The displays changed, for example because the user plugged one in. Keeps the private one at the corner.
    func displaysChanged() {
        guard gate.try() else { return } // our own doing
        defer { gate.unlock() }
        guard let id, let b = bounds else { return }
        let l = Layout(without: id), now = l.screens.map(\.bounds)
        guard now != locked({ arranged }) else { return } // once per change, as macOS may not accept the exact corner
        locked { arranged = now }
        if b.origin != l.corner { _ = l.arrange(id) }
    }

    /// macOS resizes and moves windows some seconds after a display comes or goes. This remembers where they were.
    private final class Frames {
        private let before: [Win], start = now()
        private weak var desk: Desk?
        init(_ desk: Desk) {
            self.desk = desk
            before = Win.list(onscreenOnly: true).filter { $0.isUsable && !$0.isMenu && !desk.holds($0) }
        }
        /// `seconds`: how long to go on. `wait`: only return after that.
        func keep(_ seconds: Double = 9, wait: Bool = false) {
            let (before, start, desk) = (before, start, desk)
            func run() {
                var done: Set<Int> = []
                while now() - start < seconds {
                    usleep(100_000)
                    // The user is moving windows; anything out of place may be their doing.
                    if CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: .leftMouseDragged) < now() - start { return }
                    let list = Win.list(onscreenOnly: true)
                    for w in before where !done.contains(w.id) && desk?.isOurs(w.id) != true {
                        guard let b = list.first(where: { $0.id == w.id }), b.bounds != w.bounds, let e = AX.window(w.pid, w.id) else { continue }
                        done.insert(w.id)
                        AX.setFrame(e, w.bounds, w.pid)
                    }
                }
            }
            if wait { run() } else { DispatchQueue.global().async(execute: run) }
        }
    }

    // MARK: windows

    /// Whether a window is here, or on its way, because of a session.
    private func isOurs(_ w: Int) -> Bool { locked { parked[w] != nil || taking == w || own.values.contains { $0.contains(w) } } }
    /// Opens the screen ahead of time.
    func prepare() throws { gate.lock(); defer { gate.unlock() }; try open() }
    var isOpen: Bool { id != nil }
    /// Everything the user's own displays show.
    var outside: CGRect { Self.online().filter { $0 != id }.map(CGDisplayBounds).reduce(.null) { $0.union($1) } }

    /// Moves a window here. `above`: the windows on top of it, which go back on top when it returns.
    /// `owner`: the session it was opened for; such a window stays here instead of returning.
    func take(_ w: Win, above: [Win] = [], owner: String? = nil) throws {
        gate.lock(); defer { gate.unlock() }
        guard !Self.macLocked else { throw Failure("the Mac is locked") }
        guard let e = AX.window(w.pid, w.id) else { throw Failure("\(w.app) does not let its window be moved") }
        if AX.get(e, "AXFullScreen") as? Bool == true { throw Failure("the window is full screen") }
        if AX.get(e, kAXMinimizedAttribute) as? Bool == true { throw Failure("the window is minimized") }
        locked { taking = w.id }; defer { locked { taking = nil } }
        try open()
        guard let screen = bounds else { throw Failure("the private screen is gone") }
        defer { if let owner, Win.any(w.id).map(holds) == true { locked { own[owner, default: []].append(w.id) } } }
        if holds(w) { return }
        if owner == nil {
            locked { parked[w.id] = Parked(pid: w.pid, window: w.id, frame: w.bounds, above: above.map(\.id)) }
            save()
        }
        let area = CGRect(x: screen.minX + 10, y: screen.minY + 40, width: screen.width - 20, height: screen.height - 50) // below its menu bar
        let size = CGSize(width: min(w.bounds.width, area.width), height: min(w.bounds.height, area.height))
        let others = Win.list(onscreenOnly: true).filter { $0.isUsable && $0.id != w.id && holds($0) }.map(\.bounds)
        let spot = CGRect(origin: Self.place(size, in: area, others), size: size)
        AX.setFrame(e, spot, w.pid)
        guard Self.wait(1, { Win.any(w.id).map(holds) ?? false }) else {
            AX.setFrame(e, w.bounds, w.pid)
            if owner == nil { locked { parked[w.id] = nil }; save() }
            throw Failure("\(w.app) does not let its window be moved")
        }
    }

    /// The window opened earlier for a session of this name, if it is still here.
    func own(_ name: String) -> Win? { (locked { own[name] } ?? []).lazy.compactMap(Win.get).first(where: holds) }

    func giveBack(window: Int) {
        gate.lock(); defer { gate.unlock() }
        giveBack(window)
    }
    private func giveBack(_ window: Int) {
        guard let p = locked({ parked[window] }) else { return }
        var home = true
        // What could not be moved now is still in the journal, for when the Mac is unlocked.
        defer { if home { locked { parked[window] = nil }; save() } }
        guard let w = Win.get(window), w.pid == p.pid, holds(w), let e = AX.window(p.pid, window) else { return }
        // Still out of sight here, so this is when to get what covered it back on top.
        let order = Win.list(onscreenOnly: true)
        if let me = order.firstIndex(where: { $0.id == window }) {
            for v in p.above.reversed() {
                if let i = order.firstIndex(where: { $0.id == v }), i > me, let a = AX.window(order[i].pid, v) { AXUIElementPerformAction(a, kAXRaiseAction as CFString) }
            }
        }
        AX.setFrame(e, Self.reachable(p.frame, without: id), p.pid)
        home = Self.wait(1) { Win.get(window).map { !holds($0) } ?? true }
    }

    /// Where the window was, or on the main display if that place is gone.
    private static func reachable(_ f: CGRect, without id: CGDirectDisplayID?) -> CGRect {
        let screens = online().filter { $0 != id }.map(CGDisplayBounds)
        if screens.contains(where: { let s = $0.intersection(f); return !s.isNull && s.width > 80 && s.height > 40 }) { return f }
        let m = CGDisplayBounds(CGMainDisplayID())
        let size = CGSize(width: min(f.width, m.width), height: min(f.height, m.height - 40))
        return CGRect(origin: CGPoint(x: m.minX + (m.width - size.width) / 2, y: m.minY + 40), size: size)
    }

    /// The spot that covers the least of the other windows.
    static func place(_ s: CGSize, in area: CGRect, _ others: [CGRect]) -> CGPoint {
        let xs = [area.minX, area.maxX - s.width] + others.flatMap { [$0.maxX + 10, $0.minX - 10 - s.width] }
        let ys = [area.minY, area.maxY - s.height] + others.flatMap { [$0.maxY + 10, $0.minY - 10 - s.height] }
        var best = (area.origin, CGFloat.infinity)
        for y in ys where y >= area.minY && y + s.height <= area.maxY {
            for x in xs where x >= area.minX && x + s.width <= area.maxX {
                let r = CGRect(origin: CGPoint(x: x, y: y), size: s)
                let hit = others.reduce(CGFloat(0)) { let i = $1.intersection(r); return $0 + (i.isNull ? 0 : i.width * i.height) }
                if hit < best.1 { best = (r.origin, hit) }
            }
        }
        return best.0
    }

    // MARK: after a crash

    private func save() {
        let all = locked { Array(parked.values) }
        if all.isEmpty { try? FileManager.default.removeItem(at: journal) }
        else { try? JSONEncoder().encode(all).write(to: journal, options: .atomic) }
    }

    /// If MultiMouse stopped without returning its windows, macOS dropped them somewhere on the user's screen.
    func recover() {
        guard let all = try? JSONDecoder().decode([Parked].self, from: Data(contentsOf: journal)) else { return }
        DispatchQueue.global().async { [self] in
            while Self.macLocked { sleep(2) }
            gate.lock(); defer { gate.unlock() }
            save() // what is parked by now, without the old entries
            for p in all where locked({ parked[p.window] == nil }) {
                guard let w = Win.get(p.window), w.pid == p.pid, let e = AX.window(p.pid, p.window) else { continue }
                AX.setFrame(e, Self.reachable(p.frame, without: nil), p.pid)
            }
        }
    }
}
