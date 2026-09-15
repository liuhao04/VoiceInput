import AppKit
import ApplicationServices

// axprobe <bundleId> [textToInsert]
// 只读探查焦点元素；给了第二个参数才执行一次 AXSelectedText 写入并复查。

let args = CommandLine.arguments
guard args.count >= 2 else { print("usage: axprobe <bundleId> [text]"); exit(2) }
let bundleId = args[1]
let insertText: String? = args.count >= 3 ? args[2] : nil

print("AXIsProcessTrusted = \(AXIsProcessTrusted())")

let app: NSRunningApplication
if let pid = pid_t(bundleId), let a = NSRunningApplication(processIdentifier: pid) {
    app = a
} else if let a = NSWorkspace.shared.runningApplications.first(where: { $0.bundleIdentifier == bundleId }) {
    app = a
} else {
    print("app not running: \(bundleId)"); exit(1)
}
print("pid = \(app.processIdentifier) bundle = \(app.bundleIdentifier ?? "?")")
app.activate(options: [.activateIgnoringOtherApps])
usleep(700_000)
print("frontmost = \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?")")

let appEl = AXUIElementCreateApplication(app.processIdentifier)
// Chromium/Electron 懒加载无障碍树：显式打开
AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)
AXUIElementSetAttributeValue(appEl, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
usleep(800_000)
var focused: CFTypeRef?
var r = AXUIElementCopyAttributeValue(appEl, kAXFocusedUIElementAttribute as CFString, &focused)
var tries = 0
while r != .success && tries < 10 {
    usleep(500_000); tries += 1
    r = AXUIElementCopyAttributeValue(appEl, kAXFocusedUIElementAttribute as CFString, &focused)
}
print("focus retries = \(tries)")
print("copy focused -> \(r.rawValue)")
if r != .success {
    var an: CFArray?
    if AXUIElementCopyAttributeNames(appEl, &an) == .success, let n = an as? [String] {
        print("app attrs = \(n.joined(separator: ","))")
    }
    var wins: CFTypeRef?
    if AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &wins) == .success,
       let ws = wins as? [AXUIElement] {
        print("windows = \(ws.count)")
        for w in ws {
            var t: CFTypeRef?
            AXUIElementCopyAttributeValue(w, kAXTitleAttribute as CFString, &t)
            print("  win: \(t as? String ?? "?")")
        }
    }
}
guard r == .success, let f = focused else { exit(1) }
let el = f as! AXUIElement

func str(_ attr: String) -> String? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success else { return nil }
    return v as? String
}
func range(_ attr: String) -> CFRange? {
    var v: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success, let vv = v,
          CFGetTypeID(vv) == AXValueGetTypeID() else { return nil }
    var out = CFRange(location: 0, length: 0)
    guard AXValueGetValue(vv as! AXValue, .cfRange, &out) else { return nil }
    return out
}
func settable(_ attr: String) -> String {
    var b: DarwinBoolean = false
    let e = AXUIElementIsAttributeSettable(el, attr as CFString, &b)
    return "err=\(e.rawValue) settable=\(b.boolValue)"
}
func dump(_ tag: String) {
    let v = str(kAXValueAttribute)
    let rg = range(kAXSelectedTextRangeAttribute)
    let sel = str(kAXSelectedTextAttribute)
    print("[\(tag)] AXValue: \(v == nil ? "<nil>" : "len=\(v!.utf16.count) \"\(v!.prefix(60))\"")")
    print("[\(tag)] AXSelectedTextRange: \(rg.map { "loc=\($0.location) len=\($0.length)" } ?? "<nil>")")
    print("[\(tag)] AXSelectedText: \(sel.map { "\"\($0.prefix(40))\"" } ?? "<nil>")")
}

print("role = \(str(kAXRoleAttribute) ?? "?"), subrole = \(str(kAXSubroleAttribute) ?? "?")")
var names: CFArray?
if AXUIElementCopyAttributeNames(el, &names) == .success, let n = names as? [String] {
    print("attrs(\(n.count)) = \(n.joined(separator: ","))")
}
print("settable AXSelectedText: \(settable(kAXSelectedTextAttribute))")
print("settable AXValue: \(settable(kAXValueAttribute))")
dump("before")

let mode = args.count >= 4 ? args[3] : "sel"
if let t = insertText {
    if mode == "sel" {
        let w = AXUIElementSetAttributeValue(el, kAXSelectedTextAttribute as CFString, t as CFTypeRef)
        print(">>> set AXSelectedText -> \(w.rawValue)")
    } else {
        let cur = str(kAXValueAttribute) ?? ""
        let newValue = cur + t
        let w = AXUIElementSetAttributeValue(el, kAXValueAttribute as CFString, newValue as CFTypeRef)
        print(">>> set AXValue(len=\(newValue.utf16.count)) -> \(w.rawValue)")
    }
    dump("after+0ms")
    usleep(50_000)
    dump("after+50ms")
    usleep(250_000)
    dump("after")
    usleep(1_000_000)
    dump("after+1s")
}
