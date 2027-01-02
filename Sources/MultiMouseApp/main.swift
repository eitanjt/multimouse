import AppKit
import Shared

final class Server {
    private let engine: Engine
    init(engine: Engine) { self.engine = engine }

    func start() throws {
        let path = Paths.socket
        guard path.utf8.count < 104 else { throw Failure("socket path is too long") }
        let probe = socket(AF_UNIX, SOCK_STREAM, 0)
        let taken = withSocketAddress(path) { connect(probe, $0, $1) } == 0
        close(probe)
        if taken { throw Failure("MultiMouse is already running") }
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        let old = umask(0o077)
        let bound = withSocketAddress(path) { bind(fd, $0, $1) }
        umask(old)
        guard bound == 0, listen(fd, 32) == 0 else { throw Failure("cannot open \(path): \(String(cString: strerror(errno)))") }
        Thread.detachNewThread { [engine] in
            while true {
                let c = accept(fd, nil, nil)
                if c < 0 { usleep(50000); continue }
                var uid: uid_t = 0, gid: gid_t = 0
                guard getpeereid(c, &uid, &gid) == 0, uid == getuid() else { close(c); continue }
                Thread.detachNewThread {
                    let s = LineSocket(fd: c)
                    while let line = s.readLine() {
                        let res: Response
                        if let r = try? JSONDecoder().decode(Request.self, from: line) { res = engine.handle(r) }
                        else { res = Response(ok: false, error: "bad request") }
                        guard let out = try? JSONEncoder().encode(res), s.writeLine(out) else { break }
                    }
                    close(c)
                }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var overlay: Overlay!, engine: Engine!, server: Server!, item: NSStatusItem!
    private var rows: [String: NSMenuItem] = [:], clock: Timer?
    private let viewer = Viewer()
    private var term: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ n: Notification) {
        try? FileManager.default.createDirectory(at: Paths.support, withIntermediateDirectories: true)
        overlay = Overlay()
        engine = Engine(overlay: overlay)
        server = Server(engine: engine)
        do { try server.start() } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1)
        }
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "cursorarrow.rays", accessibilityDescription: "MultiMouse")
        let menu = NSMenu(); menu.delegate = self; item.menu = menu
        engine.onChange = { [weak self] in
            guard let self else { return }
            let n = self.engine.all.count
            self.item.button?.title = n > 0 ? " \(n)" : ""
        }
        engine.desk.onChange = { [weak self] in
            guard let self else { return }
            self.overlay.hide(self.engine.desk.id)
            if Overlay.hidden == nil { self.viewer.close() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [engine] _ in
            DispatchQueue.global().asyncAfter(deadline: .now() + 1) { engine!.desk.displaysChanged() }
        }
        signal(SIGTERM, SIG_IGN) // the installer stops the app this way; the windows on the private screen still go back
        term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term!.setEventHandler { NSApp.terminate(nil) }
        term!.resume()
    }
    func applicationWillTerminate(_ n: Notification) { engine.closeDesk(quitting: true) }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems(); rows = [:]
        let ss = engine.all
        if ss.isEmpty { menu.addItem(withTitle: "No sessions", action: nil, keyEquivalent: "") }
        for s in ss {
            let i = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            i.attributedTitle = title(s)
            i.image = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { NSColor(hex: s.color)!.setFill(); NSBezierPath(ovalIn: $0).fill(); return true }
            let sub = NSMenu(), end = NSMenuItem(title: "End Session", action: #selector(endSession(_:)), keyEquivalent: "")
            end.target = self; end.representedObject = s.name
            sub.addItem(end); i.submenu = sub
            rows[s.name] = i
            menu.addItem(i)
        }
        menu.addItem(.separator())
        if !AXIsProcessTrusted() { add(menu, "Grant Accessibility…", #selector(openAX)) }
        if !CGPreflightScreenCaptureAccess() { add(menu, "Grant Screen Recording…", #selector(openSR)) }
        add(menu, engine.paused ? "Resume All Sessions" : "Pause All Sessions", #selector(togglePause))
        if ss.count > 1 { add(menu, "End All Sessions", #selector(endAll)) }
        menu.addItem(.separator())
        add(menu, Pip.wanted ? "Hide Picture in Picture" : "Show Picture in Picture", #selector(togglePip))
        if engine.desk.isOpen {
            add(menu, "Show Private Screen", #selector(showDesk))
            add(menu, "Close Private Screen", #selector(closeDesk))
        }
        add(menu, "Work on a Private Screen", #selector(toggleDesk))
        menu.items.last!.state = Desk.wanted ? .on : .off
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit MultiMouse", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }
    private func title(_ s: SessionInfo) -> NSAttributedString {
        let t = NSMutableAttributedString(string: s.name + (s.task.map { ": \($0)" } ?? ""), attributes: [.font: NSFont.menuFont(ofSize: 0)])
        let place = s.target == "screen" ? "Screen" : s.target.components(separatedBy: ", window").first!
        t.append(NSAttributedString(string: "\n\(place) · \(s.lastAction) · \(ago(s.secondsAgo))",
                                    attributes: [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]))
        return t
    }
    // Keep "3s ago" ticking while the menu is open.
    func menuWillOpen(_ menu: NSMenu) {
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            for s in self.engine.all { self.rows[s.name]?.attributedTitle = self.title(s) }
        }
        RunLoop.main.add(t, forMode: .common); clock = t
    }
    func menuDidClose(_ menu: NSMenu) { clock?.invalidate(); clock = nil }
    @objc private func endSession(_ i: NSMenuItem) { if let n = i.representedObject as? String { engine.kill(n) } }
    @objc private func endAll() { engine.all.forEach { engine.kill($0.name) } }
    private func add(_ m: NSMenu, _ t: String, _ s: Selector) { let i = NSMenuItem(title: t, action: s, keyEquivalent: ""); i.target = self; m.addItem(i) }
    @objc private func togglePause() { engine.paused.toggle() }
    @objc private func togglePip() { Pip.wanted.toggle() }
    @objc private func showDesk() { if let id = engine.desk.id { viewer.show(id) } }
    @objc private func closeDesk() { DispatchQueue.global().async { [engine] in engine!.closeDesk() } }
    @objc private func toggleDesk() { Desk.wanted.toggle() }
    @objc private func openAX() { Permissions.askAccessibility() }
    @objc private func openSR() { Permissions.askScreenRecording() }
}

if CommandLine.arguments.contains("--check-screen-recording") { exit(CGPreflightScreenCaptureAccess() ? 0 : 1) }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
