import AppKit
import SwiftUI

/// Why one of Keynod's own approval windows closed without an answer.
struct ScreenLockedError: Error, CustomStringConvertible {
    var description: String { "not approved: the Mac's screen is locked" }
}

/// A window that asks for something. A panel that doesn't activate Keynod: only that shows above a
/// terminal in full screen while Keynod is in the Dock, and it takes the keyboard without switching
/// the user to the space where Keynod's other windows are.
final class RequestPanel: NSPanel {
    /// Without a `size` the window is as large as its content, which must be short.
    init<Content: View>(title: String, size: NSSize? = nil, minSize: NSSize = .zero, content: Content) {
        let room = (NSScreen.main?.visibleFrame.height ?? 800) - 60
        let host = NSHostingView(rootView: content)
        let first = size.map { NSSize(width: $0.width, height: min($0.height, room)) } ?? host.fittingSize
        super.init(contentRect: NSRect(origin: .zero, size: first),
                   styleMask: [.titled, .closable, .nonactivatingPanel], backing: .buffered, defer: false)
        self.title = title
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        backgroundColor = Theme.nsBackground
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        if size != nil {
            styleMask.insert(.resizable)
            contentMinSize = minSize
            // The window keeps its size and the request scrolls; else it grows with the text, past the screen.
            host.sizingOptions = []
        }
        contentView = host
    }

    override var canBecomeKey: Bool { true }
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
        window.center()
        show()
    }

    func closed(_ window: NSWindow) {
        guard self.window === window else { return }
        self.window = nil
        onLock = nil
        isWaiting = false
    }

    /// Brings the window in front (it is on every space).
    func show() {
        guard let window else { return }
        NSApp.unhideWithoutActivation()
        window.orderFrontRegardless()
        window.makeKey()
    }

    private static var isScreenLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
    }
}
