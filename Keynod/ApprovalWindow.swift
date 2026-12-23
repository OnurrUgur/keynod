import AppKit
import LocalAuthentication
import LocalAuthenticationEmbeddedUI
import SwiftUI

/// Asks for one approval in Keynod's own window, for a request the Touch ID text has no room for:
/// everything is on screen (`ApprovalDetails`), with the Touch ID control inside the window.
///
/// The sensor listens only while the window can be seen and once the end of the request has been
/// on screen. "Use Password…" opens the system's own dialog instead (and is the only way on a Mac
/// without Touch ID, or if the embedded control fails). Cancel, Escape and closing are a no.
///
/// Used from the CLI server's threads; everything happens on the main one.
final class ApprovalWindow {
    enum Answer {
        case approved(LAContext)
        case denied(Error)
    }

    private var controller: ApprovalWindowController?
    private var closed = false

    /// Opens the window. `decide` gets the answer once, on the main thread, unless `close()` came first.
    /// `phone`: the paired iPhone was asked too.
    init(_ details: ApprovalDetails, phone: Bool, decide: @escaping (Answer) -> Void) {
        DispatchQueue.main.async {
            // The request may have ended before the window could open.
            guard !self.closed else { return }
            MainActor.assumeIsolated {
                let controller = ApprovalWindowController(details, phone: phone, decide: decide)
                self.controller = controller
                controller.open()
            }
        }
    }

    func close() {
        DispatchQueue.main.async {
            self.closed = true
            MainActor.assumeIsolated {
                self.controller?.close()
                self.controller = nil
            }
        }
    }
}

@MainActor
private final class ApprovalWindowController: NSObject, NSWindowDelegate {
    private let model: ApprovalWindowModel
    private var window: NSWindow?
    /// Who had the keyboard before, to give it back.
    private var previous: NSRunningApplication?

    init(_ details: ApprovalDetails, phone: Bool, decide: @escaping (ApprovalWindow.Answer) -> Void) {
        model = ApprovalWindowModel(details, phone: phone, decide: decide)
    }

    func open() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 560),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = DevMode.isOn ? "Keynod Development Build" : "Keynod"
        window.isReleasedWhenClosed = false
        window.backgroundColor = Theme.nsBackground
        window.contentMinSize = NSSize(width: 480, height: 420)
        window.contentView = NSHostingView(rootView: ApprovalWindowView(model: model))
        window.delegate = self
        // It asks for a decision: above the terminal that asked, on its space, also a full-screen one.
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.center()
        self.window = window
        previous = NSWorkspace.shared.frontmostApplication
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        model.isVisible = window.occlusionState.contains(.visible)
    }

    func close() {
        model.end()
        guard let window else { return }
        self.window = nil
        let wasInFront = window.isKeyWindow
        window.delegate = nil
        window.close()
        if wasInFront, let previous, previous != .current, !previous.isTerminated { previous.activate() }
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        model.isVisible = window?.occlusionState.contains(.visible) == true
    }

    func windowWillClose(_ notification: Notification) { model.cancel() }
}

@MainActor
private final class ApprovalWindowModel: ObservableObject {
    enum Phase {
        /// The end of the request hasn't been on screen yet, or the window can't be seen.
        case waiting
        /// The Touch ID control is in the window and the sensor listens.
        case touchID(LAContext)
        /// Only the buttons: no Touch ID here, or it stopped.
        case buttons
        /// The system's own dialog is up.
        case system(LAContext)
    }

    let details: ApprovalDetails
    let phone: Bool
    @Published private(set) var phase = Phase.waiting
    /// Said when Touch ID stopped, e.g. after fingers it didn't know.
    @Published private(set) var note: String?
    @Published var sawEnd = false { didSet { listen() } }
    var isVisible = false { didSet { if isVisible != oldValue { isVisible ? listen() : hide() } } }

    private var decide: ((ApprovalWindow.Answer) -> Void)?
    private var touchIDFailed = false

    init(_ details: ApprovalDetails, phone: Bool, decide: @escaping (ApprovalWindow.Answer) -> Void) {
        self.details = details
        self.phone = phone
        self.decide = decide
    }

    var hasTouchID: Bool { LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) }

    // MARK: Touch ID in the window

    /// Puts up a control with a context of its own; `evaluate` starts once it is in the window.
    private func listen() {
        guard decide != nil, sawEnd, isVisible, case .waiting = phase else { return }
        phase = hasTouchID && !touchIDFailed ? .touchID(LAContext()) : .buttons
    }

    /// Nothing can be approved while the window can't be seen.
    private func hide() {
        guard case .touchID(let context) = phase else { return }
        phase = .waiting
        context.invalidate()
    }

    func evaluate(_ context: LAContext) {
        guard case .touchID(let current) = phase, current === context else { return }
        context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                               localizedReason: "approve the request in Keynod\u{2019}s window") { ok, error in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.touchIDAnswered(context, ok: ok, error: error) }
            }
        }
    }

    private func touchIDAnswered(_ context: LAContext, ok: Bool, error: Error?) {
        // An answer to a control that is gone (the window was hidden, or the password was asked for) counts for nothing.
        guard case .touchID(let current) = phase, current === context else { return context.invalidate() }
        if ok { return answer(.approved(context)) }
        context.invalidate()
        phase = .buttons
        switch (error as? LAError)?.code {
        case .authenticationFailed?: note = "Touch ID didn\u{2019}t recognise that finger."
        case .biometryLockout?: note = "Touch ID is locked after too many tries. Use your password."
        default:
            // Any other end means the control doesn't work here; the system's dialog still does.
            touchIDFailed = true
            note = nil
        }
    }

    func tryAgain() {
        note = nil
        phase = .waiting
        listen()
    }

    var canTryAgain: Bool { !touchIDFailed && hasTouchID }

    // MARK: The system's dialog

    func askSystem() {
        guard decide != nil, sawEnd else { return }
        if case .touchID(let context) = phase { context.invalidate() }
        note = nil
        let context = LAContext()
        phase = .system(context)
        let label = DevMode.isOn ? DevMode.approvalLabel : ""
        context.evaluatePolicy(.deviceOwnerAuthentication,
                               localizedReason: label + "approve the request in Keynod\u{2019}s window") { ok, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard case .system(let current) = self.phase, current === context else { return context.invalidate() }
                    if ok { return self.answer(.approved(context)) }
                    context.invalidate()
                    // Not a no yet: the window is still there, with its own Cancel.
                    self.phase = .buttons
                }
            }
        }
    }

    // MARK: The answer

    func cancel() { answer(.denied(LAError(.userCancel))) }

    private func answer(_ answer: ApprovalWindow.Answer) {
        guard let decide else { return }
        self.decide = nil
        // An approved context now belongs to the request.
        if case .denied = answer { invalidate() }
        phase = .waiting
        decide(answer)
    }

    /// The request ended some other way (the iPhone answered, the command stopped).
    func end() {
        guard decide != nil else { return }
        decide = nil
        invalidate()
        phase = .waiting
    }

    private func invalidate() {
        switch phase {
        case .touchID(let context), .system(let context): context.invalidate()
        case .waiting, .buttons: break
        }
    }
}

// MARK: - The view

private struct ApprovalWindowView: View {
    @ObservedObject var model: ApprovalWindowModel
    @State private var script: ScriptText?

    private var details: ApprovalDetails { model.details }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                if DevMode.isOn {
                    Text(verbatim: DevMode.approvalLabel).font(.system(size: 12)).foregroundStyle(Theme.yellow)
                }
                Text(verbatim: details.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: "Asked by \(details.who)" + (details.folder.isEmpty ? "" : " in \(details.folder)"))
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
            line
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: details.command)
                        .font(.system(size: 12.5, design: .monospaced))
                        .foregroundStyle(Theme.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(Theme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    heading(details.itemsTitle).padding(.top, 16)
                    ForEach(Array(details.items.enumerated()), id: \.offset) { _, name in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "key").font(.system(size: 10)).foregroundStyle(Theme.textTertiary)
                            Text(verbatim: name).font(.system(size: 12.5)).foregroundStyle(Theme.text).textSelection(.enabled)
                        }
                        .padding(.top, 6)
                    }
                    // Before the script: the file isn't part of what the approval covers.
                    Color.clear.frame(height: 1).onAppear { if !model.sawEnd { model.sawEnd = true } }
                    scriptSection
                }
                .padding(20)
            }
            line
            footer.padding(16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.bg)
    }

    private var line: some View { Rectangle().fill(Theme.border).frame(height: 1) }

    private func heading(_ text: String) -> some View {
        Text(verbatim: text).font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.textTertiary)
    }

    // MARK: Show File

    @ViewBuilder private var scriptSection: some View {
        if let script {
            heading("\(script.name), as it is now. It can change before the command reads it.").padding(.top, 18)
            if let problem = script.problem {
                Text(verbatim: problem).font(.system(size: 12)).foregroundStyle(Theme.textSecondary).padding(.top, 6)
            }
            ForEach(Array(script.lines.enumerated()), id: \.offset) { _, text in
                Text(verbatim: text.isEmpty ? " " : text)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if let path = details.scripts.first(where: ScriptText.isFile) {
            Button("Show \((path as NSString).lastPathComponent)") { script = ScriptText(path) }
                .controlSize(.small)
                .padding(.top, 18)
        }
    }

    // MARK: Approving

    private var footer: some View {
        HStack(alignment: .center, spacing: 12) {
            switch model.phase {
            case .waiting:
                if model.sawEnd { hint("Waiting\u{2026}") } else { hint("Scroll to the end to approve.") }
            case .touchID(let context):
                TouchIDControl(context: context) { model.evaluate(context) }
                    .frame(width: 40, height: 40)
                    .id(ObjectIdentifier(context))
                hint("Approve with Touch ID" + (model.phone ? ", or on your iPhone." : "."))
            case .buttons:
                if let note = model.note { hint(note) } else if model.phone { hint("Or approve on your iPhone.") }
            case .system:
                hint("Waiting for the system\u{2019}s dialog\u{2026}")
            }
            Spacer()
            Button("Cancel") { model.cancel() }.keyboardShortcut(.cancelAction)
            if case .buttons = model.phase, model.canTryAgain { Button("Use Touch ID") { model.tryAgain() } }
            Button(model.canTryAgain ? "Use Password\u{2026}" : "Approve\u{2026}") { model.askSystem() }
                .disabled(!model.sawEnd || isAsking)
        }
        .controlSize(.large)
        .frame(minHeight: 44)
    }

    private var isAsking: Bool { if case .system = model.phase { return true } else { return false } }

    private func hint(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 12))
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A script's contents, read when "Show" is pressed and not before.
private struct ScriptText {
    let name: String
    var lines: [String] = []
    var problem: String?

    static func isFile(_ path: String) -> Bool { ClaudeHooks.isRegularFile(path) }

    init(_ path: String) {
        name = ApprovalText.flatten((path as NSString).lastPathComponent)
        guard let handle = FileHandle(forReadingAtPath: path),
              let data = try? handle.read(upToCount: ApprovalDetails.scriptLimit + 1) else {
            problem = "Keynod can\u{2019}t read this file."
            return
        }
        guard let lines = ApprovalDetails.scriptLines(data.prefix(ApprovalDetails.scriptLimit)) else {
            problem = "This is a program, not text."
            return
        }
        self.lines = lines
        if data.count > ApprovalDetails.scriptLimit {
            problem = "Only the first \(ApprovalDetails.scriptLimit / 1024) KB are shown."
        }
    }
}

/// The system's Touch ID control. The context must be paired with it before the policy is evaluated,
/// or the system shows its own dialog; so `ready` runs once the control is in a window.
private struct TouchIDControl: NSViewRepresentable {
    let context: LAContext
    let ready: () -> Void

    func makeNSView(context _: Context) -> Host { Host(context, ready: ready) }
    func updateNSView(_ view: Host, context _: Context) {}

    final class Host: NSView {
        private var ready: (() -> Void)?

        init(_ context: LAContext, ready: @escaping () -> Void) {
            self.ready = ready
            super.init(frame: NSRect(x: 0, y: 0, width: 40, height: 40))
            let control = LAAuthenticationView(context: context, controlSize: .regular)
            control.translatesAutoresizingMaskIntoConstraints = false
            addSubview(control)
            NSLayoutConstraint.activate([
                control.centerXAnchor.constraint(equalTo: centerXAnchor),
                control.centerYAnchor.constraint(equalTo: centerYAnchor),
            ])
        }

        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, let ready else { return }
            self.ready = nil
            DispatchQueue.main.async(execute: ready)
        }
    }
}
