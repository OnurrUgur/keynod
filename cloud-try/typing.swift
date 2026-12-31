// Types a throwaway password into the system's dialog, on a Mac in the cloud that is gone afterwards.
import AppKit
import ApplicationServices
let user = CommandLine.arguments[1], word = CommandLine.arguments[2]
let agent = NSWorkspace.shared.runningApplications.filter { ["com.apple.SecurityAgent", "com.apple.CoreAuthenticationUI", "com.apple.coreautha"].contains($0.bundleIdentifier ?? "") || ($0.localizedName ?? "").contains("SecurityAgent") }
print("  dialog of:", agent.map { "\($0.localizedName ?? "?") \($0.processIdentifier)" })
func get(_ e: AXUIElement, _ n: String) -> Any? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, n as CFString, &v) == .success ? v : nil }
var fields: [AXUIElement] = [], buttons: [(String, AXUIElement)] = []
func walk(_ e: AXUIElement, _ d: Int) {
    guard d < 20 else { return }
    let role = get(e, kAXRoleAttribute) as? String ?? "", sub = get(e, kAXSubroleAttribute) as? String ?? ""
    if role == "AXTextField" { fields.append(e); print("  field", sub) }
    if role == "AXButton" { buttons.append((get(e, kAXTitleAttribute) as? String ?? "", e)) }
    if role == "AXStaticText", let t = get(e, kAXValueAttribute) as? String { print("  text:", t.prefix(200)) }
    (get(e, kAXChildrenAttribute) as? [AXUIElement] ?? []).forEach { walk($0, d + 1) }
}
for a in agent { let app = AXUIElementCreateApplication(a.processIdentifier); (get(app, kAXWindowsAttribute) as? [AXUIElement] ?? []).forEach { walk($0, 0) } }
print("  buttons:", buttons.map(\.0))
if fields.count > 1 { print("  user:", AXUIElementSetAttributeValue(fields[0], kAXFocusedAttribute as CFString, kCFBooleanTrue).rawValue, AXUIElementSetAttributeValue(fields[0], kAXValueAttribute as CFString, user as CFString).rawValue); usleep(300_000) }
if let field = fields.last {
    print("  focus:", AXUIElementSetAttributeValue(field, kAXFocusedAttribute as CFString, kCFBooleanTrue).rawValue, "value:", AXUIElementSetAttributeValue(field, kAXValueAttribute as CFString, word as CFString).rawValue)
    usleep(300_000)
    if let ok = buttons.first(where: { ["OK", "Allow", "Continue"].contains($0.0) })?.1 { print("  press:", AXUIElementPerformAction(ok, kAXPressAction as CFString).rawValue); exit(0) }
}
let source = CGEventSource(stateID: .hidSystemState)
for c in word.utf16 { for down in [true, false] { let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down); var u = c; e?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &u); e?.post(tap: .cghidEventTap); usleep(20_000) } }
for down in [true, false] { CGEvent(keyboardEventSource: source, virtualKey: 36, keyDown: down)?.post(tap: .cghidEventTap) }
print("  typed")
