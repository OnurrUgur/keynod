// Presses buttons of a running app through the accessibility API, as VoiceOver does.
import AppKit
import ApplicationServices
let args = CommandLine.arguments
let pid = Int32(args[1]) ?? NSRunningApplication.runningApplications(withBundleIdentifier: args[1]).first?.processIdentifier
guard let pid else { print("not running"); exit(2) }
let root = AXUIElementCreateApplication(pid)
func get(_ e: AXUIElement, _ name: String) -> Any? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil }
func words(_ e: AXUIElement) -> [String] {
    [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute].compactMap { (get(e, $0) as? CustomStringConvertible)?.description }.filter { !$0.isEmpty }
}
func role(_ e: AXUIElement) -> String { get(e, kAXRoleAttribute) as? String ?? "?" }
func children(_ e: AXUIElement) -> [AXUIElement] { get(e, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
var all: [(Int, AXUIElement)] = []
func walk(_ e: AXUIElement, _ depth: Int) { guard depth < 40, all.count < 6000 else { return }; all.append((depth, e)); children(e).forEach { walk($0, depth + 1) } }
func load() {
    all = []
    (get(root, kAXWindowsAttribute) as? [AXUIElement] ?? []).forEach { walk($0, 0) }
    if let extras = get(root, "AXExtrasMenuBar") { walk(extras as! AXUIElement, 0) }
}
func find(_ needle: String, _ roles: [String]) -> AXUIElement? {
    load()
    return all.first { roles.contains(role($0.1)) && words($0.1).contains { $0 == needle || needle.hasSuffix("*") && $0.hasPrefix(needle.dropLast()) } }?.1
}
let pressable = ["AXButton", "AXPopUpButton", "AXMenuButton", "AXMenuItem", "AXCheckBox", "AXMenuBarItem", "AXLink"]
func press(_ needle: String) -> Bool {
    for _ in 0..<20 {
        if let e = find(needle, pressable) {
            if (get(e, kAXEnabledAttribute) as? Bool) == false { print("disabled: \(needle)"); return false }
            let result = AXUIElementPerformAction(e, kAXPressAction as CFString)
            print("press \(needle): \(result.rawValue)"); usleep(500_000); return true
        }
        usleep(250_000)
    }
    print("not found: \(needle)"); return false
}
switch args[2] {
case "enhance": print("enhance:", AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue).rawValue)
case "hit": // what is found by position, which is how a screen reader follows the pointer
    var seen: [String] = []
    for y in stride(from: 30, to: 760, by: 14) { for x in stride(from: 100, to: 1020, by: 24) {
        var e: AXUIElement?
        if AXUIElementCopyElementAtPosition(root, Float(x), Float(y), &e) == .success, let e { let w = role(e) + " " + words(e).joined(separator: " | "); if !seen.contains(w) { seen.append(w) } }
    } }
    print(seen.joined(separator: "\n"))
case "reopen": // the panel under a button, freshly opened
    func open() -> Bool { (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []).filter {
        $0[kCGWindowOwnerPID as String] as? Int32 == pid && (($0[kCGWindowBounds as String] as? [String: Any])?["Height"] as? Double ?? 0) > 80 && $0[kCGWindowName as String] as? String != "Keynod" && (($0[kCGWindowBounds as String] as? [String: Any])?["Width"] as? Double ?? 0) < 400 }.count > 0 }
    if open() { _ = press(args[3]); usleep(500_000) }
    if open() { print("still open") }
    _ = press(args[3]); usleep(500_000); print("open: \(open())")
case "step": // the nth stepper, up (+) or down (-) that many times
    load(); let steppers = all.map(\.1).filter { role($0) == "AXIncrementor" }; let by = Int(args[4])!
    guard steppers.count > Int(args[3])! else { print("no stepper: \(steppers.count)"); exit(1) }
    var last: Int32 = 0; for _ in 0..<abs(by) { last = AXUIElementPerformAction(steppers[Int(args[3])!], (by < 0 ? kAXDecrementAction : kAXIncrementAction) as CFString).rawValue; usleep(30_000) }; print("step: \(last)")
case "trusted": print("trusted:", AXIsProcessTrusted())
case "dump": load(); for (d, e) in all { let w = words(e); if !w.isEmpty { print(String(repeating: " ", count: d) + role(e), w.joined(separator: " | ")) } }
case "press": for n in args.dropFirst(3) where !press(n) { exit(1) }
case "has":
    for _ in 0..<(Int(args.count > 4 ? args[4] : "20")!) { load(); if all.contains(where: { words($0.1).contains { $0.contains(args[3]) } }) { print("shown: \(args[3])"); exit(0) }; usleep(250_000) }
    print("NOT SHOWN: \(args[3])"); exit(1)
case "text": usleep(200_000); load(); for (_, e) in all { for w in words(e) where w.hasPrefix(args[3]) { print(w); exit(0) } }; exit(1)
case "set": // set the nth text field
    load(); let fields = all.map(\.1).filter { role($0) == "AXTextField" }
    let f = fields[Int(args[3])!]; AXUIElementSetAttributeValue(f, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    print("set:", AXUIElementSetAttributeValue(f, kAXValueAttribute as CFString, args[4] as CFString).rawValue); AXUIElementPerformAction(f, kAXConfirmAction as CFString)
default: exit(3)
}
