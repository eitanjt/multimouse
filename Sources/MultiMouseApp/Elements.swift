import AppKit
import Shared

/// Reads a window's controls through Accessibility. Works for covered windows too.
enum AX {
    private static let windowID = symbol("_AXUIElementGetWindow", (@convention(c) (AXUIElement, UnsafeMutablePointer<UInt32>) -> Int32).self)

    static func get(_ e: AXUIElement, _ a: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success ? v : nil
    }
    static func app(_ pid: pid_t) -> AXUIElement {
        let a = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(a, 0.5)
        return a
    }
    static func id(_ w: AXUIElement) -> Int? { var n: UInt32 = 0; return windowID?(w, &n) == 0 ? Int(n) : nil }
    static func window(_ pid: pid_t, _ wid: Int) -> AXUIElement? {
        (get(app(pid), kAXWindowsAttribute) as? [AXUIElement])?.first { id($0) == wid }
    }
    static func windows(_ pid: pid_t) -> [Int] { (get(app(pid), kAXWindowsAttribute) as? [AXUIElement] ?? []).compactMap(id) }
    /// Position, size, and position again: an app may first fit the new size to the display the window is leaving.
    static func setFrame(_ w: AXUIElement, _ f: CGRect, _ pid: pid_t) {
        var p = f.origin, s = f.size
        // While this is on, Chrome slides its windows across the screen instead of just putting them there.
        let app = app(pid), slides = get(app, "AXEnhancedUserInterface") as? Bool == true
        if slides { AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse) }
        defer { if slides { AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) } }
        guard let at = AXValueCreate(.cgPoint, &p), let size = AXValueCreate(.cgSize, &s) else { return }
        AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, at)
        AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, size)
        AXUIElementSetAttributeValue(w, kAXPositionAttribute as CFString, at)
    }
    static func close(_ w: AXUIElement) {
        guard let b = get(w, kAXCloseButtonAttribute), CFGetTypeID(b) == AXUIElementGetTypeID() else { return }
        AXUIElementPerformAction(b as! AXUIElement, kAXPressAction as CFString)
    }
    /// Chooses "New Window" from the app's menus, found by its cmd+N so that the language does not matter.
    static func newWindow(_ pid: pid_t) -> Bool {
        guard let v = get(app(pid), kAXMenuBarAttribute), CFGetTypeID(v) == AXUIElementGetTypeID() else { return false }
        for top in get(v as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
            for menu in get(top, kAXChildrenAttribute) as? [AXUIElement] ?? [] {
                for item in get(menu, kAXChildrenAttribute) as? [AXUIElement] ?? []
                where get(item, kAXMenuItemCmdCharAttribute) as? String == "N" && get(item, kAXMenuItemCmdModifiersAttribute) as? Int == 0 {
                    return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
                }
            }
        }
        return false
    }
    static func focusedWindow(_ pid: pid_t) -> AXUIElement? {
        guard let v = get(app(pid), kAXFocusedWindowAttribute), CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    struct Found { let role: String, label: String, frame: CGRect, ref: AXUIElement }

    private static let chromium = ["com.google.Chrome", "org.chromium.", "com.microsoft.edgemac", "com.brave.Browser", "company.thebrowser.", "com.vivaldi.", "com.operasoftware."]
    private static let roles: [String: String] = [
        "AXButton": "button", "AXLink": "link", "AXTextField": "field", "AXTextArea": "field", "AXSearchField": "field",
        "AXComboBox": "field", "AXCheckBox": "checkbox", "AXRadioButton": "radio", "AXPopUpButton": "popup", "AXMenuButton": "popup",
        "AXMenuItem": "menuitem", "AXTab": "tab", "AXSlider": "slider", "AXDisclosureTriangle": "toggle", "AXSwitch": "toggle",
        "AXStaticText": "text", "AXHeading": "text",
    ]
    private static let attrs = [kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXPlaceholderValueAttribute,
                                kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute, kAXHelpAttribute] as CFArray

    /// Electron apps and Chromium browsers list their controls only when asked, each under its own name.
    static func prepare(_ pid: pid_t) {
        let app = app(pid)
        AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if isChromium(pid), get(app, "AXEnhancedUserInterface") as? Bool != true, askedLock.withLock({ askedPids.insert(pid).inserted }) {
            AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            usleep(300_000)
        }
    }
    private static let askedLock = NSLock()
    private static var askedPids: Set<pid_t> = []

    static func scan(_ win: Win, text: Bool) -> [Found] {
        prepare(win.pid)
        let app = app(win.pid)
        guard let root = window(win.pid, win.id) else { return [] }
        var out: [Found] = []
        let deadline = now() + 2.5
        var stack: [(AXUIElement, Int)] = [(root, 0)]
        if let f = get(app, kAXFocusedUIElementAttribute), CFGetTypeID(f) == AXUIElementGetTypeID(),
           get(f as! AXUIElement, kAXRoleAttribute) as? String == "AXMenu" { stack.append((f as! AXUIElement, 0)) }
        while let (e, depth) = stack.popLast(), out.count < 600, now() < deadline {
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(e, attrs, [], &raw) == .success, let v = raw as? [AnyObject], v.count == 9 else { continue }
            let kids = v[7] as? [AXUIElement] ?? []
            if let role = roles[v[0] as? String ?? ""], text || role != "text" {
                var p = CGPoint.zero, s = CGSize.zero
                if CFGetTypeID(v[5]) == AXValueGetTypeID() { AXValueGetValue(v[5] as! AXValue, .cgPoint, &p) }
                if CFGetTypeID(v[6]) == AXValueGetTypeID() { AXValueGetValue(v[6] as! AXValue, .cgSize, &s) }
                var label = [v[1], v[2], v[4], v[3], v[8]].compactMap { $0 as? String }.first { !$0.isEmpty } ?? ""
                if label.isEmpty { label = innerText(kids, 3) }
                label = label.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if s.width > 1, s.height > 1, role == "field" || !label.isEmpty {
                    out.append(Found(role: role, label: label, frame: CGRect(origin: p, size: s), ref: e))
                }
            }
            if depth < 60 { for k in kids.reversed() { stack.append((k, depth + 1)) } }
        }
        return out
    }
    private static func isChromium(_ pid: pid_t) -> Bool {
        NSRunningApplication(processIdentifier: pid)?.bundleIdentifier.map { id in chromium.contains(where: id.hasPrefix) } ?? false
    }
    /// Browsers, where cmd+N always gives an empty window and the user's own is best left alone.
    static func isBrowser(_ pid: pid_t) -> Bool {
        isChromium(pid) || ["com.apple.Safari", "org.mozilla.firefox"].contains(NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? "")
    }
    /// A Chromium browser, or an app built on Chromium.
    static func isEngine(_ pid: pid_t) -> Bool {
        let frameworks = NSRunningApplication(processIdentifier: pid)?.bundleURL?.appendingPathComponent("Contents/Frameworks").path ?? ""
        return isChromium(pid) || ["Electron Framework", "Chromium Embedded Framework"].contains {
            FileManager.default.fileExists(atPath: "\(frameworks)/\($0).framework")
        }
    }

    enum Spot { case native, field, control, page, unknown }
    private static let fields: Set<String> = [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole]
    private static let controls: Set<String> = [kAXButtonRole, "AXLink", kAXCheckBoxRole, kAXRadioButtonRole, kAXPopUpButtonRole, kAXMenuButtonRole]

    /// What is under a point of a window. Browser engines treat clicks differently from other Mac apps.
    /// `unknown` when that is not certain: taking a text field for something else can cost the user its text.
    static func spot(_ win: Win, _ p: CGPoint) -> Spot {
        prepare(win.pid)
        var at: AXUIElement?, page: AXUIElement?, field = false, control = false
        let limit = now() + 0.3 // an app that was never asked before may answer the first time with an error
        while AXUIElementCopyElementAtPosition(app(win.pid), Float(p.x), Float(p.y), &at) != .success, now() < limit { usleep(20000) }
        for _ in 0..<80 {
            guard let e = at, let role = get(e, kAXRoleAttribute) as? String, role != kAXWindowRole else { break }
            if role == "AXWebArea" { page = e } // the outermost one, not a frame inside it
            if fields.contains(role) || get(e, "AXEditableAncestor") != nil { field = true }
            guard let up = get(e, kAXParentAttribute), CFGetTypeID(up) == AXUIElementGetTypeID() else { break }
            at = (up as! AXUIElement)
        }
        guard let page else { return isEngine(win.pid) ? .unknown : .native }
        if field { return .field }

        // A covered Chromium answers with whatever was asked about before, so look through the page itself as well.
        let names = [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXChildrenAttribute] as CFArray
        let deadline = now() + 0.4
        var stack = [page], seen = 0
        while let e = stack.popLast() {
            guard now() < deadline else { return .unknown }
            var raw: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(e, names, [], &raw) == .success, let v = raw as? [AnyObject], v.count == 4 else { continue }
            seen += 1
            stack += v[3] as? [AXUIElement] ?? []
            guard let role = v[0] as? String, fields.contains(role) || controls.contains(role),
                  CFGetTypeID(v[1]) == AXValueGetTypeID(), CFGetTypeID(v[2]) == AXValueGetTypeID() else { continue }
            var o = CGPoint.zero, size = CGSize.zero
            AXValueGetValue(v[1] as! AXValue, .cgPoint, &o); AXValueGetValue(v[2] as! AXValue, .cgSize, &size)
            guard CGRect(origin: o, size: size).contains(p) else { continue }
            if fields.contains(role) { return .field }
            control = true
        }
        return control ? .control : seen > 1 ? .page : .unknown
    }

    /// Chromium suspends pages it thinks nobody can see, and then exposes no web area.
    static func hidesPage(_ win: Win) -> Bool {
        guard isChromium(win.pid), let root = window(win.pid, win.id) else { return false }
        var stack = [root], n = 0
        while let e = stack.popLast(), n < 300 {
            n += 1
            if get(e, kAXRoleAttribute) as? String == "AXWebArea" { return false }
            stack += get(e, kAXChildrenAttribute) as? [AXUIElement] ?? []
        }
        return true
    }
    private static func innerText(_ kids: [AXUIElement], _ depth: Int) -> String {
        for k in kids.prefix(6) {
            for a in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] { if let s = get(k, a) as? String, !s.isEmpty { return s } }
            if depth > 0, let more = get(k, kAXChildrenAttribute) as? [AXUIElement] { let s = innerText(more, depth - 1); if !s.isEmpty { return s } }
        }
        return ""
    }
}
