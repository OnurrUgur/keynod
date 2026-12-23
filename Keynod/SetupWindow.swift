import AppKit
import SwiftUI

/// Set Up Keynod: a checklist from a fresh install to a first `keynod run`, and to an agent
/// that knows about Keynod. It opens by itself until it is closed once, then only from the menu.
/// Every step shows what is true now (see `SetupChecks`); commands are for the user to paste.
@MainActor
final class SetupWindowController: NSObject, NSWindowDelegate {
    static let shared = SetupWindowController()
    private static let closedKey = "setupWindowClosed"

    private var window: NSWindow?
    private var model: SetupModel?
    private var onClose: () -> Void = {}

    var isOpen: Bool { window != nil }

    /// On a Mac where Keynod holds nothing yet. Someone who updates never sees it.
    static var shouldOpenAtLaunch: Bool {
        !UserDefaults.standard.bool(forKey: closedKey) && Store.shared.items.allSatisfy(TestSecret.matches)
    }

    func show(onClose: @escaping () -> Void) {
        self.onClose = onClose
        if window == nil {
            let model = SetupModel()
            let room = (NSScreen.main?.visibleFrame.height ?? 800) - 60
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 600, height: min(700, room)),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            w.title = "Set Up Keynod"
            w.isReleasedWhenClosed = false
            w.backgroundColor = Theme.nsBackground
            w.contentMinSize = NSSize(width: 520, height: 420)
            let host = NSHostingView(rootView: SetupView(model: model, close: { [weak w] in w?.close() }))
            // The window keeps its size and the steps scroll; else it grows to fit them, past the screen.
            host.sizingOptions = []
            w.contentView = host
            w.delegate = self
            w.center()
            window = w
            self.model = model
        }
        model?.refresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Back from the terminal: look again.
    func windowDidBecomeKey(_ notification: Notification) { model?.refresh() }

    func windowWillClose(_ notification: Notification) {
        UserDefaults.standard.set(true, forKey: Self.closedKey)
        window = nil
        model = nil
        onClose()
    }
}

@MainActor
final class SetupModel: ObservableObject {
    @Published private(set) var link = CommandLink.State.missing
    @Published private(set) var onPath = false
    @Published private(set) var tried = false
    @Published private(set) var hasPlugin = false
    @Published private(set) var hasMCPServer = false
    @Published private(set) var hasInstructions = false
    @Published private(set) var linkError: String?
    @Published private(set) var secretError: String?

    let shell = getpwuid(getuid()).flatMap { $0.pointee.pw_shell.map { String(cString: $0) } } ?? "/bin/zsh"
    private let home = NSHomeDirectory()
    private let executable = AppIdentity.realExecutablePath()

    var testSecret: Secret? { Store.shared.items.first(where: TestSecret.matches) }

    /// Where the link is, or will be.
    private var fullLinkPath: String {
        if case .linked(let found) = link { return found }
        return CommandLink.path(name: DevMode.commandName, home: home)
    }

    /// The same, as typed in a terminal.
    var linkPath: String {
        let path = fullLinkPath
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    /// The command to paste: by name once a terminal finds it, else by its path, so the
    /// line works either way.
    var keynod: String { isReady ? DevMode.commandName : linkPath }

    var isLinked: Bool {
        if case .linked = link { return true }
        return false
    }

    var isReady: Bool { isLinked && onPath }

    func refresh() {
        link = CommandLink.state(name: DevMode.commandName, executable: executable, home: home)
        onPath = ShellPath.includes((fullLinkPath as NSString).deletingLastPathComponent, shell: shell, home: home)
        tried = TestSecret.tried(ApprovalHistory.shared.entries, since: testSecret?.createdAt)
        hasPlugin = AgentSetup.hasPlugin(home: home)
        hasMCPServer = AgentSetup.hasMCPServer(home: home)
        hasInstructions = AgentSetup.hasInstructions(home: home)
    }

    func makeLink() {
        do {
            try CommandLink.create(name: DevMode.commandName, executable: executable, home: home)
            linkError = nil
        } catch let problem as CommandLink.Problem {
            linkError = "\(problem)"
        } catch {
            linkError = error.localizedDescription
        }
        refresh()
    }

    func addTestSecret() {
        guard testSecret == nil else { return }
        let field = SecretField(label: TestSecret.fieldLabel, concealed: true)
        do {
            try Store.shared.addSecret(title: "\(TestSecret.title)\nMade by Set Up Keynod. Safe to delete.",
                                       fields: [field], values: [field.id: Data(TestSecret.value().utf8)])
            secretError = nil
        } catch {
            secretError = "Couldn't save it to the Keychain: \(error)."
        }
        refresh()
    }

    func deleteTestSecret() {
        guard let id = testSecret?.id else { return }
        if AppModel.shared.selection == id { AppModel.shared.selection = nil }
        Store.shared.delete(id)
        refresh()
    }
}

struct SetupView: View {
    @ObservedObject var model: SetupModel
    @ObservedObject var store = Store.shared
    let close: () -> Void

    private var ownSecrets: Int { store.items.filter { !TestSecret.matches($0) && !$0.isBlank }.count }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Your agent uses the key. It never sees it.")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(Theme.text)
                            .accessibilityAddTraits(.isHeader)
                        caption("Four steps. The check marks show what is set up on this Mac right now.")
                    }
                    commandStep
                    tryStep
                    keysStep
                    agentStep
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Rectangle().fill(Theme.border).frame(height: 1)
            HStack {
                caption("Keynod stays in the menu bar. Open this again with Set Up Keynod\u{2026} in the Keynod menu.")
                Spacer()
                Button("Done", action: close).keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
        .onReceive(NotificationCenter.default.publisher(for: ApprovalHistory.didChange)) { _ in model.refresh() }
    }

    // MARK: 1. The command

    private var commandStep: some View {
        SetupStep(number: 1, title: "The keynod command", done: model.isReady) {
            switch model.link {
            case .linked:
                caption("Linked at \(model.linkPath).")
                if !model.onPath {
                    caption("Your terminal may not look in that folder yet. Paste this line, then open a new terminal window:")
                    PasteLine(ShellPath.addLine(shell: model.shell))
                }
            case .missing:
                caption("You and your agents use Keynod through a command. This makes a link to it at \(model.linkPath).")
                Button("Create the Link") { model.makeLink() }
            case .otherCopy(let destination):
                caption("\(model.linkPath) leads to another copy of Keynod: \(destination)")
                Button("Point It to This Keynod") { model.makeLink() }
            case .taken:
                caption("There is already a file at \(model.linkPath) that Keynod didn't make, so Keynod leaves it alone. "
                    + "Move it away, then come back here.")
            case .notInApplications:
                caption("Move Keynod to your Applications folder, quit it here and open it from there. "
                    + "A link to where it runs from now would stop working.")
            }
            problem(model.linkError)
        }
    }

    // MARK: 2. Try it

    private var tryStep: some View {
        SetupStep(number: 2, title: "Try it with a test secret", done: model.tried) {
            if model.testSecret != nil {
                caption("Paste this in a terminal. Touch ID names the command and the secret it asks for:")
                PasteLine(TestSecret.command(keynod: model.keynod))
                if model.tried {
                    caption("Approved. The command got the value, and the terminal should show <concealed> in its place.")
                }
                Button("Delete the Test Secret") { model.deleteTestSecret() }
            } else if model.tried {
                caption("Done, and the test secret is deleted.")
                Button("Try Again") { model.addTestSecret() }
            } else {
                caption("Stores a made-up value named \u{201C}\(TestSecret.reference)\u{201D}, so you can see a request "
                    + "before you trust Keynod with a real key. It opens nothing, and you delete it afterwards.")
                Button("Add a Test Secret") { model.addTestSecret() }
                    .disabled(!model.isLinked)
            }
            problem(model.secretError)
        }
    }

    // MARK: 3. Their keys

    private var keysStep: some View {
        SetupStep(number: 3, title: "Add your keys", done: ownSecrets > 0) {
            if ownSecrets > 0 {
                caption("\(ownSecrets) secret\(ownSecrets == 1 ? "" : "s") in the Vault.")
            }
            caption("From a project's folder, move its .env file in with one approval:")
            PasteLine("\(model.keynod) import .env")
            Button("Add One by Hand\u{2026}") {
                (NSApp.delegate as? AppDelegate)?.openMain(section: .vault)
                AppModel.shared.newSecret()
            }
        }
    }

    // MARK: 4. Their agent

    private var agentStep: some View {
        SetupStep(number: 4, title: "Tell your agent",
                  done: model.hasPlugin || model.hasMCPServer || model.hasInstructions) {
            if DevMode.isOn {
                caption("Not in a development build: agents use ~/.local/bin/keynod, your real Keynod.")
            } else {
                caption("Any one of these is enough.")
                option("Claude Code plugin", model.hasPlugin,
                       "Teaches Claude to use your keys without reading them, and brings its prompts to a paired iPhone.")
                PasteLine(AgentSetup.pluginCommands)
                option("MCP server", model.hasMCPServer, "Tools to list secrets by name and run commands with them.")
                PasteLine(AgentSetup.mcpCommand(keynod: model.linkPath))
                option("Codex, Cursor, Gemini and others", model.hasInstructions,
                       "Paste these instructions into AGENTS.md, or the file your agent reads.")
                CopyButton("Copy Instructions", AgentSetup.instructions)
            }
        }
    }

    // MARK: Pieces

    private func option(_ title: String, _ installed: Bool, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.text)
                if installed {
                    Text("Installed").font(.system(size: 11)).foregroundStyle(Theme.accent)
                }
            }
            caption(text)
        }
        .padding(.top, 4)
    }

    private func caption(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 12))
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func problem(_ text: String?) -> some View {
        if let text {
            Text(verbatim: text).font(.system(size: 12)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct SetupStep<Content: View>: View {
    let number: Int
    let title: String
    let done: Bool
    @ViewBuilder let content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(number).circle")
                .font(.system(size: 18))
                .foregroundStyle(done ? Theme.accent : Theme.textTertiary)
                .accessibilityLabel(done ? "Done" : "Step \(number)")
            VStack(alignment: .leading, spacing: 8) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .accessibilityAddTraits(.isHeader)
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A command to paste, with a Copy button. Keynod never runs it.
private struct PasteLine: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(verbatim: text)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Theme.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            CopyButton("Copy", text)
        }
        .padding(10)
        .background(Theme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Theme.border))
    }
}

private struct CopyButton: View {
    let title: String
    let text: String
    @State private var copied = false

    init(_ title: String, _ text: String) {
        self.title = title
        self.text = text
    }

    var body: some View {
        Button(copied ? "Copied" : title) {
            Clipboard.copy(text, concealed: false)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
        }
        .controlSize(.small)
    }
}
