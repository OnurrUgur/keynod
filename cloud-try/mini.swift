import AppKit
import SwiftUI
final class Model: ObservableObject { @Published var status: String? }
struct Panel: View {
    @ObservedObject var m: Model; let n: String
    var body: some View { VStack { Text("panel \(n)"); if m.status == nil { Button("Start \(n)") { m.status = "Until 9" } } else { Text("left \(n)"); Button("Stop \(n)") { m.status = nil } } }.padding().frame(width: 200) }
}
struct A: View { @StateObject var m = Model(); @State var open = false // as it is
    var body: some View { Button { open.toggle() } label: { HStack { Image(systemName: m.status == nil ? "moon" : "moon.fill"); if let s = m.status { Text(s) } } }.buttonStyle(.plain).help("Moon A").accessibilityLabel("Moon A").accessibilityValue(m.status ?? "Off").popover(isPresented: $open, arrowEdge: .bottom) { Panel(m: m, n: "A") } } }
struct B: View { @StateObject var m = Model(); @State var open = false // no value
    var body: some View { Button { open.toggle() } label: { HStack { Image(systemName: m.status == nil ? "moon" : "moon.fill"); if let s = m.status { Text(s) } } }.buttonStyle(.plain).help("Moon B").accessibilityLabel("Moon B").popover(isPresented: $open, arrowEdge: .bottom) { Panel(m: m, n: "B") } } }
struct C: View { @StateObject var m = Model(); @State var open = false // on something behind the button
    var body: some View { Button { open.toggle() } label: { HStack { Image(systemName: m.status == nil ? "moon" : "moon.fill"); if let s = m.status { Text(s) } } }.buttonStyle(.plain).help("Moon C").accessibilityLabel("Moon C").accessibilityValue(m.status ?? "Off").background { Color.clear.popover(isPresented: $open, arrowEdge: .bottom) { Panel(m: m, n: "C") } } } }
struct D: View { @StateObject var m = Model(); @State var open = false // label that doesn't change its parts
    var body: some View { Button { open.toggle() } label: { HStack { Image(systemName: "moon"); Text(m.status ?? "") } }.buttonStyle(.plain).help("Moon D").accessibilityLabel("Moon D").accessibilityValue(m.status ?? "Off").popover(isPresented: $open, arrowEdge: .bottom) { Panel(m: m, n: "D") } } }
struct E: View { @StateObject var m = Model(); @State var open = false // nothing about accessibility
    var body: some View { Button { open.toggle() } label: { HStack { Text("Moon E"); if let s = m.status { Text(s) } } }.buttonStyle(.plain).popover(isPresented: $open, arrowEdge: .bottom) { Panel(m: m, n: "E") } } }
struct F: View { @StateObject var m = Model(); @State var open = false // a container around the button
    var body: some View { HStack { Button { open.toggle() } label: { HStack { Image(systemName: m.status == nil ? "moon" : "moon.fill"); if let s = m.status { Text(s) } } }.buttonStyle(.plain).help("Moon F").accessibilityLabel("Moon F").accessibilityValue(m.status ?? "Off") }.accessibilityElement(children: .contain).popover(isPresented: $open, arrowEdge: .bottom) { Panel(m: m, n: "F") } } }
let app = NSApplication.shared; app.setActivationPolicy(.regular)
let w = NSWindow(contentRect: NSRect(x: 100, y: 200, width: 700, height: 400), styleMask: [.titled, .closable], backing: .buffered, defer: false)
w.contentView = NSHostingView(rootView: HStack(spacing: 30) { A(); B(); C(); D(); E(); F() }.frame(width: 700, height: 400, alignment: .top).padding(.top, 20))
w.makeKeyAndOrderFront(nil); app.activate(ignoringOtherApps: true); app.run()
