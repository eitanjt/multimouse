import Foundation
import Shared

let help = """
multimouse: extra mouse pointers for apps and agents. The user's own cursor is never touched.

FIRST RUN
  multimouse setup                          opens the two permission panes and waits until both are on
  multimouse status                         which permissions are on

SESSION
  multimouse start <name> --app <app>       work in one window, in the background, on a private screen that the
                  | --window <id>           user does not see. It goes back to its place at the end. In a browser,
                                            --app opens a new window with the user's logins. An app that is
                                            not running is opened there too.
                  | --screen                work on the whole main display like a real cursor, and take the user's
                                            focus. Only if the user turned off "Work on a Private Screen".
                  [--new]                   open a new window of the app (as cmd+N does) and work in that
                  [--color #RRGGBB]         otherwise one is picked and remembered for the name
                  --for '<task>'            what you are doing, in a few words. Shown next to the pointer with the
                                            name, so the user knows whose it is and what it is for.
  multimouse task <name> '<task>'           change that text when you move on to something else
  multimouse end <name>
  multimouse sessions                       who is active, where, and the last action
  multimouse windows [<app>]                window ids

LOOK
  multimouse look <name> [-o file.png]      saves an image and lists the controls with their x y
  multimouse look <name> --text             no image; controls and visible text only (fastest)

ACT       x y are pixels of the latest look image. A label from look works in place of x y.
  multimouse click  <name> <x> <y> | <label>    also: double, right, move, down, up
  multimouse drag   <name> <x1> <y1> <x2> <y2>
  multimouse scroll <name> up|down|left|right <pixels> [--at <x>,<y>]
                    [--method park|front|front-drag|trackpad|flick|trackpad-focus|flick-focus|wheel|focus|raise|swipe|keys]   try one way and report if the picture changed.
                    [--duration <seconds>]   length of the gesture
                    An app may take a swipe as a tap. Without --method the best way is found by itself.
  multimouse type   <name> <text>               into the focused field
  multimouse key    <name> <key>                return, esc, cmd+s, shift+tab ...
  options: --button left|right|middle  --count 1-3  --mods cmd,shift  --duration <seconds>

MANY STEPS IN ONE CALL (fastest). Each argument is one step; stops at the first failure.
  multimouse do <name> 'click Search' 'type hello world' 'key return' 'wait 500' look

  multimouse pipe                           JSON requests on stdin, one per line, replies on stdout
"""

func warn(_ s: String) { FileHandle.standardError.write(Data("multimouse: \(s)\n".utf8)) }
func die(_ s: String, _ code: Int32 = 1) -> Never { warn(s); exit(code) }

func dial() -> Int32? {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    if withSocketAddress(Paths.socket, { connect(fd, $0, $1) }) == 0 { return fd }
    close(fd); return nil
}
func connectOrLaunch() -> LineSocket {
    if let fd = dial() { return LineSocket(fd: fd) }
    // The CLI lives in MultiMouse.app/Contents/Helpers.
    let exe = (Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])).resolvingSymlinksInPath()
    let bundle = exe.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    guard bundle.pathExtension == "app" else { die("MultiMouse is not running") }
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/open"); p.arguments = ["-g", bundle.path]
    try? p.run(); p.waitUntilExit()
    for _ in 0..<50 { usleep(100_000); if let fd = dial() { return LineSocket(fd: fd) } }
    die("could not start MultiMouse")
}

struct Usage: Error { let message: String; init(_ m: String) { message = m } }

enum Step { case send(Request), wait(Double) }

/// Turns `click`, ["70", "67"] into a request. `type` keeps its text untouched.
func parse(_ verb: String, _ args: [String], name: String) throws -> Step {
    func num(_ s: String) throws -> Double { guard let d = Double(s), d.isFinite else { throw Usage("'\(s)' is not a number") }; return d }
    var r = Request(cmd: verb); r.name = name
    if verb == "type" {
        guard !args.isEmpty else { throw Usage("usage: type <text>") }
        r.text = args.joined(separator: " "); return .send(r)
    }
    var pos: [String] = [], at: [Double]?
    var i = 0
    while i < args.count {
        let a = args[i]
        func value() throws -> String { i += 1; guard i < args.count else { throw Usage("\(a) needs a value") }; return args[i] }
        switch a {
        case "--button": r.button = try value()
        case "--count": r.count = Int(try num(value()))
        case "--mods": r.mods = try value().split(separator: ",").map(String.init)
        case "--method": r.method = try value()
        case "--duration": r.duration = try num(value())
        case "--color": r.color = try value()
        case "--for": r.task = try value()
        case "--app": r.app = try value()
        case "--window": r.window = Int(try num(value()))
        case "--screen": r.screen = true
        case "--new": r.fresh = true
        case "--text": r.textOnly = true
        case "-o": r.path = URL(fileURLWithPath: try value()).path
        case "--at":
            at = try value().split(separator: ",").map { try num(String($0)) }
            guard at!.count == 2 else { throw Usage("--at needs x,y") }
        default:
            if a.hasPrefix("--") { throw Usage("unknown option \(a)") }
            pos.append(a)
        }
        i += 1
    }
    func none() throws { if !pos.isEmpty { throw Usage("\(verb) does not take '\(pos[0])'") } }
    switch verb {
    case "start", "end": try none()
    case "task": r.task = pos.joined(separator: " ")
    case "look":
        try none()
        if r.textOnly != true, r.path == nil { r.path = NSTemporaryDirectory() + "multimouse-\(UUID().uuidString.prefix(8)).png" }
    case "wait":
        guard pos.count == 1 else { throw Usage("usage: wait <milliseconds>") }
        return .wait(try num(pos[0]))
    case "click", "double", "right", "move", "down", "up":
        if pos.count == 2, let x = Double(pos[0]), let y = Double(pos[1]) { r.x = x; r.y = y }
        else if !pos.isEmpty {
            if verb == "up" { throw Usage("usage: up [<x> <y>]") }
            r.text = pos.joined(separator: " ")
        } else if verb == "move" { throw Usage("usage: move <x> <y> | <label>") }
        if verb == "double" { r.cmd = "click"; r.count = 2 }
        if verb == "right" { r.cmd = "click"; r.button = "right" }
    case "drag":
        guard pos.count == 4 else { throw Usage("usage: drag <x1> <y1> <x2> <y2>") }
        let n = try pos.map(num); r.x = n[0]; r.y = n[1]; r.x2 = n[2]; r.y2 = n[3]
    case "scroll":
        guard pos.count == 2 else { throw Usage("usage: scroll up|down|left|right <pixels>") }
        let n = try num(pos[1])
        switch pos[0] {
        case "up": r.dy = -n
        case "down": r.dy = n
        case "left": r.dx = -n
        case "right": r.dx = n
        default: throw Usage("direction must be up, down, left or right")
        }
        if let at { r.x = at[0]; r.y = at[1] }
    case "key":
        guard pos.count == 1 else { throw Usage("usage: key <key>, e.g. cmd+s") }
        var parts = pos[0].split(separator: "+").map(String.init)
        r.text = parts.popLast(); r.mods = (r.mods ?? []) + parts
    default: throw Usage("unknown command '\(verb)'; see multimouse help")
    }
    return .send(r)
}

func ask(_ s: LineSocket, _ r: Request) -> Response {
    guard s.writeLine(try! JSONEncoder().encode(r)), let line = s.readLine(),
          let res = try? JSONDecoder().decode(Response.self, from: line) else { die("no reply from MultiMouse") }
    return res
}
func show(_ r: Response) {
    if let s = r.session {
        print("\(s.name) \(s.color) on \(s.target), \(Int(s.width))x\(Int(s.height))")
        if s.task == nil { print("note: tell the user what this pointer is for: multimouse task \(s.name) '<task>'") }
    }
    for s in r.sessions ?? [] { print("\(s.name)\(s.task.map { " (\($0))" } ?? "") \(s.color) on \(s.target): \(s.lastAction), \(ago(s.secondsAgo))") }
    for w in r.windows ?? [] { print("\(w.id)\t\(w.app)\t\(Int(w.width))x\(Int(w.height))\t\(w.visible ? "" : "(other Space or minimized) ")\(w.title)") }
    if let p = r.path { print("image \(p) \(r.width!)x\(r.height!)") }
    for e in r.elements ?? [] { print("\(e.role) \"\(e.label)\" \(Int(e.x)) \(Int(e.y))") }
    if let n = r.note { print("note: \(n)") }
}

var args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first, !["help", "-h", "--help"].contains(cmd) else { print(help); exit(0) }
args.removeFirst()

switch cmd {
case "pipe":
    let s = connectOrLaunch()
    while let line = readLine() {
        if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
        guard s.writeLine(Data(line.utf8)), let r = s.readLine() else { die("connection closed") }
        print(String(decoding: r, as: UTF8.self)); fflush(stdout)
    }
case "status":
    let r = ask(connectOrLaunch(), Request(cmd: "status"))
    print("accessibility: \(r.accessibility == true ? "on" : "off")\nscreen recording: \(r.screenRecording == true ? "on" : "off")")
    exit(r.accessibility == true && r.screenRecording == true ? 0 : 1)
case "setup":
    func status() -> Response { ask(connectOrLaunch(), Request(cmd: "status")) }
    for (key, title, why) in [("accessibility", "Accessibility", "to click and type"), ("screen", "Screen Recording", "to see the windows it works in")] {
        func on() -> Bool { let s = status(); return (key == "accessibility" ? s.accessibility : s.screenRecording) == true }
        if on() { print("\(title): on"); continue }
        print("\(title): turn on MultiMouse in the window that just opened (\(why))."); fflush(stdout)
        var r = Request(cmd: "ask"); r.text = key
        _ = ask(connectOrLaunch(), r)
        let limit = Date().addingTimeInterval(180)
        while !on() {
            if Date() > limit { die("\(title) is still off. Turn it on in System Settings > Privacy & Security, then run: multimouse setup") }
            sleep(1)
        }
        print("\(title): on")
    }
    _ = ask(connectOrLaunch(), Request(cmd: "restart")) // Screen Recording only takes effect in a new process
    sleep(2)
    _ = status()
    print("Ready.")
case "sessions", "windows":
    var r = Request(cmd: cmd); r.app = args.first
    let res = ask(connectOrLaunch(), r)
    guard res.ok else { die(res.error ?? "failed") }
    show(res)
default:
    guard let name = args.first, !name.hasPrefix("-") else { die("usage: multimouse \(cmd) <name> ...", 2) }
    args.removeFirst()
    var steps: [(String, Step)] = []
    do {
        if cmd == "do" {
            guard !args.isEmpty else { throw Usage("usage: multimouse do <name> '<step>' '<step>' ...") }
            // Check every step before doing any of them.
            for a in args {
                let p = a.split(separator: " ", maxSplits: 1).map(String.init)
                guard let verb = p.first else { continue }
                let rest = p.count > 1 ? p[1] : ""
                let words = verb == "type" ? (rest.isEmpty ? [] : [rest]) : rest.split(separator: " ").map(String.init)
                do { steps.append((a, try parse(verb, words, name: name))) } catch let e as Usage { throw Usage("step '\(a)': \(e.message)") }
            }
        } else { steps = [("", try parse(cmd, args, name: name))] }
    } catch let e as Usage { die(e.message, 2) } catch { die("\(error)", 2) }
    let s = connectOrLaunch()
    for (i, (text, step)) in steps.enumerated() {
        switch step {
        case .wait(let ms): usleep(UInt32(max(0, min(60_000, ms)) * 1000))
        case .send(let r):
            let res = ask(s, r)
            guard res.ok else { die((cmd == "do" ? "step \(i + 1) '\(text)' failed: " : "") + (res.error ?? "failed")) }
            show(res); fflush(stdout)
        }
    }
}
