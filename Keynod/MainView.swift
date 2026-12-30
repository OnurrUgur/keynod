import AppKit
import Carbon.HIToolbox
import SwiftUI
import UniformTypeIdentifiers

enum MainSection: String, CaseIterable, Identifiable {
    case vault, approvals, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .vault: "Vault"
        case .approvals: "Recent Approvals"
        case .settings: "Settings"
        }
    }

    var symbol: String {
        switch self {
        case .vault: "lock.shield"
        case .approvals: "clock.arrow.circlepath"
        case .settings: "gearshape"
        }
    }
}

enum MainWindow {
    static let defaultSize = CGSize(width: 880, height: 660)
    static let minSize = CGSize(width: 720, height: 480)
    static let topBarHeight: CGFloat = 34
    static let trafficLights: CGFloat = 78
}

final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var section: MainSection = .vault
    @Published var selection: UUID?
    @Published var editorFocusToken = 0
    @Published var vaultQuery = ""
    @Published var vaultSearchToken = 0
    @Published var focusField: UUID?
    var focusTitle = false
    weak var window: NSWindow?
    private var keyMonitor: Any?

    private init() {}

    func delete(_ id: UUID) {
        let store = Store.shared
        guard let secret = store.secret(id), confirmDeleteSecret(secret) else { return }
        if selection == id {
            let order = store.secrets.map(\.id)
            if let i = order.firstIndex(of: id) {
                selection = order.indices.contains(i + 1) ? order[i + 1] : (i > 0 ? order[i - 1] : nil)
            }
        }
        store.delete(id)
    }

    private func confirmDeleteSecret(_ secret: Secret) -> Bool {
        let alert = NSAlert()
        alert.messageText = "Delete \u{201C}\(secret.title)\u{201D}?"
        alert.informativeText = "Concealed values will be permanently removed from the Keychain."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    var visibleSelection: UUID? {
        guard section == .vault, let id = selection, Store.shared.secret(id) != nil else { return nil }
        return id
    }

    func dropBlankSelection() {
        guard let id = selection, let secret = Store.shared.secret(id), secret.isBlank else { return }
        selection = nil
        Store.shared.delete(id)
    }

    func newSecret(_ template: SecretTemplate = .apiKey) {
        guard let secret = try? Store.shared.addSecret(title: template.title, fields: template.makeFields()) else { return }
        section = .vault
        focusTitle = true
        selection = secret.id
        editorFocusToken += 1
    }

    func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === window, !(window?.firstResponder is NSTextView) else { return event }
            let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if Int(event.keyCode) == kVK_Escape, modifiers.isEmpty, section != .vault {
                section = .vault
                return nil
            }
            return event
        }
    }
}

struct SectionTitle: View {
    let section: MainSection

    var body: some View {
        Text(section.title)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(Theme.text)
            .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Top bar

private struct TopBar: View {
    @ObservedObject var app = AppModel.shared
    @State private var remote = PhoneLink.shared.isRemote
    @State private var paired = PhoneLink.shared.isPaired

    var body: some View {
        HStack(spacing: 6) {
            if app.section != .vault {
                BackButton { app.section = .vault }
            }
            Spacer(minLength: 8)
            if paired {
                RemotePillButton(isOn: remote) { PhoneLink.shared.setRemote(!remote) }
            }
            StayAwakeTopBarButton()
            TopBarButton(section: .approvals, active: app.section == .approvals) {
                app.section = app.section == .approvals ? .vault : .approvals
            }
            TopBarButton(section: .settings, active: app.section == .settings) {
                app.section = app.section == .settings ? .vault : .settings
            }
        }
        .padding(.leading, MainWindow.trafficLights)
        .padding(.trailing, 14)
        .frame(height: MainWindow.topBarHeight)
        .onReceive(NotificationCenter.default.publisher(for: PhoneLink.didChange)) { _ in
            paired = PhoneLink.shared.isPaired
            remote = PhoneLink.shared.isRemote
        }
    }
}

private struct RemotePillButton: View {
    let isOn: Bool
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: isOn ? "iphone.radiowaves.left.and.right" : "iphone")
                    .font(.system(size: 11.5))
                Text(isOn ? "Remote On" : "Remote Off")
                    .font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(isOn ? Theme.accent : (hovering ? Theme.text : Theme.textSecondary))
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(isOn ? Theme.accent.opacity(0.12) : (hovering ? Theme.hover : .clear),
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(isOn ? "Remote mode on: requests go to your iPhone" : "Remote mode off: requests use Touch ID on this Mac")
    }
}

private struct BackButton: View {
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left")
                    .font(.system(size: 10, weight: .semibold))
                Text("Vault")
                    .font(.system(size: 13))
            }
            .foregroundStyle(hovering ? Theme.text : Theme.textSecondary)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(hovering ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Back to Vault (Esc)")
    }
}

private struct TopBarButton: View {
    let section: MainSection
    let active: Bool
    var action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: section.symbol)
                .font(.system(size: 13))
                .foregroundStyle(active ? Theme.accent : (hovering ? Theme.text : Theme.textSecondary))
                .frame(width: 26, height: 24)
                .background(hovering || active ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(section.title)
        .accessibilityLabel(section.title)
    }
}

private struct StayAwakeTopBarButton: View {
    @ObservedObject private var awake = StayAwake.shared
    @State private var hovering = false
    @State private var isOpen = false

    static let variant = (try? String(contentsOfFile: "/tmp/keynod-try/variant", encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "a"
    private var panel: some View { AwakePanel().padding(14).frame(width: 300) }
    var body: some View {
        switch Self.variant {
        case "3": moon.popover(isPresented: $isOpen, arrowEdge: .bottom) { VStack { Text("Mini"); Button(awake.session == nil ? "Start" : "Stop") { if awake.session == nil { try? awake.begin(.length(3600), allowsBattery: false) } else { awake.turnOff() } } }.padding().frame(width: 300) }
        case "4": HStack(spacing: 0) { Color.clear.frame(width: 1, height: 24).accessibilityElement().accessibilityLabel("Panel").popover(isPresented: $isOpen, arrowEdge: .bottom) { panel }; moon }
        case "6": moon.accessibilityElement(children: .ignore).accessibilityLabel("Keep Mac Awake").accessibilityAddTraits(.isButton).accessibilityAction { isOpen.toggle() }.popover(isPresented: $isOpen, arrowEdge: .bottom) { panel }
        case "7": moon.popover(isPresented: $isOpen, arrowEdge: .bottom) { panel }.id("moon").transaction { $0.animation = nil }
        case "c": moon.background { Color.clear.popover(isPresented: $isOpen, arrowEdge: .bottom) { panel } }
        case "f": HStack { moon }.accessibilityElement(children: .contain).popover(isPresented: $isOpen, arrowEdge: .bottom) { panel }
        default: moon.popover(isPresented: $isOpen, arrowEdge: .bottom) { panel }
        }
    }
    private var moon: some View {
        let status = awake.status
        return
        Button { isOpen.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: awake.isShownOn ? "moon.fill" : "moon")
                    .font(.system(size: 13))
                if let status, Self.variant != "1" {
                    Text(status)
                        .font(.system(size: 12))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(awake.isShownOn || status != nil || isOpen ? Theme.accent : (hovering ? Theme.text : Theme.textSecondary))
            .padding(.horizontal, status == nil ? 0 : 7)
            .frame(width: status == nil ? 26 : nil, height: 24)
            .fixedSize()
            .background(hovering || isOpen ? Theme.hover : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Keep Mac Awake")
        .accessibilityLabel("Keep Mac Awake")
        .accessibilityValue(Self.variant == "2" ? "same" : awake.spokenStatus)
        .onAppear { awake.lookElsewhere() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in awake.lookElsewhere() }
    }
}

// MARK: - Window content

struct MainView: View {
    @ObservedObject var store = Store.shared
    @ObservedObject var app = AppModel.shared
    @ObservedObject private var updates=KeynodUpdateController.shared
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            TopBar().disabled(store.updateInProgress)
            Rectangle().fill(Theme.border).frame(height: 1)
            if let message = store.updateInProgress
                ? (updates.statusMessage ?? "Vault changes and new approvals are paused.")
                : (store.loadProblem ?? store.sealProblem ?? store.saveProblem ?? store.editProblem) {
                HStack {
                    Text(message).font(.caption).foregroundStyle(.orange)
                    Spacer()
                    if updates.canCancel {
                        Button("Cancel Update"){updates.cancel()}
                    }
                }
                .frame(maxWidth:.infinity,alignment:.leading).padding(8)
                .background(Theme.elevated)
            }
            Group {
                switch app.section {
                case .vault: VaultView()
                case .approvals: ApprovalsSectionView()
                case .settings: SettingsSectionView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .disabled(store.updateInProgress || (store.editBlocked && app.section == .vault))
        }
        .background(Theme.bg)
        .ignoresSafeArea()
        .frame(minWidth: MainWindow.minSize.width, minHeight: MainWindow.minSize.height)
        .onAppear { app.installKeyMonitor() }
        .onChange(of: app.selection) { old, _ in
            if let old, store.secret(old)?.isBlank == true { store.delete(old) }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { !store.editBlocked && app.handleDrop($0) }
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Theme.accent, lineWidth: 2)
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
    }
}

/// No normal vault view or secret metadata in a recovery-sealed process.
struct KeynodRecoveryView: View {
    @ObservedObject private var updates=KeynodUpdateController.shared
    let openVault:@MainActor ()->Void
    var body:some View {
        VStack(alignment:.leading,spacing:16) {
            Label("An update was not finished",systemImage:"lock.shield")
                .font(.title2).bold()
            Text(updates.recoveryMessage).fixedSize(horizontal:false,vertical:true)
            Text("Updates stay off until this is finished. If you downloaded Keynod again, choose Verify and Finish.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Spacer()
            HStack {
                SwiftUI.Link("Download Keynod",destination:KeynodUpdateController.releases)
                Spacer()
                if updates.recoveryCompleted {
                    Button("Quit"){NSApp.terminate(nil)}.keyboardShortcut(.defaultAction)
                }else{
                    Button("Verify and Finish…"){Task { @MainActor in await updates.finishRecovery() }}.disabled(!updates.mayRecover)
                    Button("Open Vault…"){Task { @MainActor in await updates.openVault(openVault) }}.keyboardShortcut(.defaultAction).disabled(!updates.mayRecover)
                }
            }.disabled(updates.recoveryBusy)
        }.padding(24).frame(width:520,height:260)
    }
}
