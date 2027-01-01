import Foundation

/// One JSON object per line, in both directions.
public struct Request: Codable {
    public var cmd: String
    public var name: String?
    public var window: Int?        // start
    public var app: String?        // start, windows
    public var screen: Bool?       // start
    public var fresh: Bool?        // start: open a new window of the app
    public var color: String?      // start
    public var task: String?       // start, task: what the pointer is doing, shown next to it
    public var x: Double?
    public var y: Double?
    public var x2: Double?
    public var y2: Double?
    public var dx: Double?
    public var dy: Double?
    public var button: String?
    public var count: Int?
    public var mods: [String]?
    public var text: String?       // text to type, key name, or the label to click
    public var duration: Double?
    public var method: String?     // scroll: one of the ways in Engine.scroll
    public var path: String?       // look: where to save the image
    public var textOnly: Bool?     // look: no image
    public init(cmd: String) { self.cmd = cmd }
}

public struct SessionInfo: Codable {
    public var name: String
    public var color: String
    public var target: String      // "screen" or "Safari, window 123"
    public var width: Double
    public var height: Double
    public var lastAction: String
    public var secondsAgo: Double
    public var task: String?
    public init(name: String, color: String, target: String, width: Double, height: Double, lastAction: String, secondsAgo: Double) {
        self.name = name; self.color = color; self.target = target; self.width = width; self.height = height
        self.lastAction = lastAction; self.secondsAgo = secondsAgo
    }
}

public struct WindowInfo: Codable {
    public var id: Int
    public var app: String
    public var title: String
    public var width: Double
    public var height: Double
    public var visible: Bool
    public init(id: Int, app: String, title: String, width: Double, height: Double, visible: Bool) {
        self.id = id; self.app = app; self.title = title; self.width = width; self.height = height; self.visible = visible
    }
}

public struct Element: Codable {
    public var role: String
    public var label: String
    public var x: Double
    public var y: Double
    public init(role: String, label: String, x: Double, y: Double) { self.role = role; self.label = label; self.x = x; self.y = y }
}

public struct Response: Codable {
    public var ok: Bool
    public var error: String?
    public var note: String?
    public var accessibility: Bool?      // status
    public var screenRecording: Bool?    // status
    public var session: SessionInfo?
    public var sessions: [SessionInfo]?
    public var windows: [WindowInfo]?
    public var elements: [Element]?
    public var path: String?
    public var width: Int?
    public var height: Int?
    public init(ok: Bool = true, error: String? = nil) { self.ok = ok; self.error = error }
}

/// "3s ago", "2m ago"
public func ago(_ s: Double) -> String {
    s < 2 ? "now" : s < 60 ? "\(Int(s))s ago" : s < 3600 ? "\(Int(s / 60))m ago" : "\(Int(s / 3600))h ago"
}

public enum Paths {
    public static var support: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/MultiMouse")
    }
    public static var socket: String {
        ProcessInfo.processInfo.environment["MULTIMOUSE_SOCKET"] ?? support.appendingPathComponent("mm.sock").path
    }
}

public func withSocketAddress<T>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T {
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &addr.sun_path) { raw in
        for (i, b) in path.utf8.prefix(raw.count - 1).enumerated() { raw[i] = b }
    }
    return withUnsafePointer(to: &addr) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
}

/// Buffered line reader/writer over a file descriptor.
public final class LineSocket {
    public let fd: Int32
    private var buffer = Data()
    public init(fd: Int32) {
        self.fd = fd
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }
    public func readLine() -> Data? {
        while true {
            if let i = buffer.firstIndex(of: 10) {
                let line = Data(buffer[buffer.startIndex..<i])
                buffer = Data(buffer[(i + 1)...])
                return line
            }
            if buffer.count > 4_000_000 { return nil }
            var chunk = [UInt8](repeating: 0, count: 65536)
            let n = read(fd, &chunk, chunk.count)
            if n <= 0 { return nil }
            buffer.append(contentsOf: chunk[0..<n])
        }
    }
    @discardableResult public func writeLine(_ data: Data) -> Bool {
        var out = data; out.append(10)
        return out.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = write(fd, raw.baseAddress! + sent, raw.count - sent)
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }
}
