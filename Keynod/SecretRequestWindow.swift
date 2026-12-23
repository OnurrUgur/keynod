import AppKit
import SwiftUI

/// The window for a key an agent asks for (`SecretRequest`): who asks and why, a masked field that is
/// never filled in, "Add to Vault…" (Touch ID then confirms it) and Decline. Closing it declines.
///
/// It comes to the front without taking the keyboard, so nothing typed elsewhere lands in the field.
///
/// Used from the CLI server's threads; everything on screen happens on the main one.
final class SecretRequestWindow {
    enum Action {
        case add(Data)
        case decline
    }

    private let lock = NSLock()
    private let ready = DispatchSemaphore(value: 0)
    private var actions: [Action] = []
    private var controller: SecretRequestController?
    private var closed = false

    init(_ request: SecretRequest, who: String, folder: String) {
        DispatchQueue.main.async {
            // The request may have ended before the window could open.
            guard !self.closed else { return }
            MainActor.assumeIsolated {
                let controller = SecretRequestController(request, askedBy: SecretRequest.askedBy(who, folder: folder)) { [weak self] in
                    self?.add($0)
                }
                self.controller = controller
                controller.open()
            }
        }
    }

    private func add(_ action: Action) {
        lock.withLock { actions.append(action) }
        ready.signal()
    }

    /// Decline was pressed (or the window closed) and `next` hasn't returned it yet.
    var isDeclined: Bool {
        lock.withLock { actions.contains { if case .decline = $0 { return true } else { return false } } }
    }

    /// What the user did, waiting for it at most this long.
    func next(within seconds: TimeInterval) -> Action? {
        guard ready.wait(timeout: .now() + seconds) == .success else { return nil }
        return lock.withLock { actions.isEmpty ? nil : actions.removeFirst() }
    }

    /// The key wasn't added: says why, and lets the user try again or decline.
    func tryAgain(_ message: String) {
        DispatchQueue.main.async { MainActor.assumeIsolated { self.controller?.tryAgain(message) } }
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
private final class SecretRequestController: NSObject, NSWindowDelegate {
    private let request: SecretRequest
    private let askedBy: String
    private let state = SecretRequestState()
    private var act: ((SecretRequestWindow.Action) -> Void)?
    private var window: NSWindow?

    init(_ request: SecretRequest, askedBy: String, act: @escaping (SecretRequestWindow.Action) -> Void) {
        self.request = request
        self.askedBy = askedBy
        self.act = act
    }

    func open() {
        let view = SecretRequestView(request: request, askedBy: askedBy, state: state,
                                     add: { [weak self] in self?.add() },
                                     decline: { [weak self] in self?.decline() })
        let host = NSHostingView(rootView: view)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = DevMode.isOn ? "Keynod Development Build" : "Keynod"
        window.isReleasedWhenClosed = false
        window.backgroundColor = Theme.nsBackground
        window.contentView = host
        window.delegate = self
        // Above the terminal that asked and the browser the key is copied from, on their space.
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.center()
        self.window = window
        window.orderFrontRegardless()
    }

    func tryAgain(_ message: String) {
        state.problem = message
        state.confirming = false
    }

    func close() {
        act = nil
        state.typed = ""
        window?.close()
        window = nil
    }

    private func add() {
        guard !state.confirming else { return }
        do {
            let value = try SecretRequest.value(typed: state.typed)
            state.problem = nil
            state.confirming = true
            act?(.add(value))
        } catch {
            state.problem = "\(error)"
        }
    }

    private func decline() {
        let act = self.act
        self.act = nil
        act?(.decline)
    }

    func windowWillClose(_ notification: Notification) { decline() }
}

@MainActor
private final class SecretRequestState: ObservableObject {
    @Published var typed = ""
    /// "Add to Vault…" was pressed; Touch ID is asking.
    @Published var confirming = false
    @Published var problem: String?
}

private struct SecretRequestView: View {
    let request: SecretRequest
    let askedBy: String
    @ObservedObject var state: SecretRequestState
    var add: () -> Void
    var decline: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: request.headline)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: askedBy)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .textSelection(.enabled)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: request.reason == nil ? SecretRequest.noReason : SecretRequest.reasonLabel)
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.textSecondary)
                if let reason = request.reason {
                    Text(verbatim: "\u{201C}\(reason)\u{201D}")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.text)
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(verbatim: request.field)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Theme.text)
                SecureField("Paste it here", text: $state.typed)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 13))
                    .disabled(state.confirming)
                    .onSubmit(add)
                    .accessibilityLabel(Text(verbatim: request.reference))
                if let problem = state.problem {
                    Text(verbatim: problem)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.yellow)
                }
            }
            Text(verbatim: SecretRequest.promise)
                .font(.system(size: 12))
                .foregroundStyle(Theme.textSecondary)
            Label { Text(verbatim: SecretRequest.warning) } icon: { Image(systemName: "hand.raised.fill") }
                .font(.system(size: 12))
                .foregroundStyle(Theme.text)
            HStack(spacing: 10) {
                Spacer()
                Button("Decline", action: decline)
                    .keyboardShortcut(.cancelAction)
                Button(state.confirming ? "Waiting for Touch ID\u{2026}" : "Add to Vault\u{2026}", action: add)
                    .disabled(state.typed.isEmpty || state.confirming)
            }
            .controlSize(.large)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 460, alignment: .leading)
        .background(Theme.bg)
    }
}
