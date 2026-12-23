import AppKit

/// Why one of Keynod's own approval windows closed without an answer.
struct ScreenLockedError: Error, CustomStringConvertible {
    var description: String { "not approved: the Mac's screen is locked" }
}

/// The window that waits for a decision (`ApprovalWindow` or `MapReviewWindow`; one at a time). It opens
/// in front, the menu bar popover can bring it back, and it closes when the screen locks, so a request
/// can't wait where nobody sees it and hold up the next one.
@MainActor
final class RequestWindows: ObservableObject {
    static let shared = RequestWindows()

    @Published private(set) var isWaiting = false
    private var window: NSWindow?
    private var onLock: (() -> Void)?

    private init() {
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.onLock?() } }
    }

    /// Shows `window` until `closed`. `onLock` runs when the screen locks, or at once when it is locked already.
    func open(_ window: NSWindow, onLock: @escaping () -> Void) {
        guard !Self.isScreenLocked else { return onLock() }
        self.window = window
        self.onLock = onLock
        isWaiting = true
        // It asks for a decision: above the terminal that asked, on its space, also a full-screen one.
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.center()
        show()
    }

    func closed(_ window: NSWindow) {
        guard self.window === window else { return }
        self.window = nil
        onLock = nil
        isWaiting = false
    }

    /// Brings the window in front, on the space in use.
    func show() {
        guard let window else { return }
        if window.isVisible, !window.isOnActiveSpace { window.orderOut(nil) }
        NSApp.unhideWithoutActivation()
        NSApp.activate(ignoringOtherApps: true)
        // In front even when macOS doesn't let the app become active.
        window.orderFrontRegardless()
        window.makeKey()
    }

    private static var isScreenLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }
}
