import AppKit
import SwiftUI
final class Model: ObservableObject { @Published var status: String?; @Published var count = 0
    func start(_ twice: Bool) { status = "Until 9"; if twice { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.status = "Until 9:15 PM"; self.count += 1 } } } }
struct Panel: View {
    @ObservedObject var m: Model; let n: String
    @State var pick = 1; @State var on = false; @State var form = 0
    var body: some View {
        VStack(alignment: .leading) {
            Text("panel \(n)")
            if m.status == nil {
                if n == "H" { Picker("How long", selection: $pick) { Text("1").tag(1); Text("2").tag(2) }.pickerStyle(.menu); Toggle("Allow", isOn: $on) }
                if n == "L" { Text(String(repeating: "word ", count: 150)) }
                if n == "I" { TimelineView(.periodic(from: .now, by: 2)) { _ in start } } else { start }
            } else {
                if n == "I" { TimelineView(.periodic(from: .now, by: 2)) { _ in Text("left \(n)") } } else { Text("left \(n)") }
                if n == "O" { Menu("Extend") { Button("More") {} }.fixedSize() }
                Button("Stop \(n)") { m.status = nil }
            }
        }.padding().frame(width: n == "L" ? 300 : 200)
        .onChange(of: m.status) { _, _ in if n == "P" { form += 1 } }
    }
    @ViewBuilder var start: some View { if n == "K" { Button("Start \(n)") { m.start(false) }.keyboardShortcut(.defaultAction) } else { Button("Start \(n)") { m.start(n == "G") } } }
}
struct Moon: View {
    let n: String; @StateObject var m = Model(); @State var open = false; @State var hovering = false
    var body: some View {
        if n == "J" {
            Button { open.toggle() } label: { HStack(spacing: 5) { Image(systemName: m.status == nil ? "moon" : "moon.fill"); if let s = m.status { Text(s).lineLimit(1) } }.foregroundStyle(open ? .blue : .gray).padding(.horizontal, m.status == nil ? 0 : 7).frame(width: m.status == nil ? 26 : nil, height: 24).fixedSize().background(hovering || open ? Color.gray : .clear, in: RoundedRectangle(cornerRadius: 6)).contentShape(Rectangle()) }.buttonStyle(.plain).onHover { hovering = $0 }.help("Moon J").accessibilityLabel("Moon J").accessibilityValue(m.status ?? "Off").popover(isPresented: $open, arrowEdge: .bottom) { Panel(m: m, n: n) }.onAppear {}
        } else {
            Button { open.toggle() } label: { HStack { Image(systemName: m.status == nil ? "moon" : "moon.fill"); if let s = m.status { Text(s) } } }.buttonStyle(.plain).help("Moon \(n)").accessibilityLabel("Moon \(n)").accessibilityValue(m.status ?? "Off").popover(isPresented: $open, arrowEdge: .bottom) { Panel(m: m, n: n) }
        }
    }
}
let app = NSApplication.shared; app.setActivationPolicy(.regular)
let w = NSWindow(contentRect: NSRect(x: 60, y: 300, width: 900, height: 400), styleMask: [.titled, .closable], backing: .buffered, defer: false)
w.contentView = NSHostingView(rootView: HStack(spacing: 40) { ForEach(["A", "G", "H", "I", "J", "K", "L", "O", "P"], id: \.self) { Moon(n: $0) } }.frame(width: 900, height: 400, alignment: .top).padding(.top, 20))
w.makeKeyAndOrderFront(nil); app.activate(ignoringOtherApps: true); app.run()
