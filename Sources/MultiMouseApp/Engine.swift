import AppKit
import ScreenCaptureKit
import Shared

/// One named pointer, tied either to a single window or to the whole screen.
final class Session {
    let name: String, color: String
    let window: Int?                 // nil: screen session
    let app: String
    let gate = NSLock()              // one action at a time
    // Everything below is guarded by Engine.lock.
    var pos: CGPoint                 // screen points, top-left origin
    var rel: CGPoint?                // position inside `window`, so the pointer rides along with it
    var held: (win: Win, button: CGMouseButton, number: Int64, count: Int)?
    var scale = 1.0                  // image pixels per point in the latest look; x y are given in those pixels
    var last = "started", lastTime = now()
    var task: String?                // what the pointer is for, shown next to it
    var ended = false
    var asleep = Sleep.no            // whether the app pauses while covered, as learned from scrolling
    var wokeAt = -10.0
    var note: String?                // something to tell the caller about the action that just ran
    var pageTries = 0                // attempts to make a covered browser list its page controls
    var live: Feed?
    var unsettled: Win?              // left active because one of its menus is open
    var above: [Win] = []            // what covered the window before the current gesture, front to back
    var web = false                  // shows web content, which stops drawing while fully covered
    var stale = false                // acted since the window last had a chance to draw
    init(name: String, color: String, window: Int?, app: String, pos: CGPoint) {
        self.name = name; self.color = color; self.window = window; self.app = app; self.pos = pos
    }
}

/// Some apps pause while macOS reports their window as fully hidden.
enum Sleep: Int {
    case no         // reacts while covered
    case wakes      // needs a short raise, then keeps up for a while (Chrome)
    case always     // only reacts while raised
}

final class Engine {
    static let palette = ["#FF3B6B", "#2F80FF", "#12B76A", "#FF8A00", "#9B51E0", "#00B8D9", "#F5C400", "#E040FB", "#7CB518", "#FF5C35"]
    static let idleLimit = 1800.0    // forgotten sessions end by themselves
    static let maxImageEdge = 1500.0 // larger images get resized by vision models, which would shift coordinates

    static let hiddenPage = "this browser hides its page controls while fully covered, so use x y from the look image"

    private let injector = Injector()
    private let overlay: Overlay
    let desk = Desk()
    private let lock = NSLock()
    private var sessions: [String: Session] = [:]
    private var killed: Set<String> = []
    private var colors: [String: String]
    private var pidGates: [pid_t: NSLock] = [:]
    private var pausedFlag = false
    private var feeds: [String: Feed] = [:], coveredAt: [String: Double] = [:] // main thread only
    private let colorFile = Paths.support.appendingPathComponent("colors.json")
    var onChange: () -> Void = {}

    init(overlay: Overlay) {
        self.overlay = overlay
        colors = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: colorFile))) ?? [:]
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.follow() }
        RunLoop.main.add(t, forMode: .common)
        desk.recover()
    }

    private func locked<T>(_ f: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try f() }
    var paused: Bool { get { locked { pausedFlag } } set { locked { pausedFlag = newValue } } }
    var all: [SessionInfo] { locked { sessions.values.sorted { $0.name < $1.name } }.map(info) }

    private func info(_ s: Session) -> SessionInfo {
        let w = s.window.flatMap(Win.get), away = w.map(desk.holds) ?? false
        let size = s.window == nil ? CGDisplayBounds(CGMainDisplayID()).size : w?.bounds.size ?? .zero
        return locked {
            var i = SessionInfo(name: s.name, color: s.color, target: s.window.map { "\(s.app), window \($0)" + (away ? ", private screen" : "") } ?? "screen",
                        width: size.width, height: size.height, lastAction: s.last, secondsAgo: now() - s.lastTime)
            i.task = s.task
            return i
        }
    }

    // MARK: requests

    func handle(_ r: Request) -> Response {
        do { return try run(r) } catch { return Response(ok: false, error: error.localizedDescription) }
    }

    private func run(_ r: Request) throws -> Response {
        var res = Response()
        switch r.cmd {
        case "windows":
            res.windows = windows(app: r.app).map(\.info); return res
        case "status":
            res.accessibility = AXIsProcessTrusted(); res.screenRecording = Permissions.screenRecording
            return res
        case "ask": // setup: show the system prompt and open the matching settings pane
            DispatchQueue.main.async { r.text == "accessibility" ? Permissions.askAccessibility() : Permissions.askScreenRecording() }
            return res
        case "restart":
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { Permissions.restart() }
            return res
        case "sessions": res.sessions = all; return res
        case "start": (res.session, res.note) = try start(r); return res
        case "end": try end(find(r.name)); return res
        default: break
        }
        let s = try find(r.name)
        if r.cmd == "task" {
            let t = Self.clean(r.task)
            locked { s.task = t }
            DispatchQueue.main.async { self.overlay.setTask(s.name, t); self.onChange() }
            return res
        }
        guard !paused else { throw Failure("paused by the user from the MultiMouse menu") }
        guard AXIsProcessTrusted() else {
            throw Failure("MultiMouse needs Accessibility permission: System Settings > Privacy & Security > Accessibility")
        }
        guard injector.available else { throw Failure("this macOS version does not support window-targeted events") }
        s.gate.lock(); defer { s.gate.unlock() }
        try alive(s)
        locked { s.last = Self.describe(r); s.lastTime = now() }
        defer { locked { s.lastTime = now() } }
        if r.cmd == "look" { return try look(s, r) }
        locked { s.note = nil }
        try act(s, r)
        res.note = locked { s.note }
        return res
    }

    /// One short line, whatever was sent.
    private static func clean(_ t: String?) -> String? {
        let words = (t ?? "").components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
        return words.isEmpty ? nil : words.count > 48 ? words.prefix(47) + "…" : words
    }

    private static func describe(_ r: Request) -> String {
        switch r.cmd {
        case "click": return r.button == "right" ? "right click" : (r.count ?? 1) > 1 ? "double click" : "click"
        case "key": return "key " + ((r.mods ?? []) + [r.text ?? ""]).joined(separator: "+")
        default: return r.cmd
        }
    }

    private func find(_ name: String?) throws -> Session {
        guard let name else { throw Failure("missing session name") }
        return try locked {
            if let s = sessions[name] { return s }
            if killed.contains(name) { throw Failure("the user ended session '\(name)'; ask them before starting it again") }
            throw Failure("no session '\(name)'; run: multimouse start \(name) --app <app> | --window <id>")
        }
    }
    private func alive(_ s: Session) throws { if locked({ s.ended }) { throw Failure("session '\(s.name)' was ended") } }

    private func windows(app: String?) -> [Win] {
        let front = Win.list(onscreenOnly: true)
        let rest = Win.list(onscreenOnly: false).filter { w in !front.contains { $0.id == w.id } }
        return (front + rest).filter {
            $0.isUsable && !$0.isMenu && $0.bounds.width > 40 && $0.bounds.height > 40 && ($0.onscreen || !$0.title.isEmpty)
                && (app == nil || $0.app.localizedCaseInsensitiveContains(app!))
        }
    }

    private func start(_ r: Request) throws -> (SessionInfo, String?) {
        let name = (r.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 32 else { throw Failure("a name of 1 to 32 characters is required") }
        if let c = r.color, NSColor(hex: c) == nil { throw Failure("color must look like #FF3B6B") }
        var win: Win?
        if let id = r.window {
            win = Win.get(id)
            guard let w = win, w.pid != getpid() else { throw Failure("no window \(id); see: multimouse windows") }
        } else if let app = r.app {
            win = windows(app: app).first
            if win == nil, r.fresh != true, !Desk.wanted, !browser(app) { throw Failure("no window of an app called '\(app)'; see: multimouse windows") }
        } else if r.screen != true { throw Failure("choose --app <app> or --window <id>") }
        else if Desk.wanted {
            throw Failure("agents only work on the private screen. If the user wants --screen, they can turn off Work on a Private Screen in the MultiMouse menu")
        }

        let old = locked { sessions[name] }
        if let old { end(old, keep: win?.id) }
        var note: String?, chosen: Int?
        defer { if let o = old?.window, o != chosen { returnWindow(o) } } // it was kept for a session that did not take it
        if win != nil || r.app != nil {
            (win, note) = try settleIn(name, win, r)
            chosen = win?.id
        }
        let box = win?.bounds ?? CGDisplayBounds(CGMainDisplayID())
        let s: Session = locked {
            killed.remove(name)
            let inUse = Set(sessions.values.map(\.color))
            let saved = colors[name].flatMap { inUse.contains($0) ? nil : $0 }
            let color = r.color ?? saved ?? Self.palette.first { !inUse.contains($0) && !colors.values.contains($0) }
                ?? Self.palette.first { !inUse.contains($0) } ?? Self.palette[sessions.count % Self.palette.count]
            colors[name] = color
            try? JSONEncoder().encode(colors).write(to: colorFile)
            let s = Session(name: name, color: color, window: win?.id, app: win?.app ?? "", pos: CGPoint(x: box.midX, y: box.midY))
            s.task = Self.clean(r.task)
            if win != nil { s.rel = CGPoint(x: box.width / 2, y: box.height / 2) }
            sessions[name] = s
            return s
        }
        DispatchQueue.main.async { self.overlay.add(name, color: NSColor(hex: s.color)!, task: s.task, at: s.pos); self.onChange() }
        if Desk.wanted, let w = win, !desk.holds(w) { moveOnceUnlocked(s, w, fresh: note == Self.lockedNew) }
        return (info(s), note)
    }

    private func browser(_ app: String) -> Bool { pid(app).map(AX.isBrowser) ?? false }
    private func pid(_ app: String) -> pid_t? {
        NSWorkspace.shared.runningApplications.first { $0.activationPolicy == .regular && $0.localizedName?.localizedCaseInsensitiveContains(app) == true }?.processIdentifier
    }

    private static let lockedNew = "the Mac is locked. This new window moves to the private screen once it is unlocked"

    /// Picks the window to work in and moves it to the private screen. Says what the caller should know.
    /// While the user wants a private screen nothing is done on theirs: what cannot move is refused.
    private func settleIn(_ name: String, _ win: Win?, _ r: Request) throws -> (Win, String?) {
        let away = Desk.wanted
        guard AXIsProcessTrusted() else { throw Failure("MultiMouse needs Accessibility permission: System Settings > Privacy & Security > Accessibility") }
        let running = win?.pid ?? r.app.flatMap(pid)
        // The user's own browser window is best left alone, so a session gets one of its own unless it asked for a certain window.
        let fresh = r.fresh == true || win == nil || r.window == nil && away && AX.isBrowser(win!.pid)
        if fresh {
            if away, r.fresh != true, let mine = desk.own(name), let app = r.app, mine.app.localizedCaseInsensitiveContains(app) { return (mine, nil) }
            guard let running else {
                guard away, let app = r.app else { throw Failure("no running app called '\(r.app ?? "")'; start it with: open -g -a <App>") }
                return try open(app, nil, name)
            }
            // Without a window, an app shows its usual one when it is opened again. In some, cmd+N would make a new note or message.
            if away, r.fresh != true, !AX.isBrowser(running) { return try open(r.app!, running, name) }
            if !away { return (try newWindow(running), nil) }
            if Desk.macLocked { return (try newWindow(running), Self.lockedNew) }
            try desk.prepare()
            try waitForPause()
            // Apps open windows on the user's screen. They see a picture of it until the window is gone from there.
            let w = try Still.over(desk.outside) { () -> Win in
                let user = NSWorkspace.shared.frontmostApplication?.processIdentifier, w = try newWindow(running)
                do { try desk.take(w, owner: name) } catch { AX.window(w.pid, w.id).map(AX.close); throw error }
                let limit = now() + 0.3
                while NSWorkspace.shared.frontmostApplication?.processIdentifier != user, now() < limit { usleep(10_000) }
                return w
            }
            return (Win.get(w.id) ?? w, Self.stays)
        }
        let win = win!
        guard away else { returnWindow(win.id); return (Win.get(win.id) ?? win, nil) }
        if desk.holds(win) { return (win, nil) }
        if Desk.macLocked { return (win, "the Mac is locked. The window moves to the private screen once it is unlocked") }
        if let front = NSWorkspace.shared.frontmostApplication?.processIdentifier, front == win.pid, AX.focusedWindow(front).flatMap(AX.id) == win.id,
           CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: CGEventType(rawValue: ~0)!) < 60 {
            throw Failure("the user is in this very window. For a window of your own, start with --new, or ask the user to switch to something else")
        }
        try desk.take(win, above: covers(win))
        return (Win.get(win.id) ?? win, nil)
    }
    private static let stays = "this is a new window on the private screen, and it stays there after `end`. Close it when it is no longer needed"

    /// A window that could not move because the Mac was locked goes to the private screen as soon as that is possible.
    private func moveOnceUnlocked(_ s: Session, _ w: Win, fresh: Bool) {
        DispatchQueue.global().async { [self] in
            while Desk.macLocked { if locked({ s.ended }) { return }; sleep(1) }
            s.gate.lock(); defer { s.gate.unlock() }
            guard !locked({ s.ended }), let w = Win.get(w.id) else { return }
            do { try desk.take(w, above: covers(w), owner: fresh ? s.name : nil) }
            catch { DispatchQueue.global().async { self.end(s) } } // not on the user's screen
        }
    }

    /// Starts an app, or has it show its window again, without bringing it to the front. What it opens goes to the private screen.
    private func open(_ app: String, _ running: pid_t?, _ name: String) throws -> (Win, String?) {
        let url = running.flatMap { NSRunningApplication(processIdentifier: $0)?.bundleURL } ?? Self.find(app)
        guard let url else { throw Failure("no app called '\(app)'") }
        let sleeping = Desk.macLocked
        if !sleeping { try desk.prepare() } // first, so that the window is on the user's screen for as short as possible
        try waitForPause()
        let known = Set(Win.list(onscreenOnly: false).map(\.id)), user = userPlace()
        let c = NSWorkspace.OpenConfiguration(), done = DispatchSemaphore(value: 0)
        c.activates = false; c.addsToRecentItems = false
        c.hides = !sleeping // its windows move while nobody can see them
        var pid: pid_t?, failed: Error?
        NSWorkspace.shared.openApplication(at: url, configuration: c) { a, e in pid = a?.processIdentifier; failed = e; done.signal() }
        guard done.wait(timeout: .now() + 30) == .success, let pid else { throw Failure(failed?.localizedDescription ?? "\(app) did not start") }
        let it = NSRunningApplication(processIdentifier: pid), limit = now() + 20
        defer { it?.unhide() }
        while now() < limit {
            // Hidden windows are not in the list of those on screen.
            if let w = (sleeping ? standard(pid) : AX.windows(pid).compactMap(Win.any)).first(where: { $0.bounds.width > 100 && $0.bounds.height > 100 }) {
                guardFocus(pid, user, for: 2)
                if sleeping { return (w, Self.lockedNew) }
                try desk.take(w, owner: name)
                usleep(300_000) // an app may open several when it starts
                for v in AX.windows(pid).compactMap(Win.any) where v.id != w.id && !known.contains(v.id) { try? desk.take(v, owner: name) }
                it?.unhide()
                adopt(pid, known.union(AX.windows(pid)), name, for: 2)
                let shown = now() + 2
                while Win.get(w.id)?.onscreen != true, now() < shown { usleep(20_000) }
                return (Win.get(w.id) ?? w, Self.stays)
            }
            usleep(10_000)
        }
        throw Failure("\(app) is open but shows no window")
    }
    private static func find(_ app: String) -> URL? {
        let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities", NSHomeDirectory() + "/Applications", "/System/Library/CoreServices"]
        let all = dirs.flatMap { d in ((try? FileManager.default.contentsOfDirectory(atPath: d)) ?? []).filter { $0.hasSuffix(".app") }.map { URL(fileURLWithPath: d + "/" + $0) } }
        func name(_ u: URL) -> String { u.deletingPathExtension().lastPathComponent }
        return all.first { name($0).localizedCaseInsensitiveCompare(app) == .orderedSame || FileManager.default.displayName(atPath: $0.path).localizedCaseInsensitiveCompare(app) == .orderedSame }
            ?? all.first { name($0).localizedCaseInsensitiveContains(app) }
    }

    /// The app's ordinary windows on screen.
    private func standard(_ pid: pid_t) -> [Win] {
        Win.list(onscreenOnly: true).filter { $0.pid == pid && $0.isUsable && !$0.isMenu && $0.layer == 0 && $0.bounds.width > 100 && $0.bounds.height > 100 }
    }

    /// For a while, moves windows that the app opens by itself, such as a pop-up of a page, to the private screen as well.
    private func adopt(_ pid: pid_t, _ known: Set<Int>, _ name: String, for seconds: Double) {
        DispatchQueue.global().async { [self] in
            let start = now()
            var known = known
            while now() - start < seconds {
                usleep(20_000)
                for w in standard(pid) where !known.contains(w.id) {
                    // In the app the user is in, a window may be one they opened.
                    if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                       [.keyDown, .leftMouseDown].contains(where: { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) < now() - start }) { return }
                    known.insert(w.id)
                    if !desk.holds(w) { try? desk.take(w, owner: name) }
                }
            }
        }
    }

    /// A new window may take the keyboard for an instant, so not in the middle of a word.
    private func waitForPause() throws {
        let limit = now() + 8
        while CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) < 1 {
            guard now() < limit else { throw Failure("the user is typing; try again in a moment") }
            usleep(100_000)
        }
    }

    private func userPlace() -> (app: pid_t?, window: AXUIElement?) {
        let p = NSWorkspace.shared.frontmostApplication?.processIdentifier
        return (p, p.flatMap(AX.focusedWindow))
    }
    /// Some apps come to the front when they open a window. For a moment, hand the keyboard back whenever that happens.
    private func guardFocus(_ pid: pid_t, _ place: (app: pid_t?, window: AXUIElement?), for seconds: Double = 1) {
        let turn = gate(pid)
        DispatchQueue.global().async { [self] in
            let start = now(), limit = start + seconds
            repeat {
                usleep(15_000)
                // Not while a session acts in this app: its keys would land in the user's window. It hands the keyboard back itself.
                guard turn.try() else { continue }
                defer { turn.unlock() }
                if locked({ sessions.values.contains { $0.unsettled?.pid == pid || $0.held?.win.pid == pid } }) { continue }
                // From here on it is the user who chooses, with a click or a shortcut such as cmd+tab.
                if [.leftMouseDown, .rightMouseDown, .flagsChanged].contains(where: { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) < now() - start }) { return }
                if let user = place.app, let window = place.window, let f = NSWorkspace.shared.frontmostApplication?.processIdentifier, f == pid,
                   f != user || AX.focusedWindow(user).flatMap(AX.id) != AX.id(window) {
                    AXUIElementPerformAction(window, kAXRaiseAction as CFString)
                    AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
                    if f != user { injector.bringBack(user, AX.id(window) ?? 0) }
                }
            } while now() < limit
        }
    }

    private func newWindow(_ pid: pid_t) throws -> Win {
        try waitForPause()
        let before = Set(standard(pid).map(\.id)), user = userPlace()
        guard AX.newWindow(pid) else { throw Failure("this app has no cmd+N command; start with --window <id> instead") }
        let limit = now() + 5
        while now() < limit {
            if let w = standard(pid).first(where: { !before.contains($0.id) }) { guardFocus(pid, user); return w }
            usleep(10_000)
        }
        throw Failure("the app did not open a new window")
    }

    /// Returns a window from the private screen when no session works in it any more.
    private func returnWindow(_ window: Int) {
        if !locked({ sessions.values.contains { $0.window == window } }) { desk.giveBack(window: window) }
    }

    /// Takes the private screen away. Sessions there end, as they may not go on on the user's screen.
    func closeDesk(quitting: Bool = false) {
        if !quitting {
            for s in locked({ Array(sessions.values) }) where s.window.flatMap(Win.get).map(desk.holds) == true {
                locked { _ = killed.insert(s.name) }
                end(s)
            }
        }
        desk.close(quitting: quitting)
    }

    /// Ends a session from the menu; the name is remembered so its owner is told why.
    func kill(_ name: String) {
        guard let s = locked({ () -> Session? in killed.insert(name); return sessions[name] }) else { return }
        DispatchQueue.global().async { self.end(s) }
    }
    /// `keep`: a window that is about to be used again, so it need not travel back and forth.
    private func end(_ s: Session, keep: Int? = nil) {
        locked { s.ended = true }        // stops a long action early
        s.gate.lock(); defer { s.gate.unlock() }
        settle(s)
        let held = locked { () -> (win: Win, button: CGMouseButton, number: Int64, count: Int)? in
            defer { s.held = nil }
            if sessions[s.name] === s { sessions[s.name] = nil }
            return s.held
        }
        if let (w, b, n, count) = held {
            let p = locked { s.pos }
            injector.mouse(.up, w, CGPoint(x: p.x - w.bounds.minX, y: p.y - w.bounds.minY), button: b, count: release(count), number: n)
        }
        if let w = s.window, w != keep { returnWindow(w) }
        DispatchQueue.main.async {
            if self.locked({ self.sessions[s.name] }) == nil { self.overlay.remove(s.name) }
            self.onChange()
        }
    }

    // MARK: seeing

    private func own(_ s: Session) throws -> Win? {
        guard let id = s.window else { return nil }
        guard let w = Win.get(id) else { throw Failure("window \(id) was closed; start a new session") }
        return w
    }
    private func menus(_ pid: pid_t) -> [Win] { Win.list(onscreenOnly: true).filter { $0.isMenu && $0.pid == pid } }

    private func scan(_ s: Session, text: Bool) throws -> [AX.Found] {
        if let w = try own(s) { return AX.scan(w, text: text) }
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let w = Win.list(onscreenOnly: true).first(where: { $0.pid == pid && $0.isUsable }) else { return [] }
        return AX.scan(w, text: text)
    }

    private func look(_ s: Session, _ r: Request) throws -> Response {
        var res = Response()
        usleep(150_000) // let the last action show
        let w = try own(s)
        if let w { try refresh(s, w) }
        let box = w?.bounds ?? CGDisplayBounds(CGMainDisplayID())
        if r.textOnly != true {
            guard let path = r.path else { throw Failure("look needs an output path") }
            guard CGPreflightScreenCaptureAccess() else {
                throw Failure("MultiMouse needs Screen Recording permission: System Settings > Privacy & Security > Screen Recording")
            }
            let scale = min(1, Self.maxImageEdge / max(box.width, box.height))
            let img: CGImage
            if let w { let m = menus(w.pid); img = try Capture.retrying { try await Capture.window(w, menus: m, scale: scale) } }
            else { img = try Capture.retrying { try await Capture.screen(scale: scale) } }
            try Capture.save(img, path)
            locked { s.scale = scale }
            res.path = path; res.width = img.width; res.height = img.height
        }
        let k = locked { s.scale }
        res.elements = try scan(s, text: r.textOnly == true).filter { box.contains(CGPoint(x: $0.frame.midX, y: $0.frame.midY)) }.map {
            Element(role: $0.role, label: String($0.label.prefix(100)), x: (($0.frame.midX - box.minX) * k).rounded(), y: (($0.frame.midY - box.minY) * k).rounded())
        }
        if let w, AX.hidesPage(w) {
            res.note = Self.hiddenPage
        }
        return res
    }

    /// Screen point of the control with this label.
    private func locate(_ s: Session, _ label: String) throws -> CGPoint {
        let q = label.lowercased()
        if let w = try own(s) { try refresh(s, w) }
        var hits: [AX.Found] = []
        // Web content builds its tree on first request, and pages take a moment to react, so look a few times.
        for attempt in 0..<4 where hits.isEmpty {
            if attempt > 0 { usleep(300_000); try alive(s) }
            let all = try scan(s, text: false)
            for test in [{ (l: String) in l == q }, { $0.hasPrefix(q) }, { $0.contains(q) }] where hits.isEmpty {
                hits = all.filter { test($0.label.lowercased()) }
            }
        }
        if hits.isEmpty, let w = try own(s), AX.hidesPage(w) { throw Failure("nothing labelled '\(label)'; " + Self.hiddenPage) }
        guard let hit = hits.first else { throw Failure("nothing labelled '\(label)'; run look to see what is there") }
        let box = try own(s)?.bounds ?? CGDisplayBounds(CGMainDisplayID()), k = locked { s.scale }
        guard hits.count == 1 else {
            throw Failure("'\(label)' matches \(hits.count) controls, use x y: " + hits.prefix(8).map {
                "\($0.role) \"\($0.label.prefix(40))\" \(Int(($0.frame.midX - box.minX) * k)) \(Int(($0.frame.midY - box.minY) * k))" }.joined(separator: "; "))
        }
        var f = hit.frame
        if !box.contains(CGPoint(x: f.midX, y: f.midY)) {
            AXUIElementPerformAction(hit.ref, "AXScrollToVisible" as CFString)
            usleep(300_000)
            var p = CGPoint.zero
            if let v = AX.get(hit.ref, kAXPositionAttribute), CFGetTypeID(v) == AXValueGetTypeID() { AXValueGetValue(v as! AXValue, .cgPoint, &p); f.origin = p }
            guard box.contains(CGPoint(x: f.midX, y: f.midY)) else { throw Failure("'\(label)' is scrolled out of view") }
        }
        return CGPoint(x: f.midX, y: f.midY)
    }

    // MARK: acting

    /// The window an action goes to. A window session only ever reaches its own window (or its app's open menus),
    /// so whatever is on top of it is irrelevant. A screen session gets the topmost window, like a real cursor.
    private func target(_ s: Session, _ g: CGPoint) throws -> Win {
        guard let w = try own(s) else {
            guard let t = Win.at(g) else { throw Failure("no window at that point") }
            return t
        }
        if let m = menus(w.pid).first(where: { $0.bounds.contains(g) }) { return m }
        guard w.bounds.contains(g) else {
            let k = locked { s.scale }
            throw Failure("that point is outside the window, which is \(Int(w.bounds.width * k))x\(Int(w.bounds.height * k))")
        }
        return w
    }

    /// Glides the pointer to a screen point, sending hover or drag events to `w` along the way.
    private func glide(_ s: Session, _ w: Win?, _ to: CGPoint, duration: Double?, flags: CGEventFlags = []) {
        let (from, held) = locked { (s.pos, s.held) }
        let dist = Double(hypot(to.x - from.x, to.y - from.y))
        let d = dist < 1 ? 0 : max(0, min(10, duration ?? min(0.35, 0.08 + dist / 4000)))
        let m = Motion(from: from, to: to, start: now(), duration: d, bow: held == nil ? 0.06 : 0)
        DispatchQueue.main.async { self.overlay.move(s.name, m) }
        var last = from
        func send(_ g: CGPoint) {
            defer { last = g }
            guard let w, held != nil || w.bounds.contains(g) else { return }
            injector.mouse(held == nil ? .move : .drag, w, CGPoint(x: g.x - w.bounds.minX, y: g.y - w.bounds.minY),
                           button: held?.button ?? .left, flags: flags, number: held?.number ?? 0,
                           delta: CGPoint(x: g.x - last.x, y: g.y - last.y))
        }
        while now() < m.end, !locked({ s.ended }) { usleep(12000); send(m.at(now())) }
        send(to)
        let own = s.window.flatMap(Win.get)
        locked { s.pos = to; s.rel = own.map { CGPoint(x: to.x - $0.bounds.minX, y: to.y - $0.bounds.minY) } }
    }

    /// Runs a gesture with `w` believing it has focus, then puts everything back.
    private func gate(_ pid: pid_t) -> NSLock { locked { if let g = pidGates[pid] { return g }; let g = NSLock(); pidGates[pid] = g; return g } }
    /// Pointers in the same app take turns, so their presses and keys never mix.
    /// `comesUp`: the gesture brings the window up, which a still picture then hides from the user.
    private func focused(_ s: Session, _ w: Win, comesUp: Bool = false, _ f: () throws -> Void) throws {
        let g = gate(w.pid)
        g.lock(); defer { g.unlock() }
        // An open menu blocks its whole app. If it is not ours, wait for it rather than lose the input.
        if s.window != nil, !w.isMenu, locked({ s.unsettled }) == nil {
            let limit = now() + 5
            while !menus(w.pid).isEmpty {
                guard now() < limit else { throw Failure("\(w.app) has a menu open that this session did not open") }
                g.unlock(); usleep(100_000); g.lock()
                try alive(s)
            }
        }
        if w.isMenu || !menus(w.pid).isEmpty { // refocusing would close the menu
            defer { usleep(150_000); settle(s) }
            return try f()
        }

        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let user = front.flatMap(AX.focusedWindow), userID = user.flatMap(AX.id)
        if s.window == nil {
            if front != w.pid || userID != w.id {
                if let ax = AX.window(w.pid, w.id) {
                    AXUIElementPerformAction(ax, kAXRaiseAction as CFString)
                    AXUIElementSetAttributeValue(ax, kAXMainAttribute as CFString, kCFBooleanTrue)
                }
                let app = NSRunningApplication(processIdentifier: w.pid)
                app?.activate()
                let limit = now() + 0.6
                while now() < limit, NSWorkspace.shared.frontmostApplication?.processIdentifier != w.pid { usleep(20000) }
            }
            return try f()
        }
        if front == w.pid && userID == w.id { return try f() }  // the user is in this very window
        func gesture() throws { try behind(s, w, front: front, user: user, f) }
        // Only from here on, so that the picture never stays up while waiting for a turn or a menu.
        if comesUp, !desk.holds(w) { try Still.over(w, gesture) } else { try gesture() }
    }

    /// The part of `focused` for a window the user is not in. `front` and `user` are the app and window they are in.
    private func behind(_ s: Session, _ w: Win, front: pid_t?, user: AXUIElement?, _ f: () throws -> Void) throws {
        locked { s.stale = true }
        let before = desk.holds(w) ? Win.list(onscreenOnly: true).filter { $0.isUsable && !$0.isMenu && !desk.holds($0) } : []
        let known = desk.holds(w) ? Set(Win.list(onscreenOnly: false).map(\.id)) : []
        defer {
            if !before.isEmpty { keepOrder(before, of: w.pid, front: front) }
            if !known.isEmpty {
                adopt(w.pid, known, s.name, for: 3)
                guardFocus(w.pid, (front, user), for: 3) // a page that opens a window brings its browser to the front
            }
        }
        if front != w.pid { injector.setActive(true, w) }
        // A click outside the window gives it key focus; otherwise the real click would be spent on that.
        // Well outside, because two of these near an edge or corner count as a double-click and resize the window.
        let n = injector.nextEventNumber(), off = CGPoint(x: -300, y: -300)
        let above = covers(w)
        injector.mouse(.down, w, off, number: n); injector.mouse(.up, w, off, number: n)
        usleep(30000)
        locked { s.unsettled = w; s.above = above }
        defer {
            usleep(30000)
            if !menus(w.pid).isEmpty { usleep(300_000) } // a menu ignores clicks right after it opens
            if front == w.pid, let user, menus(w.pid).isEmpty { // the user is in another window of this app: hand the keyboard back
                locked { s.unsettled = nil }
                if !desk.holds(w) { restore(above, over: w) }
                AXUIElementPerformAction(user, kAXRaiseAction as CFString)
                AXUIElementSetAttributeValue(user, kAXMainAttribute as CFString, kCFBooleanTrue)
            } else { settle(s) }
        }
        try f()
    }

    private enum Press { case click(Int), hold, drag }

    /// The click counts to send, one per press, so that the window stays where it is.
    /// macOS brings a window up when a press has a click count of exactly 1, and at no other count.
    /// Most apps take 0 as a plain click. A web page gets no `click` event from 0, but does from any count above it.
    private func counts(_ s: Session, _ w: Win, _ g: CGPoint, _ press: Press, _ flags: CGEventFlags) -> [Int] {
        var clicks = 1
        if case .click(let n) = press { clicks = n }
        let normal = Array(1...clicks)
        if s.window == nil || w.isMenu { return normal }
        if isPhone(w) { return normal } // not known to take other counts
        if let front = NSWorkspace.shared.frontmostApplication?.processIdentifier, front == w.pid,
           AX.focusedWindow(front).flatMap(AX.id) == w.id { return normal } // the user is in this very window
        if case .drag = press { return [0] }
        let many = 257 // not 2 or 3, which pages may give a meaning of their own
        var spot = AX.spot(w, g)
        if spot == .unknown, fullyCovered(w) { try? refresh(s, w); spot = AX.spot(w, g) }
        locked { s.web = spot != .native }
        if case .hold = press { return [spot == .control ? many : 0] } // elsewhere it may become a drag, and 257 selects whole lines
        switch spot {
        case .native: return [0] + normal.dropFirst()
        case .unknown: return normal // could be a text field, so do not risk selecting its text
        case .control, .page: return [many] + normal.dropFirst()
        // A high count selects the line, which typing would replace. The 0 puts the caret back where the click was.
        // With shift the first press would already extend the selection by whole lines, so only the 0 is sent.
        case .field: return clicks > 1 ? [many] + normal.dropFirst() : flags.contains(.maskShift) ? [0] : [many, 0]
        }
    }

    /// iPhone Mirroring. Its name differs per language.
    private func isPhone(_ w: Win) -> Bool { NSRunningApplication(processIdentifier: w.pid)?.bundleIdentifier == "com.apple.ScreenContinuity" }

    /// The click count for the release after a press with count `down`. A press on something that can be dragged, such as
    /// a table row or selected text, leaves the decision to the release, and that brings the window up at 1 and also at 0.
    private func release(_ down: Int) -> Int { down == 0 ? 257 : down }

    /// Undoes `focused` once no menu is open: the app goes back to inactive, and if its window came up,
    /// everything that covered it goes back on top.
    private func settle(_ s: Session) {
        guard let w = locked({ s.unsettled }), menus(w.pid).isEmpty else { return }
        let above = locked { s.unsettled = nil; return s.above }
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if front != w.pid { injector.setActive(false, w) }
        if desk.holds(w), front != w.pid { return } // nothing of the user's was in the way
        let user = front.flatMap(AX.focusedWindow), userID = user.flatMap(AX.id)
        restore(above, over: w)
        guard let user, let userID, userID != w.id else { return }
        let order = Win.list(onscreenOnly: true).map(\.id)
        if let a = order.firstIndex(of: w.id), let b = order.firstIndex(of: userID), a < b {
            AXUIElementPerformAction(user, kAXRaiseAction as CFString)
        }
    }

    /// The windows on top of any part of `w`, front to back.
    private func covers(_ w: Win) -> [Win] {
        let front = Win.list(onscreenOnly: true)
        guard let i = front.firstIndex(where: { $0.id == w.id }) else { return [] }
        return front[..<i].filter { $0.isUsable && !$0.isMenu && $0.bounds.intersects(w.bounds) }
    }

    /// Puts the windows of `above` that ended up behind `w` back on top of it, in their old order.
    private func restore(_ above: [Win], over w: Win) {
        let order = Win.list(onscreenOnly: true).map(\.id)
        guard let a = order.firstIndex(of: w.id) else { return }
        for v in above.reversed() where (order.firstIndex(of: v.id) ?? -1) > a {
            if let e = AX.window(v.pid, v.id) { AXUIElementPerformAction(e, kAXRaiseAction as CFString) }
        }
    }

    /// An app whose window closes on the private screen brings its next one up, and that may be the user's, on top of
    /// what they are doing. For a moment, puts everything that was above such a window back on top.
    private func keepOrder(_ before: [Win], of pid: pid_t, front: pid_t?) {
        let turn = gate(pid)
        DispatchQueue.global().async {
            let start = now()
            func user(_ e: CGEventType) -> Bool { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: e) < now() - start }
            repeat {
                // From here on it is the user who chooses.
                let f = NSWorkspace.shared.frontmostApplication?.processIdentifier
                if user(.leftMouseDown) || user(.flagsChanged) || f != front && f != pid { return }
                let order = Win.list(onscreenOnly: true).map(\.id)
                for (i, v) in before.enumerated() where v.pid == pid {
                    guard let at = order.firstIndex(of: v.id) else { continue }
                    guard let last = before[..<i].lastIndex(where: { u in u.bounds.intersects(v.bounds) && (order.firstIndex(of: u.id) ?? -1) > at }) else { continue }
                    guard turn.try() else { break } // raising a window in the middle of a session's typing could divert it
                    defer { turn.unlock() }
                    for u in before[...last].reversed() {
                        if let e = AX.window(u.pid, u.id) { AXUIElementPerformAction(e, kAXRaiseAction as CFString) }
                    }
                    break // the order is new, so look again
                }
                usleep(20_000)
            } while now() - start < 1
        }
    }

    // MARK: windows that pause while covered

    private func fullyCovered(_ w: Win) -> Bool {
        let front = Win.list(onscreenOnly: true)
        guard let i = front.firstIndex(where: { $0.id == w.id }) else { return false }
        let over = front[..<i].filter { $0.isUsable && $0.alpha >= 1 }.map(\.bounds)
        var ids = [CGDirectDisplayID](repeating: 0, count: 16), n: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &n)
        let displays = ids.prefix(Int(n)).map(CGDisplayBounds)
        for a in 0...20 {
            for b in 0...20 {
                let p = CGPoint(x: w.bounds.minX + 1 + (w.bounds.width - 2) * CGFloat(a) / 20, y: w.bounds.minY + 1 + (w.bounds.height - 2) * CGFloat(b) / 20)
                // A part beyond the edge of the screen is as hidden as a covered one.
                if displays.contains(where: { $0.contains(p) }), !over.contains(where: { $0.contains(p) }) { return false }
            }
        }
        return true
    }

    /// Brings a covered window up for an instant so its app starts drawing again, running `f` meanwhile.
    /// The user does not see it: a picture of the screen covers the spot until everything is back in place.
    private func raised(_ s: Session, _ w: Win, _ f: () -> Void = {}) throws {
        // Two of these in quick succession would be a double-click on the corner, which resizes the window.
        let wait = 1 - (now() - locked { s.wokeAt })
        if wait > 0 { usleep(UInt32(wait * 1e6)) }
        try focused(s, w, comesUp: true) {
            // The exact corner is outside the rounded window shape: it raises the window but touches nothing in it.
            let n = injector.nextEventNumber()
            injector.mouse(.down, w, .zero, number: n); usleep(10000); injector.mouse(.up, w, .zero, number: n)
            locked { s.wokeAt = now(); s.stale = false }
            usleep(60000)
            f()
        }
    }

    /// Chrome handles the click that woke it late, and would take it for the end of a press that follows too soon.
    private func waitAfterWake(_ s: Session) {
        let since = now() - locked { s.wokeAt }
        if since < 0.6 { usleep(UInt32((0.6 - since) * 1e6)) }
    }

    /// Waits for the live view's content to differ from `old`.
    private func changed(_ g: Feed, from old: Int?, within limit: Double) -> Bool {
        let end = now() + limit
        repeat { usleep(30000); if g.fingerprint != old { return true } } while now() < end
        return false
    }

    /// Scrolls a covered window and makes sure it happened, waking the app only if it does not react.
    private func scrollCovered(_ s: Session, _ w: Win, _ send: @escaping () -> Void) throws {
        // The live view starts when a window gets covered; give it a moment.
        let limit = now() + 1.5
        var live = locked { s.live }
        while live?.fingerprint == nil, now() < limit { usleep(50000); live = locked { s.live } }
        guard let g = live, let before = g.fingerprint else { send(); return try raised(s, w) }

        let known = locked { s.asleep }
        func learned(_ v: Sleep) { locked { s.asleep = v } }
        if known != .always {
            send()
            if changed(g, from: before, within: 0.35) { return }
            try raised(s, w)                // it may have queued the scroll
            if changed(g, from: before, within: 0.7) { learned(.wakes); return }
        }
        // Dropped rather than queued, or already at the end of the page.
        try raised(s, w) { send(); usleep(150_000) }
        if changed(g, from: before, within: 0.4) { learned(.always) }
    }

    /// Scrolls in one particular way and reports whether the window's picture changed.
    private func scroll(_ s: Session, _ w: Win, _ g: CGPoint, dx: Double, dy: Double, method: String, duration: Double?, wheel: @escaping () -> Void) throws {
        typealias Gray = (w: Int, h: Int, px: [UInt8])
        func picture() -> Gray? {
            guard CGPreflightScreenCaptureAccess(), let img = try? Capture.wait({ try await Capture.window(w, menus: [], scale: 1) }) else { return nil }
            let cw = Int(w.bounds.width), ch = Int(w.bounds.height)
            var px = [UInt8](repeating: 0, count: cw * ch)
            guard let c = CGContext(data: &px, width: cw, height: ch, bitsPerComponent: 8, bytesPerRow: cw, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return nil }
            c.draw(img, in: CGRect(x: 0, y: 0, width: cw, height: ch))
            return withExtendedLifetime(c) { (cw, ch, px) }
        }
        /// How far the content travelled, in points. The median ignores parts that change by themselves, such as videos.
        func travel(_ a: Gray, _ b: Gray) -> String {
            guard a.w == b.w, a.h == b.h else { return "window changed size" }
            let sideways = abs(dx) > abs(dy), py = Int(g.y - w.bounds.minY)
            let ys = sideways ? Array(stride(from: max(0, py - 14), to: min(a.h, py + 14), by: 2)) : Array(stride(from: a.h / 4, to: a.h * 17 / 20, by: 5))
            let xs = Array(stride(from: 12, to: a.w - 12, by: sideways ? 2 : 7))
            func median(_ d: Int) -> Int {
                var v: [Int] = []
                for y in ys { for x in xs {
                    let (x2, y2) = sideways ? (x + d, y) : (x, y + d)
                    if sideways ? (x2 < 12 || x2 >= a.w - 12) : (y2 < a.h / 4 || y2 >= a.h * 17 / 20) { continue }
                    v.append(abs(Int(a.px[y * a.w + x]) - Int(b.px[y2 * a.w + x2])))
                } }
                guard v.count > 150 else { return 255 }
                v.sort(); return v[v.count * 6 / 10]
            }
            let still = median(0)
            if still <= 4 { return "did not move" }
            let reach = (sideways ? a.w : a.h) / 2
            let best = (-reach...reach).map { ($0, median($0)) }.min { $0.1 < $1.1 }!
            return best.0 != 0 && best.1 * 2 < still ? "content moved \(best.0) points" : "picture changed, distance unclear"
        }
        let before = picture()
        switch method {
        case "wheel": wheel()
        case "focus": try focused(s, w) { usleep(80000); wheel(); usleep(100_000) }
        case "trackpad", "flick", "trackpad-focus", "flick-focus":
            let flick = method.hasPrefix("flick"), length = hypot(dx, dy)
            let time = min(10, max(0.05, duration ?? (flick ? 0.1 : length / 300)))
            let go = { self.injector.trackpad(w, CGPoint(x: g.x - w.bounds.minX, y: g.y - w.bounds.minY), dx: -dx, dy: -dy, duration: time, flick: flick, flags: []) }
            if method.hasSuffix("focus") { try focused(s, w) { usleep(80000); go(); usleep(100_000) } } else { go() }
        case "raise": try raised(s, w) { wheel(); usleep(150_000) }
        case "park":
            let here = CGPoint(x: g.x - w.bounds.minX, y: g.y - w.bounds.minY)
            let mine = NSWorkspace.shared.frontmostApplication?.processIdentifier == w.pid
            if !mine { injector.setActive(true, w) }
            injector.park(w, here)
            injector.trackpad(w, here, dx: -dx, dy: -dy, duration: min(10, max(0.05, duration ?? hypot(dx, dy) / 600)), flick: false, flags: [])
            usleep(100_000)
            if !mine { injector.setActive(false, w) }
        case "front":
            try inFront(w) { injector.trackpad(w, CGPoint(x: g.x - w.bounds.minX, y: g.y - w.bounds.minY), dx: -dx, dy: -dy,
                                               duration: min(10, max(0.05, duration ?? hypot(dx, dy) / 600)), flick: false, flags: []); usleep(80000) }
        case "front-drag":
            let from = CGPoint(x: g.x - w.bounds.minX + dx / 2, y: g.y - w.bounds.minY + dy / 2)
            try inFront(w) {
                let n = injector.nextEventNumber(), steps = 25, step = CGPoint(x: -dx / Double(steps), y: -dy / Double(steps))
                injector.mouse(.move, w, from); usleep(30000)
                injector.mouse(.down, w, from, number: n)
                var p = from
                for _ in 0..<steps { usleep(UInt32((duration ?? 0.3) / Double(steps) * 1e6)); p.x += step.x; p.y += step.y; injector.mouse(.drag, w, p, number: n, delta: step) }
                injector.mouse(.up, w, p, number: n); usleep(80000)
            }
        case "swipe":
            // A finger moves against the scroll direction. Stay inside the window.
            let box = w.bounds.insetBy(dx: 20, dy: 80)
            let a = CGPoint(x: min(max(g.x + dx / 2, box.minX), box.maxX), y: min(max(g.y + dy / 2, box.minY), box.maxY))
            let b = CGPoint(x: min(max(g.x - dx / 2, box.minX), box.maxX), y: min(max(g.y - dy / 2, box.minY), box.maxY))
            glide(s, w, a, duration: nil)
            try focused(s, w) {
                let n = injector.nextEventNumber()
                injector.mouse(.down, w, CGPoint(x: a.x - w.bounds.minX, y: a.y - w.bounds.minY), number: n)
                locked { s.held = (w, .left, n, 1) }
                glide(s, w, b, duration: duration ?? 0.25)
                injector.mouse(.up, w, CGPoint(x: b.x - w.bounds.minX, y: b.y - w.bounds.minY), number: n)
                locked { s.held = nil }
            }
        case "keys":
            let key = abs(dy) >= abs(dx) ? (dy > 0 ? "pagedown" : "pageup") : (dx > 0 ? "right" : "left")
            try focused(s, w) { injector.key(Keys.codes[key]!, text: nil, w, flags: .maskSecondaryFn) }
        default: throw Failure("method must be park, front, front-drag, trackpad, flick, trackpad-focus, flick-focus, wheel, focus, raise, swipe or keys")
        }
        usleep(500_000)
        let after = picture()
        var text = "could not check whether it moved"
        if let before, let after { text = travel(before, after) }
        locked { s.note = "\(method): \(text)" }
    }

    /// Really brings a window to the front for as long as `f` runs, then gives the user's window back. The cursor stays put.
    private func inFront(_ w: Win, _ f: () -> Void) throws {
        func front() -> pid_t? { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        func bring(_ pid: pid_t, _ win: AXUIElement?) -> Bool {
            if let win { AXUIElementPerformAction(win, kAXRaiseAction as CFString); AXUIElementSetAttributeValue(win, kAXMainAttribute as CFString, kCFBooleanTrue) }
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
            let limit = now() + 0.6
            while now() < limit { if front() == pid { return true }; usleep(10000) }
            return false
        }
        // Never take the keyboard away in the middle of a word.
        let limit = now() + 8
        while CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) < 1 {
            guard now() < limit else { throw Failure("the user is typing; try again later") }
            usleep(100_000)
        }
        let user = front(), window = user.flatMap(AX.focusedWindow)
        guard user != w.pid else { return f() }
        defer { if let user { _ = bring(user, window) } }
        guard bring(w.pid, AX.window(w.pid, w.id)) else { throw Failure("could not bring \(w.app) to the front") }
        usleep(120_000)
        f()
    }

    /// Makes sure what `look` sees is current.
    private func refresh(_ s: Session, _ w: Win) throws {
        guard fullyCovered(w) else { return locked { s.stale = false } }
        // Waking it takes a click, which would end a press or close an open menu.
        if locked({ s.held }) != nil || !menus(w.pid).isEmpty { return }
        AX.prepare(w.pid)
        var hidden = AX.hidesPage(w) && locked { s.pageTries < 3 }
        let wait = now() + 0.3 // a page that was never asked for its controls needs a moment, not a raise
        while hidden, now() < wait { usleep(100_000); hidden = AX.hidesPage(w) }
        if hidden {
            locked { s.pageTries += 1 }
            try raised(s, w)
            let limit = now() + 1
            while now() < limit { usleep(100_000); if !AX.hidesPage(w) { locked { s.pageTries = 0 }; return } }
        } else if locked({ s.stale && s.web }) || AX.isEngine(w.pid) && locked({ s.stale }) || locked({ s.asleep }) != .no && now() - locked({ s.wokeAt }) > 1.5 {
            try raised(s, w)
            usleep(150_000)
        }
    }

    private func act(_ s: Session, _ r: Request) throws {
        let flags = try Keys.flags(r.mods ?? [])
        let button: CGMouseButton
        switch r.button ?? "left" {
        case "left": button = .left
        case "right": button = .right
        case "middle": button = .center
        default: throw Failure("button must be left, right or middle")
        }
        if (r.x == nil) != (r.y == nil) { throw Failure("give both x and y") }
        for v in [r.x, r.y, r.x2, r.y2, r.dx, r.dy].compactMap({ $0 }) where !(abs(v) < 100_000) { throw Failure("number out of range") }

        let origin = try own(s)?.bounds.origin ?? .zero
        let (k, pos, held) = locked { (s.scale, s.pos, s.held) }
        func global(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: origin.x + x / k, y: origin.y + y / k) }
        func local(_ g: CGPoint, _ w: Win) -> CGPoint { CGPoint(x: g.x - w.bounds.minX, y: g.y - w.bounds.minY) }
        var g = pos
        if let x = r.x, let y = r.y { g = global(x, y) }
        else if let label = r.text, ["move", "click", "down"].contains(r.cmd) { g = try locate(s, label) }
        locked { s.stale = true } // after `locate`, which may have woken the window

        switch r.cmd {
        case "move":
            let w = try held?.win ?? (s.window == nil ? Win.at(g) : target(s, g))
            glide(s, w, g, duration: r.duration, flags: flags)
        case "click":
            let w = try target(s, g)
            glide(s, w, g, duration: r.duration, flags: flags)
            let clicks = max(1, min(3, r.count ?? 1))
            let counts = button == .left ? counts(s, w, g, .click(clicks), flags) : Array(1...clicks)
            waitAfterWake(s)
            try focused(s, w, comesUp: button == .left && counts[0] == 1) {
                for (k, i) in counts.enumerated() {
                    let n = injector.nextEventNumber()
                    injector.mouse(.down, w, local(g, w), button: button, count: i, flags: flags, number: n)
                    if k < clicks { DispatchQueue.main.async { self.overlay.press(s.name, at: g, right: button == .right, count: k + 1) } }
                    usleep(30000)
                    injector.mouse(.up, w, local(g, w), button: button, count: release(i), flags: flags, number: n)
                    usleep(30000)
                }
            }
        case "down", "drag":
            guard held == nil else { throw Failure("a button is already down") }
            if r.cmd == "drag", r.x2 == nil || r.y2 == nil { throw Failure("drag needs x1 y1 x2 y2") }
            let w = try target(s, g), n = injector.nextEventNumber()
            glide(s, w, g, duration: nil, flags: flags)
            let count = button == .left ? counts(s, w, g, r.cmd == "drag" ? .drag : .hold, flags)[0] : 1
            waitAfterWake(s)
            try focused(s, w, comesUp: button == .left && count == 1) {
                injector.mouse(.down, w, local(g, w), button: button, count: count, flags: flags, number: n)
                DispatchQueue.main.async { self.overlay.press(s.name, at: g, right: button == .right, count: 1) }
                locked { s.held = (w, button, n, count) }
                guard r.cmd == "drag" else { return }
                usleep(60000)
                let to = global(r.x2!, r.y2!)
                glide(s, w, to, duration: r.duration ?? 0.4, flags: flags)
                usleep(40000)
                injector.mouse(.up, w, local(to, w), button: button, count: release(count), flags: flags, number: n)
                locked { s.held = nil }
            }
        case "up":
            guard let h = held else { throw Failure("no button is down") }
            if r.x != nil { glide(s, h.win, g, duration: r.duration, flags: flags) }
            injector.mouse(.up, h.win, local(g, h.win), button: h.button, count: release(h.count), flags: flags, number: h.number)
            locked { s.held = nil }
        case "scroll":
            let w = try target(s, g)
            glide(s, w, g, duration: nil, flags: flags)
            let x = (r.dx ?? 0) / k, y = (r.dy ?? 0) / k
            let steps = max(1, min(60, Int(max(abs(x), abs(y)) / 20)))
            let pause = UInt32(min(10, max(0, r.duration ?? Double(steps) * 0.01)) / Double(steps) * 1e6) // --duration is the length of the gesture
            func send() {
                var (x, y) = (x, y)
                for i in 0..<steps {
                    let sx = (x / Double(steps - i)).rounded(), sy = (y / Double(steps - i)).rounded()
                    x -= sx; y -= sy
                    injector.scroll(w, local(g, w), dx: Int32(-sx), dy: Int32(-sy), phase: i == 0 ? .began : .changed, flags: flags)
                    usleep(pause)
                }
                injector.scroll(w, local(g, w), dx: 0, dy: 0, phase: .ended, flags: flags)
            }
            // iPhone Mirroring only scrolls where the phone's own pointer is.
            if let method = r.method ?? (isPhone(w) ? "park" : nil) { try scroll(s, w, g, dx: x, dy: y, method: method, duration: r.duration, wheel: send) }
            else if s.window != nil, !w.isMenu, held == nil, fullyCovered(w) { try scrollCovered(s, w, send) } else { send() }
        case "type", "key":
            // Keys go to the session's window; in a screen session, to whatever the user would be typing into.
            let w: Win
            if let o = try own(s) { w = o } else {
                guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
                      let f = AX.focusedWindow(pid).flatMap(AX.id).flatMap(Win.get) else { throw Failure("no focused window to type into; click one first") }
                w = f
            }
            if r.cmd == "key" {
                let name = (r.text ?? "").lowercased()
                guard let code = Keys.codes[name] else { throw Failure("unknown key '\(name)'") }
                try focused(s, w) { injector.key(code, text: nil, w, flags: flags) }
                return
            }
            try focused(s, w) {
                for ch in r.text ?? "" {
                    try alive(s)
                    switch ch {
                    case "\n", "\r", "\r\n": injector.key(36, text: "\r", w, flags: [])
                    case "\t": injector.key(48, text: "\t", w, flags: [])
                    default: injector.key(0, text: String(ch), w, flags: [])
                    }
                }
            }
        default: throw Failure("unknown command '\(r.cmd)'")
        }
    }

    // MARK: following windows (main thread)

    /// Moves each pointer with its window. While something covers the spot it works on, it is shown in a small window
    /// in the corner instead. It hides when the window is on another Space: macOS cannot stream those, and trying blocks other captures.
    private func follow() {
        let ss = locked { Array(sessions.values) }
        guard !ss.isEmpty || !feeds.isEmpty else { return }
        let front = Win.list(onscreenOnly: true)
        for s in ss {
            let (rel, pos, last) = locked { (s.rel, s.pos, s.lastTime) }
            if now() - last > Self.idleLimit { DispatchQueue.global().async { self.end(s) }; continue }
            guard let id = s.window, let rel else { continue }
            if locked({ s.unsettled }) != nil, now() - last > 0.5 { // the menu may have been dismissed some other way
                DispatchQueue.global().async { if s.gate.try() { self.settle(s); s.gate.unlock() } }
            }
            guard let i = front.firstIndex(where: { $0.id == id }) else { overlay.setVisible(s.name, false); dropFeed(s); continue }
            let w = front[i]
            let g = CGPoint(x: w.bounds.minX + rel.x, y: w.bounds.minY + rel.y)
            if s.gate.try() {
                if hypot(g.x - pos.x, g.y - pos.y) > 0.5 {
                    locked { s.pos = g }
                    // In the small window only the content moves, so there is nothing to catch up with.
                    overlay.move(s.name, Motion(from: pos, to: g, start: now(), duration: feeds[s.name] == nil ? 0.15 : 0, bow: 0))
                }
                s.gate.unlock()
            }
            // The delay hides the brief raise during a click.
            let away = desk.holds(w)
            if away || front[..<i].contains(where: { $0.isUsable && !$0.isMenu && $0.bounds.contains(g) }) { coveredAt[s.name] = now() }
            let hidden = now() - (coveredAt[s.name] ?? -10) < 1 && CGPreflightScreenCaptureAccess()
            guard hidden else { overlay.setVisible(s.name, true); dropFeed(s); continue }
            if let f = feeds[s.name], f.window != id || f.size != w.bounds.size || now() - (f.failedAt ?? .infinity) > 2 { f.stop(); feeds[s.name] = nil }
            if feeds[s.name] == nil {
                let name = s.name
                let f = Feed(w, scale: Pip.zoom * Pip.backing) { [weak self] in
                    guard let self, let image = self.feeds[name]?.image else { return }
                    self.overlay.setImage(name, image)
                }
                feeds[name] = f
                locked { s.live = f }
            }
            let f = feeds[s.name]!
            // The user may have hidden the small windows. The picture is still taken, as scrolling a covered window goes by it.
            let shown = Pip.wanted
            // On the private screen the pointer itself is drawn too, for the viewer.
            overlay.setVisible(s.name, away || (shown && f.failedAt != nil)) // no picture to show: better a pointer over the wrong window than none
            overlay.setPip(s.name, window: shown && f.failedAt == nil ? w.bounds : nil, image: f.image)
        }
        for name in feeds.keys where !ss.contains(where: { $0.name == name }) { feeds.removeValue(forKey: name)?.stop() }
    }

    private func dropFeed(_ s: Session) {
        feeds.removeValue(forKey: s.name)?.stop()
        locked { s.live = nil }
        overlay.setPip(s.name, window: nil, image: nil)
    }
}

enum Permissions {
    /// macOS answers this once per process, so ask a fresh copy of ourselves.
    static var screenRecording: Bool {
        if CGPreflightScreenCaptureAccess() { return true }
        guard let exe = Bundle.main.executableURL else { return false }
        let p = Process(); p.executableURL = exe; p.arguments = ["--check-screen-recording"]
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }
    static func askAccessibility() {
        AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        openPane("Privacy_Accessibility")
    }
    static func askScreenRecording() { CGRequestScreenCaptureAccess(); openPane("Privacy_ScreenCapture") }
    static func openPane(_ p: String) { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(p)")!) }
    static func restart() {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "sleep 2; exec /usr/bin/open -g \"$0\"", Bundle.main.bundlePath]
        try? p.run()
        NSApp.terminate(nil) // returns the windows on the private screen first
    }
}

extension NSColor {
    convenience init?(hex: String) {
        let h = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        self.init(srgbRed: CGFloat(v >> 16) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
    }
}
