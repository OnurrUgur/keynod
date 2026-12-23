import AppKit
import SwiftUI

/// `keynod allow` for a mapping the Touch ID text can't name in full: Keynod's own window lists every
/// variable and the field it gets. "Allow…" can be pressed once the end of the list has been on screen,
/// and Touch ID then confirms it. Closing the window or Cancel is a no.
///
/// Used from the CLI server's threads; everything happens on the main one.
final class MapReviewWindow {
    private var controller: MapReviewController?
    private var closed = false

    /// Opens the window. `decide` gets the answer once, on the main thread, unless `close()` came first.
    init(_ review: MapReview, decide: @escaping (Bool) -> Void) {
        DispatchQueue.main.async {
            // The request may have ended before the window could open.
            guard !self.closed else { return }
            MainActor.assumeIsolated {
                let controller = MapReviewController(review, decide: decide)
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
private final class MapReviewController: NSObject, NSWindowDelegate {
    private let review: MapReview
    private let state = MapReviewState()
    private var decide: ((Bool) -> Void)?
    private var window: NSWindow?

    init(_ review: MapReview, decide: @escaping (Bool) -> Void) {
        self.review = review
        self.decide = decide
    }

    func open() {
        let view = MapReviewView(review: review, state: state,
                                 allow: { [weak self] in
                                     self?.state.confirming = true
                                     self?.answer(true)
                                 },
                                 cancel: { [weak self] in self?.answer(false) })
        let height = min(max(CGFloat(review.rows.count) * MapReviewView.rowHeight + 250, 360), 720)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: height),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Allow Project Mapping"
        window.isReleasedWhenClosed = false
        window.backgroundColor = Theme.nsBackground
        window.contentMinSize = NSSize(width: 520, height: 320)
        window.contentView = NSHostingView(rootView: view)
        window.delegate = self
        // It asks for a decision, so it stays above the terminal that asked.
        window.level = .floating
        window.center()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        decide = nil
        window?.close()
        window = nil
    }

    private func answer(_ allowed: Bool) {
        let decide = self.decide
        self.decide = nil
        decide?(allowed)
    }

    func windowWillClose(_ notification: Notification) { answer(false) }
}

private final class MapReviewState: ObservableObject {
    /// "Allow…" was pressed; Touch ID is asking.
    @Published var confirming = false
}

private struct MapReviewView: View {
    static let rowHeight: CGFloat = 34

    let review: MapReview
    @ObservedObject var state: MapReviewState
    var allow: () -> Void
    var cancel: () -> Void
    /// The last line has been on screen.
    @State private var sawEnd = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Let this project ask for \(review.rows.count) variables?")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Theme.text)
                    .accessibilityAddTraits(.isHeader)
                Text(verbatim: review.file)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Theme.text)
                    .textSelection(.enabled)
                Text(verbatim: "Asked by \(review.who). Every keynod run still asks you first, but its dialog can then say how many "
                     + "of these keys it uses without naming each one. A change to the file needs a new keynod allow.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
            columns("Variable", "Secret", "Field")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Theme.textTertiary)
                .padding(.horizontal, 20)
                .padding(.bottom, 6)
            line
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(review.rows) { row in
                        MapReviewRow(row: row)
                            .onAppear { if row.id == review.rows.last?.id { sawEnd = true } }
                        line.padding(.leading, 20)
                    }
                }
            }
            line
            HStack(spacing: 10) {
                if !sawEnd {
                    Text("Scroll to the end to allow it.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                }
                Spacer()
                Button("Cancel", action: cancel)
                    .keyboardShortcut(.cancelAction)
                Button(state.confirming ? "Waiting for Touch ID\u{2026}" : "Allow\u{2026}", action: allow)
                    .disabled(!sawEnd || state.confirming)
            }
            .controlSize(.large)
            .padding(16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.bg)
    }

    private var line: some View { Rectangle().fill(Theme.border).frame(height: 1) }

    private func columns(_ name: String, _ secret: String, _ field: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(name).frame(maxWidth: .infinity, alignment: .leading)
            Text(secret).frame(maxWidth: .infinity, alignment: .leading)
            Text(field).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct MapReviewRow: View {
    let row: MapReview.Row

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: row.name).font(.system(size: 12, design: .monospaced))
                if row.isFile { note("as a temporary file") }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let hit = row.hit {
                Text(verbatim: ApprovalText.flatten(hit.secret))
                    .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: ApprovalText.flatten(hit.label))
                    if !hit.concealed { note("plain, not a secret") }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: row.ref)
                    Text("Matches nothing in the Vault right now")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.yellow)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)
            }
        }
        .font(.system(size: 12.5))
        .foregroundStyle(Theme.text)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .frame(minHeight: MapReviewView.rowHeight)
        .accessibilityElement(children: .combine)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(Theme.textSecondary)
    }
}
