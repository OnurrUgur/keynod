import SwiftUI

struct RequestsView: View {
    @EnvironmentObject private var model: PhoneModel
    @State private var unpairing: PairedMac?
    @State private var addingMac = false
    @State private var highlighted: PhoneModel.RequestKey?

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if let mac = model.macs.first, !model.hasSeveralMacs {
                            Text("Paired with \(mac.name.visibleText)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        notices
                        // With several Macs a request comes before their switches: it is what brought you here.
                        if !model.hasSeveralMacs { macControls }
                        if model.requests.isEmpty {
                            ContentUnavailableView(
                                "Nothing to approve",
                                systemImage: "checkmark.shield",
                                description: Text("When \(model.hasSeveralMacs ? "a" : "your") Mac asks for a secret or a coding agent needs approval, it shows up here and as a notification."))
                                .containerRelativeFrame(.vertical) { height, _ in height * 0.5 }
                        } else {
                            ForEach(model.requests) { item in
                                Group {
                                    if item.request.isQuestion {
                                        QuestionCard(item: item,
                                                     isBusy: model.busy.contains(item.id),
                                                     isHighlighted: highlighted == item.id,
                                                     approve: { Task { await model.approve(item.id) } },
                                                     deny: { Task { await model.deny(item.id) } },
                                                     answer: { choice, text in
                                                         Task { await model.answer(item.id, choice: choice, text: text) }
                                                     })
                                    } else {
                                        RequestCard(item: item,
                                                    isBusy: model.busy.contains(item.id),
                                                    isHighlighted: highlighted == item.id,
                                                    approve: { Task { await model.approve(item.id) } },
                                                    deny: { Task { await model.deny(item.id) } })
                                    }
                                }
                                .environment(\.askingMac, askingMac(item))
                                .id(item.id)
                            }
                        }
                        if model.hasSeveralMacs { macControls }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 24)
                }
                .scrollDismissesKeyboard(.interactively)
                .refreshable { await model.refresh() }
                .onAppear { scrollToFocus(proxy) }
                .onChange(of: model.focusedRequest) { scrollToFocus(proxy) }
                .onChange(of: model.requests) { scrollToFocus(proxy) }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Keynod")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    moreMenu
                }
            }
            .confirmationDialog("Unpair from \(unpairing?.name.visibleText ?? "Mac")?",
                                isPresented: Binding(get: { unpairing != nil }, set: { if !$0 { unpairing = nil } }),
                                titleVisibility: .visible, presenting: unpairing) { mac in
                Button("Unpair", role: .destructive) { Task { await model.unpair(mac) } }
            } message: { _ in
                Text("This iPhone will stop approving its requests. To finish, also unpair it in Keynod Settings on that Mac."
                     + (model.hasSeveralMacs ? " Your other Macs stay paired." : ""))
            }
            .sheet(isPresented: $addingMac, onDismiss: { model.cancelPairing() }) { PairView(isAddingMac: true) }
            .overlay(alignment: .bottom) {
                if let text = model.banner { BannerView(text: text) }
            }
            .animation(.snappy, value: model.banner)
            .onChange(of: model.banner) { _, text in
                if let text { AccessibilityNotification.Announcement(text).post() }
            }
        }
    }

    private var moreMenu: some View {
        Menu {
            Button("Pair Another Mac…", systemImage: "plus") {
                model.resetPairing()
                addingMac = true
            }
            ForEach(model.macs) { mac in
                Button("Unpair from \(mac.name.visibleText)…", role: .destructive) { unpairing = mac }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel("More")
    }

    @ViewBuilder private var macControls: some View {
        ForEach(model.macs) { mac in
            let state = model.state(of: mac)
            VStack(alignment: .leading, spacing: 10) {
                if model.hasSeveralMacs {
                    Text(verbatim: mac.name.visibleText)
                        .font(.title3.weight(.semibold))
                        .padding(.top, 8)
                        .accessibilityAddTraits(.isHeader)
                }
                RemoteModeCard(mode: state.mode, isChanging: state.modeChanging,
                               macName: model.hasSeveralMacs ? mac.name.visibleText : nil) { on in
                    Task { await model.setRemote(on, for: mac) }
                }
                MacCommandsRow(isSending: state.commandSending, awakeUntil: state.awake?.activeUntil()) { action in
                    Task { await model.sendCommand(action, to: mac) }
                }
            }
        }
    }

    private func askingMac(_ item: PhoneModel.PendingRequest) -> AskingMac {
        AskingMac(name: PairedMacs.label(item.request, from: item.mac).visibleText, isOneOfSeveral: model.hasSeveralMacs)
    }

    @ViewBuilder private var notices: some View {
        if !model.notificationsAllowed {
            Notice(symbol: "bell.slash",
                   text: "Notifications are off, so Keynod can't alert you when your Mac asks.",
                   button: "Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
        }
        if let problem = model.notificationProblem {
            Notice(symbol: "exclamationmark.triangle", text: problem, button: "Try Again") {
                Task { await model.ensureSubscriptions() }
            }
        }
        if let problem = model.syncProblem {
            Notice(symbol: "icloud.slash", text: problem)
        }
    }

    private func scrollToFocus(_ proxy: ScrollViewProxy) {
        guard let id = model.focusedRequest, model.requests.contains(where: { $0.id == id }) else { return }
        model.focusedRequest = nil
        highlighted = id
        withAnimation { proxy.scrollTo(id, anchor: .top) }
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            if highlighted == id { highlighted = nil }
        }
    }
}

/// The paired Mac a card's request came from.
struct AskingMac {
    var name = ""
    /// Approving the right command on the wrong Mac is the risk then, so its name leads the card.
    var isOneOfSeveral = false
}

private struct AskingMacKey: EnvironmentKey {
    static let defaultValue = AskingMac()
}

extension EnvironmentValues {
    var askingMac: AskingMac {
        get { self[AskingMacKey.self] }
        set { self[AskingMacKey.self] = newValue }
    }
}

/// The first line of a card while several Macs are paired.
struct AskingMacLine: View {
    @Environment(\.askingMac) private var mac

    var body: some View {
        if mac.isOneOfSeveral {
            Label { Text(verbatim: mac.name) } icon: { Image(systemName: "desktopcomputer") }
                .font(.headline)
                .accessibilityLabel(Text(verbatim: "From \(mac.name)"))
        }
    }
}

private struct RemoteModeCard: View {
    let mode: LinkMode?
    let isChanging: Bool
    /// Said instead of "your Mac" while several are paired.
    let macName: String?
    let change: (Bool) -> Void

    private var isOn: Bool { mode?.remote ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(get: { isOn }, set: change)) {
                Label("Remote mode", systemImage: "iphone.radiowaves.left.and.right")
                    .font(.headline)
            }
            .disabled(isChanging)
            Text(isOn
                 ? "\(macName ?? "Your Mac") sends requests only here; Touch ID on the Mac stays quiet."
                 : "\(macName ?? "Your Mac") asks with Touch ID. Turn this on when you step away.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let mode {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    let when = min(mode.at, context.date).formatted(.relative(presentation: .named))
                    Text("Changed on \(mode.by == "mac" ? "Mac" : "iPhone") · \(when)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .keynodCard()
    }
}

private struct MacCommandsRow: View {
    let isSending: Bool
    let awakeUntil: Date?
    let send: (String) -> Void
    @State private var confirmSleep = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Label("Mac", systemImage: "desktopcomputer")
                    .font(.headline)
                Spacer(minLength: 8)
                Button { send("lock") } label: {
                    Label("Lock", systemImage: "lock")
                }
                Button { confirmSleep = true } label: {
                    Label("Sleep", systemImage: "moon.zzz")
                }
            }
            if let awakeUntil {
                Button { send("awake-off") } label: {
                    Label("Awake until \(LinkAwake.clock(awakeUntil))", systemImage: "moon.fill")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button { send("awake-on") } label: {
                    Label("Keep awake overnight", systemImage: "moon")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .buttonStyle(.bordered)
        .disabled(isSending)
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .keynodCard()
        .confirmationDialog("Put Mac to sleep?", isPresented: $confirmSleep, titleVisibility: .visible) {
            Button("Sleep", role: .destructive) { send("sleep") }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Running tasks and agent sessions will pause.")
        }
    }
}

private struct RequestCard: View {
    let item: PhoneModel.PendingRequest
    let isBusy: Bool
    let isHighlighted: Bool
    let approve: () -> Void
    let deny: () -> Void
    @Environment(\.askingMac) private var mac

    private var request: LinkRequest { item.request }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AskingMacLine()
            HStack {
                KindBadge(kind: request.kind)
                Spacer()
                TimeLeft(expires: request.expires)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: request.who.visibleText)
                    .font(.title3.weight(.semibold))
                Text(verbatim: request.command.visibleText)
                    .font(.system(.subheadline, design: .monospaced))
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                DetailRow(symbol: "folder", text: request.cwd.visibleText)
                if request.items.isEmpty {
                    if !request.summary.isEmpty {
                        DetailRow(symbol: summarySymbol, text: request.summary.visibleText)
                    }
                } else {
                    ForEach(request.items, id: \.field) { secretItem in
                        DetailRow(symbol: "key", text: "\(secretItem.secret.visibleText) · \(secretItem.label.visibleText)")
                    }
                }
            }
            if !mac.isOneOfSeveral {
                Text(verbatim: "from \(mac.name)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            actions
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .keynodCard()
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color.accentColor, lineWidth: isHighlighted ? 2 : 0)
        )
        .animation(.default, value: isHighlighted)
    }

    private var summarySymbol: String {
        switch request.kind {
        case "create": return "plus.circle"
        case "delete": return "trash"
        case "allow": return "checkmark.shield"
        default: return "key"
        }
    }

    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                denyButton
                approveButton
            }
            VStack(spacing: 10) {
                approveButton
                denyButton
            }
        }
        .controlSize(.large)
        .disabled(isBusy)
    }

    private var approveButton: some View {
        Button(action: approve) {
            Group {
                if isBusy {
                    ProgressView()
                } else {
                    let name = PhoneModel.biometryName
                    Label("Approve with \(name)", systemImage: name == "Touch ID" ? "touchid" : "faceid")
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)
    }

    private var denyButton: some View {
        Button(role: .destructive, action: deny) {
            Text("Deny")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .tint(.red)
    }
}

struct KindBadge: View {
    let kind: String

    private var style: (title: String, symbol: String, tint: Color) {
        switch kind {
        case "run": return ("Run", "terminal", .blue)
        case "inject": return ("Inject", "square.and.arrow.down", .indigo)
        case "get": return ("Get", "eye", .orange)
        case "create": return ("New secret", "plus.circle", .green)
        case "delete": return ("Delete secret", "trash", .red)
        case "allow": return ("Allow mapping", "checkmark.shield", .teal)
        case "permission": return ("Permission", "lock.shield", .orange)
        case "reply": return ("Reply", "bubble.left.and.bubble.right", .purple)
        case "decide": return ("Decision", "questionmark.bubble", .blue)
        case "code": return ("Code", "number.square", .pink)
        default: return (kind.visibleText.capitalized, "questionmark.circle", .gray)
        }
    }

    var body: some View {
        Label(style.title, systemImage: style.symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(style.tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(style.tint.opacity(0.15), in: Capsule())
    }
}

struct TimeLeft: View {
    let expires: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            let seconds = expires.timeIntervalSince(context.date)
            Label(text(seconds), systemImage: "clock")
                .font(.caption.weight(.medium))
                .foregroundStyle(seconds < 120 ? Color.orange : Color.secondary)
        }
    }

    private func text(_ seconds: TimeInterval) -> String {
        if seconds <= 0 { return "Expired" }
        if seconds < 60 { return "Less than 1 min left" }
        return "\(Int(seconds / 60)) min left"
    }
}

struct DetailRow: View {
    let symbol: String
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(.secondary)
                .frame(width: 20)
                .accessibilityHidden(true)
            Text(verbatim: text)
                .font(.subheadline)
        }
    }
}

private struct Notice: View {
    let symbol: String
    let text: String
    var button: String?
    var action: () -> Void = {}

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .foregroundStyle(.orange)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: text)
                    .font(.subheadline)
                if let button {
                    Button(button, action: action)
                        .font(.subheadline.weight(.semibold))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct BannerView: View {
    let text: String
    var isError = false

    var body: some View {
        Text(verbatim: text)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(isError ? Color.red : Color.primary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

extension View {
    func keynodCard() -> some View {
        background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}
