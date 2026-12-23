// UI end-to-end check for the caption overlay.
//
//   [LC_BINARY=path/to/LiveCaption] swift scripts/ui-e2e.swift [--dump] [--shots DIR]
//
// Launches the app with --ui-fixture (fake engine, own defaults, temp
// meetings), then drives the overlay with REAL mouse and key events posted
// through CGEvent, the same path a user's hand takes: window-server hit
// testing, non-activating first click, SwiftUI gestures. State is read back
// through the Accessibility API. Each step checks the outcome and how long it
// took to show up. Needs Accessibility permission for the terminal. Takes
// over the mouse for about a minute. Every exit goes through `finish`, which
// quits the app and restores the clipboard and the pointer (a top-level
// `defer` would not run: `exit()` skips it).
import AppKit
import ApplicationServices
import Foundation

setvbuf(stdout, nil, _IONBF, 0)

// MARK: - Launch

let args = CommandLine.arguments.dropFirst()
let binary = ProcessInfo.processInfo.environment["LC_BINARY"] ?? ".build/debug/LiveCaption"
let dumpOnly = args.contains("--dump")
let shotsDir: String? = {
    guard let i = Array(args).firstIndex(of: "--shots"), i + 1 < args.count else { return nil }
    return Array(args)[i + 1]
}()
let latencyBudgetMs = 250.0

guard AXIsProcessTrusted() else {
    print("FAIL: this terminal needs Accessibility permission (System Settings > Privacy & Security)")
    exit(2) // app not launched yet
}

let proc = Process()
proc.executableURL = URL(fileURLWithPath: binary)
proc.arguments = ["--ui-fixture"]
let pipe = Pipe()
proc.standardOutput = pipe
proc.standardError = FileHandle.nullDevice
var appLog: [String] = []
let logLock = NSLock()
pipe.fileHandleForReading.readabilityHandler = { handle in
    let text = String(decoding: handle.availableData, as: UTF8.self)
    logLock.lock()
    appLog.append(contentsOf: text.split(separator: "\n").map(String.init))
    logLock.unlock()
}
try proc.run()
let pid = proc.processIdentifier

var savedClipboard: String?? = .none   // outer nil: not saved yet
var savedMouse: CGPoint?
func finish(_ code: Int32) -> Never {
    if proc.isRunning { proc.terminate() }
    if case let .some(text) = savedClipboard {
        NSPasteboard.general.clearContents()
        if let text { NSPasteboard.general.setString(text, forType: .string) }
    }
    if let savedMouse {
        CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: savedMouse, mouseButton: .left)?
            .post(tap: .cghidEventTap)
    }
    exit(code)
}
signal(SIGINT) { _ in finish(130) }

func logLines() -> [String] { logLock.lock(); defer { logLock.unlock() }; return appLog }
func clearHitches() { logLock.lock(); appLog.removeAll { $0.hasPrefix("HITCH") }; logLock.unlock() }

// MARK: - AX helpers

let app = AXUIElementCreateApplication(pid)

func attr<T>(_ el: AXUIElement, _ name: String) -> T? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success else { return nil }
    return value as? T
}

func children(_ el: AXUIElement) -> [AXUIElement] { attr(el, kAXChildrenAttribute) ?? [] }
func role(_ el: AXUIElement) -> String { attr(el, kAXRoleAttribute) ?? "" }
func label(_ el: AXUIElement) -> String { attr(el, kAXDescriptionAttribute) ?? attr(el, kAXTitleAttribute) ?? "" }
func value(_ el: AXUIElement) -> String {
    if let s: String = attr(el, kAXValueAttribute) { return s }
    if let n: NSNumber = attr(el, kAXValueAttribute) { return n.stringValue }
    return ""
}

func frame(_ el: AXUIElement) -> CGRect? {
    guard let p: AXValue = attr(el, kAXPositionAttribute), let s: AXValue = attr(el, kAXSizeAttribute) else { return nil }
    var point = CGPoint.zero, size = CGSize.zero
    AXValueGetValue(p, .cgPoint, &point)
    AXValueGetValue(s, .cgSize, &size)
    return CGRect(origin: point, size: size)
}

func windows() -> [AXUIElement] { attr(app, kAXWindowsAttribute) ?? [] }

/// The overlay window: the one holding the "Caption window controls" header.
func overlay() -> AXUIElement? {
    windows().first { find(in: $0, where: { label($0) == "Caption window controls" }) != nil }
}

func find(in root: AXUIElement, where match: (AXUIElement) -> Bool) -> AXUIElement? {
    if match(root) { return root }
    for child in children(root) { if let hit = find(in: child, where: match) { return hit } }
    return nil
}

func all(in root: AXUIElement, where match: (AXUIElement) -> Bool) -> [AXUIElement] {
    var out: [AXUIElement] = match(root) ? [root] : []
    for child in children(root) { out += all(in: child, where: match) }
    return out
}

func element(_ name: String, role wanted: String? = nil) -> AXUIElement? {
    guard let win = overlay() else { return nil }
    return find(in: win) { label($0) == name && (wanted == nil || role($0) == wanted) }
}

func dump(_ el: AXUIElement, _ depth: Int = 0) {
    let f = frame(el).map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? "-"
    print(String(repeating: "  ", count: depth) + "\(role(el)) '\(label(el))' val='\(value(el))' [\(f)]")
    for child in children(el) { dump(child, depth + 1) }
}

// MARK: - Real input

let source = CGEventSource(stateID: .hidSystemState)

func post(_ type: CGEventType, _ point: CGPoint) {
    CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)?
        .post(tap: .cghidEventTap)
}

var interfered = 0
func cursor() -> CGPoint { CGEvent(source: nil)?.location ?? .zero }
func move(_ point: CGPoint) {
    post(.mouseMoved, point); usleep(60_000)
    let c = cursor()
    if hypot(c.x - point.x, c.y - point.y) > 3 {
        interfered += 1
        print("  WARN pointer at \(Int(c.x)),\(Int(c.y)), expected \(Int(point.x)),\(Int(point.y)): someone moved the mouse")
    }
}

func click(_ point: CGPoint) {
    move(point)
    post(.leftMouseDown, point)
    usleep(40_000)
    post(.leftMouseUp, point)
}

func drag(from a: CGPoint, by delta: CGVector) {
    move(a)
    post(.leftMouseDown, a)
    usleep(80_000)
    let steps = 20
    for i in 1...steps {
        let t = CGFloat(i) / CGFloat(steps)
        post(.leftMouseDragged, CGPoint(x: a.x + delta.dx * t, y: a.y + delta.dy * t))
        usleep(15_000)
    }
    let end = CGPoint(x: a.x + delta.dx, y: a.y + delta.dy)
    usleep(80_000)
    post(.leftMouseUp, end)
}

func scroll(at point: CGPoint, lines: Int32) {
    move(point)
    for _ in 0..<abs(lines) {
        CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 1, wheel1: lines > 0 ? 1 : -1, wheel2: 0, wheel3: 0)?
            .post(tap: .cghidEventTap)
        usleep(20_000)
    }
}

func key(_ code: CGKeyCode, _ flags: CGEventFlags = []) {
    for down in [true, false] {
        let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
        e?.flags = flags
        e?.post(tap: .cghidEventTap)
        usleep(30_000)
    }
}

func typeText(_ text: String) {
    for ch in text.utf16 {
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
            var c = ch
            e?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &c)
            e?.post(tap: .cghidEventTap)
        }
        usleep(25_000)
    }
}

func center(_ el: AXUIElement) -> CGPoint? { frame(el).map { CGPoint(x: $0.midX, y: $0.midY) } }

// MARK: - Checks

struct Result { let name: String; let ok: Bool; let ms: Double?; let note: String }
var results: [Result] = []

/// Polls until `condition` holds (or 2 s pass); returns elapsed ms or nil.
func waitFor(_ timeout: Double = 2.0, _ condition: () -> Bool) -> Double? {
    let start = Date()
    while Date().timeIntervalSince(start) < timeout {
        if condition() { return Date().timeIntervalSince(start) * 1000 }
        usleep(10_000)
    }
    return nil
}

func stamp() -> String { String(format: "%.2f", CFAbsoluteTimeGetCurrent()) }

func check(_ name: String, note: String = "", _ action: () -> Void, until condition: () -> Bool) {
    print("  t=\(stamp()) start: \(name)")
    action()
    let ms = waitFor(2.0, condition)
    let ok = ms != nil && ms! <= latencyBudgetMs
    let detail = ms.map { "\(Int($0)) ms" } ?? "no change in 2 s"
    print("\(ok ? "PASS" : (ms == nil ? "FAIL" : "SLOW"))  \(name)  (\(detail))\(note.isEmpty ? "" : "  \(note)")")
    results.append(Result(name: name, ok: ok, ms: ms, note: note))
}

func record(_ name: String, _ ok: Bool, _ note: String) {
    print("  t=\(stamp())")
    print("\(ok ? "PASS" : "FAIL")  \(name)  \(note)")
    results.append(Result(name: name, ok: ok, ms: nil, note: note))
}

func press(_ name: String) -> () -> Void {
    { if let el = element(name, role: kAXButtonRole), let p = center(el) { click(p) } else { print("  (no button '\(name)')") } }
}

/// Captures only the overlay window (by its window id), never the screen.
func shot(_ name: String) {
    guard let dir = shotsDir else { return }
    usleep(450_000)
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    guard let info = list.first(where: { ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int ?? 0) > 0 }),
          let id = info[kCGWindowNumber as String] as? Int else { print("  (no window to shoot for \(name))"); return }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    p.arguments = ["-x", "-o", "-l", "\(id)", "\(dir)/\(name).png"]
    try? p.run(); p.waitUntilExit()
    print("  shot \(dir)/\(name).png")
}

func frontmost() -> String { NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?" }

// MARK: - Run

guard waitFor(10, { logLines().contains { $0.hasPrefix("READY") } && overlay() != nil }) != nil else {
    print("FAIL: overlay window did not appear")
    print(logLines().suffix(20).joined(separator: "\n"))
    finish(1)
}
usleep(500_000)

if dumpOnly {
    for w in windows() { dump(w) }
    finish(0)
}

if let samplePath = ProcessInfo.processInfo.environment["LC_SAMPLE"] {
    let sampler = Process()
    sampler.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
    sampler.arguments = ["\(pid)", "40", "5", "-file", samplePath]
    sampler.standardOutput = FileHandle.nullDevice
    try? sampler.run()
    usleep(500_000)
}
savedClipboard = .some(NSPasteboard.general.string(forType: .string))
savedMouse = CGEvent(source: nil)?.location

// Another app in front, so first clicks prove the panel works without activation.
NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "com.apple.finder" }?.activate()
usleep(400_000)
let frontBefore = frontmost()
clearHitches()

func overlayFrame() -> CGRect { overlay().flatMap(frame) ?? .zero }
func toggleValue(_ name: String) -> String { element(name, role: kAXButtonRole).map(value) ?? "?" }

// 1. Transcript toggle (fixture starts with transcript shown).
shot("01-transcript")
let startShown = toggleValue("Transcript")
let bottom0 = overlayFrame().maxY
check("Transcript toggle (first click, app inactive)", press("Transcript"),
      until: { toggleValue("Transcript") != startShown })
usleep(300_000)
record("Live slot stays put after transcript toggle", abs(overlayFrame().maxY - bottom0) < 1,
       "bottom edge \(Int(bottom0)) -> \(Int(overlayFrame().maxY))")
record("Toggling did not activate the app", frontmost() == frontBefore, "frontmost \(frontmost())")
shot("02-bar")
if toggleValue("Transcript") == "Hidden" {
    check("Transcript toggle back on", press("Transcript"), until: { toggleValue("Transcript") == "Shown" })
    usleep(300_000)
}

// 2. Coach toggle by button, then by hotkey.
check("Coach button opens drawer", press("Reply coach"), until: { toggleValue("Reply coach") == "Shown" })
shot("03-transcript-coach")
usleep(300_000)
if let coachPanel = overlay().flatMap({ w in find(in: w) { role($0) == kAXScrollAreaRole && label($0) != "Caption transcript" && frame($0).map { $0.width > 100 } == true && find(in: $0, where: { label($0) == "Caption transcript" }) == nil && $0 as AnyObject !== w } }),
   let f = frame(coachPanel) {
    record("Coach drawer is ~290 pt beside transcript", abs(f.width - 290) < 30, "width \(Int(f.width))")
}
record("Live slot stays put after coach open", abs(overlayFrame().maxY - bottom0) < 1,
       "bottom edge \(Int(overlayFrame().maxY))")
check("Coach button closes drawer", press("Reply coach"), until: { toggleValue("Reply coach") == "Hidden" })
usleep(300_000)
check("⌃⌥K opens drawer", { key(40, [.maskControl, .maskAlternate]) }, until: { toggleValue("Reply coach") == "Shown" })
shot("04-coach-hotkey")
record("⌃⌥K did not steal focus", frontmost() == frontBefore, "frontmost \(frontmost())")
usleep(300_000)
check("⌃⌥K closes drawer", { key(40, [.maskControl, .maskAlternate]) }, until: { toggleValue("Reply coach") == "Hidden" })
usleep(300_000)

// 2b. Coach card controls: move chips, refresh, close (X).
func coachText() -> String {
    guard let w = overlay() else { return "" }
    return all(in: w) { role($0) == kAXStaticTextRole }.map(value).joined(separator: " | ")
}
func selectedMove() -> String? {
    guard let w = overlay() else { return nil }
    return all(in: w) { role($0) == kAXButtonRole && label($0).hasSuffix(" move") }
        .first { (attr($0, "AXSelected") as Bool?) == true || value($0) == "1" }.map(label)
}
check("Coach button opens drawer (card)", press("Reply coach"), until: { toggleValue("Reply coach") == "Shown" })
usleep(400_000)
let chips = overlay().map { all(in: $0) { role($0) == kAXButtonRole && label($0).hasSuffix(" move") } } ?? []
record("Coach card shows move chips", !chips.isEmpty, chips.map(label).joined(separator: ", "))
let clipped = chips.filter { c in frame(c).map { !overlayFrame().insetBy(dx: 8, dy: 8).contains($0) } ?? true }
record("All move chips inside the window", !chips.isEmpty && clipped.isEmpty, "clipped: \(clipped.map(label))")
record("Coach card has content", !chips.isEmpty && !coachText().contains("Nothing from the others yet"), String(coachText().prefix(120)))
shot("04b-coach-card")
// The last chip ("Wrap up") is the one least likely to be the suggested move.
if let other = chips.last, let p = center(other) {
    let name = label(other), before = coachText()
    check("Move chip rebuilds card (\(name))", { click(p) }, until: { coachText() != before })
    record("Clicking a chip did not activate the app", frontmost() == frontBefore, "frontmost \(frontmost())")
}
if element("Refresh", role: kAXButtonRole) != nil {
    let before = coachText()
    // New captions keep arriving, so a refresh changes the covered span.
    usleep(1_500_000)
    check("Refresh rebuilds card", press("Refresh"), until: { coachText() != before })
} else { record("Refresh button present", false, "missing") }
check("Coach X closes drawer", press("Close"), until: { toggleValue("Reply coach") == "Hidden" })
usleep(300_000)
record("Live slot stays put after coach X", abs(overlayFrame().maxY - bottom0) < 1, "bottom edge \(Int(overlayFrame().maxY))")

// 3. Speaker key filter.
let keyButtons = overlay().map { all(in: $0) { role($0) == kAXButtonRole && label($0).hasPrefix("Show only ") } } ?? []
record("Speaker key buttons present", !keyButtons.isEmpty, "\(keyButtons.count) keys")
if let first = keyButtons.first, let p = center(first) {
    check("Speaker key filters transcript", { click(p) }, until: { element("Show everyone", role: kAXButtonRole) != nil })
    shot("05-filter")
    usleep(200_000)
    check("Show everyone clears filter", press("Show everyone"), until: { element("Show everyone", role: kAXButtonRole) == nil })
}

// 4. Hover toolbar: search and copy.
if let panel = element("Caption transcript"), let f = frame(panel) {
    check("Hover shows search/copy", { move(CGPoint(x: f.midX, y: f.midY)) },
          until: { element("Search transcript", role: kAXButtonRole) != nil })
    shot("06-hover-toolbar")
    if let search = element("Search transcript", role: kAXButtonRole), let sp = center(search) {
        move(sp)
        usleep(500_000)
        record("Hover toolbar stays while pointer is on it", element("Search transcript", role: kAXButtonRole) != nil,
               "pointer on search button for 500 ms")
        move(CGPoint(x: f.midX, y: f.midY))
        _ = waitFor(1.0) { element("Search transcript", role: kAXButtonRole) != nil }
    }
    NSPasteboard.general.clearContents()
    check("Copy puts transcript on clipboard", press("Copy transcript"),
          until: { (NSPasteboard.general.string(forType: .string) ?? "").count > 20 })
    if element("Search transcript", role: kAXButtonRole) == nil {
        move(CGPoint(x: f.midX, y: f.midY)); _ = waitFor(1.0) { element("Search transcript", role: kAXButtonRole) != nil }
    }
    check("Search opens field", press("Search transcript"),
          until: { element("Search transcript", role: kAXTextFieldRole) != nil })
    shot("07-search")
    if let field = element("Search transcript", role: kAXTextFieldRole), let p = center(field) {
        let typedEarly = { typeText("pat"); return waitFor(0.6) { value(field).contains("pat") } != nil }()
        if !typedEarly { click(p); usleep(150_000); typeText("pat") }
        let ms = waitFor { value(element("Search transcript", role: kAXTextFieldRole).map { $0 } ?? field).contains("pat") }
        record("Typing in search", ms != nil, typedEarly ? "typed without clicking field" : (ms != nil ? "needed a click into the field first" : "value '\(value(field))'"))
    }
    if let done = element("Close search", role: kAXButtonRole).flatMap(frame) {
        let covers = ["Search transcript", "Copy transcript"].compactMap { element($0, role: kAXButtonRole).flatMap(frame) }
            .filter { $0.intersects(done) }
        record("Done button not covered by hover toolbar", covers.isEmpty,
               "Done at \(Int(done.minX)),\(Int(done.minY)) \(Int(done.width))x\(Int(done.height)); overlapping: \(covers.map { "\(Int($0.minX)),\(Int($0.minY))" })")
    }
    check("Done closes search", press("Close search"),
          until: { element("Search transcript", role: kAXTextFieldRole) == nil })
}

// 4b. Scroll up: the "N new lines" pill counts commits and brings the view back.
if let panel = element("Caption transcript"), let f = frame(panel) {
    let pill = { element("Jump to live captions", role: kAXButtonRole) }
    // Early in a run the lines may still fit without scrolling: wait for
    // more captions and try again before judging.
    var tries = 1
    while tries < 6 {
        scroll(at: CGPoint(x: f.midX, y: f.midY), lines: 15)
        if waitFor(1.0, { pill() != nil }) != nil { break }
        tries += 1
        usleep(2_500_000)
    }
    record("Scrolling up shows the new-lines pill", pill() != nil, "after \(tries) tries")
    if pill() != nil {
        let first = pill().map(value) ?? ""
        record("Pill starts with no count", first == "Jump to live", "'\(first)'")
        let counted = waitFor(8.0) { (pill().map(value) ?? "").hasSuffix("new line") || (pill().map(value) ?? "").hasSuffix("new lines") } != nil
        record("Pill counts lines that arrive while scrolled up", counted, "'\(pill().map(value) ?? "-")'")
        shot("06b-new-lines")
        check("Pill click returns to live", press("Jump to live captions"), until: { pill() == nil })
        usleep(300_000)
        // Scrolling back down by hand also clears the count.
        scroll(at: CGPoint(x: f.midX, y: f.midY), lines: 15)
        if waitFor(1.0, { pill() != nil }) != nil {
            _ = waitFor(6.0) { (pill().map(value) ?? "").contains("new") }
            let counted = pill().map(value) ?? "-"
            // Paused, so no caption lands between the reset and the re-read
            // (fixture lines commit every ~1.5 s and would bump the count).
            press("Pause captions")(); _ = waitFor(1.0) { element("Resume captions", role: kAXButtonRole) != nil }
            usleep(300_000)
            scroll(at: CGPoint(x: f.midX, y: f.midY), lines: -60)
            let gone = waitFor(1.5) { pill() == nil } != nil
            // Straight back up: the pill must start over at no count.
            scroll(at: CGPoint(x: f.midX, y: f.midY), lines: 15)
            var seen: [String] = []
            _ = waitFor(1.0) { if let v = pill().map(value) { seen.append(v); return true }; return false }
            let v = seen.first ?? "-"
            record("Scrolling to the bottom hides the pill", gone, "pill was '\(counted)'")
            record("Count resets after scrolling back down", gone && v == "Jump to live", "'\(counted)' -> '\(v)'")
            press("Resume captions")(); _ = waitFor(1.0) { element("Pause captions", role: kAXButtonRole) != nil }
            press("Jump to live captions")(); _ = waitFor(1.0) { pill() == nil }
        }
    }
}

// 5. Drag by empty header space.
if let header = element("Caption window controls"), let hf = frame(header),
   let status = all(in: header, where: { _ in true }).compactMap(frame).filter({ $0.width < hf.width - 10 && $0.width > 0 }).map(\.maxX).max() {
    _ = status
    // Empty space: just right of the speaker key, left of the controls.
    let buttons = all(in: header) { role($0) == kAXButtonRole }.compactMap(frame)
    let keyEnd = buttons.filter { $0.minX < hf.midX }.map(\.maxX).max() ?? hf.minX + 200
    let ctlStart = buttons.filter { $0.minX > hf.midX }.map(\.minX).min() ?? hf.maxX - 200
    let grab = CGPoint(x: (keyEnd + ctlStart) / 2, y: hf.midY)
    let before = overlayFrame()
    drag(from: grab, by: CGVector(dx: -120, dy: -80))
    let moved = waitFor(2.0) { abs(overlayFrame().minX - (before.minX - 120)) < 10 && abs(overlayFrame().minY - (before.minY - 80)) < 10 } != nil
    record("Drag by empty header space moves window", moved,
           "grab x=\(Int(grab.x)); origin \(Int(before.minX)),\(Int(before.minY)) -> \(Int(overlayFrame().minX)),\(Int(overlayFrame().minY))")
    if moved {
        let dropped = overlayFrame()
        usleep(2_500_000) // new caption lines re-apply the frame
        record("Window stays where dropped as captions update", abs(overlayFrame().minX - dropped.minX) < 2 && abs(overlayFrame().minY - dropped.minY) < 2,
               "\(Int(dropped.minX)),\(Int(dropped.minY)) -> \(Int(overlayFrame().minX)),\(Int(overlayFrame().minY))")
    }
    // Drag starting on a button must not move the window.
    if let btn = element("Transcript", role: kAXButtonRole), let p = center(btn) {
        let b2 = overlayFrame(), v = toggleValue("Transcript")
        drag(from: p, by: CGVector(dx: 60, dy: 0))
        usleep(300_000)
        record("Drag starting on a button does not move window", abs(overlayFrame().minX - b2.minX) < 2,
               "origin x \(Int(b2.minX)) -> \(Int(overlayFrame().minX)); toggle \(v) -> \(toggleValue("Transcript"))")
        if toggleValue("Transcript") != v { press("Transcript")(); usleep(300_000) }
    }
    drag(from: CGPoint(x: grab.x - 120, y: grab.y - 80), by: CGVector(dx: 120, dy: 80))
    usleep(300_000)
}

// 6. Pause / resume, stop, open in Meetings, hide.
check("Pause", press("Pause captions"), until: { element("Resume captions", role: kAXButtonRole) != nil })
shot("08-paused")
check("Resume", press("Resume captions"), until: { element("Pause captions", role: kAXButtonRole) != nil })
check("Stop", press("Stop captions"), until: { element("Open in Meetings", role: kAXButtonRole) != nil })
shot("09-stopped")
check("Open in Meetings", press("Open in Meetings"), until: { logLines().contains("EVENT open-meetings") })
check("Hide window", press("Hide caption window"), until: { overlay() == nil })

// MARK: - Report

for line in logLines() where line.hasPrefix("HITCH") { print("  " + line) }
let hitches = logLines().filter { $0.hasPrefix("HITCH") }.compactMap { Int($0.split(separator: " ")[1]) }
record("No main-thread stalls over 100 ms", (hitches.max() ?? 0) <= 100,
       hitches.isEmpty ? "none over 50 ms" : "\(hitches.count) over 50 ms, worst \(hitches.max()!) ms")
if interfered > 0 { print("\nWARN: pointer moved by someone else \(interfered) times; results below may be wrong. Rerun without touching the mouse.") }
let failed = results.filter { !$0.ok }
print("\n\(results.count - failed.count)/\(results.count) passed")
for f in failed { print("  not ok: \(f.name)  \(f.ms.map { "\(Int($0)) ms" } ?? "")  \(f.note)") }
finish(failed.isEmpty ? 0 : 1)
