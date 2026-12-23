import SwiftUI

extension ApprovalHistory {
    /// `<data dir>/approvals.json`; a development build keeps its own (see `DevMode`).
    static let shared = ApprovalHistory(url: Store.dataDir.appendingPathComponent("approvals.json"))
}

/// Recent Approvals: what the `keynod` command asked to approve on this Mac, newest first.
struct ApprovalsSectionView: View {
    @State private var entries = ApprovalHistory.shared.entries
    @State private var confirmingClear = false
    @ObservedObject private var repeats = RepeatApprovals.shared
    /// The entry whose "Allow Repeats…" was pressed.
    @State private var repeating: ApprovalRecord?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                SectionTitle(section: .approvals)
                Spacer()
                Button("Clear History\u{2026}") { confirmingClear = true }
                    .disabled(entries.isEmpty)
                    .confirmationDialog("Clear Recent Approvals?", isPresented: $confirmingClear, titleVisibility: .visible) {
                        Button("Clear", role: .destructive) { ApprovalHistory.shared.clear() }
                    } message: {
                        Text("This removes the list from this Mac. It doesn't change any secret or approval.")
                    }
            }
            .padding(.horizontal, 20)
            .frame(height: 26)
            .padding(.top, 10)
            Text("Requests from the keynod command, kept only on this Mac (the last \(ApprovalHistory.limit)). "
                 + "No values, command lines or output. An approval doesn't mean the command then succeeded; "
                 + "repeats of the 5 minutes your own terminal gets without asking again aren't listed.")
                .font(.caption)
                .foregroundStyle(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 20)
                .padding(.top, 6)
                .padding(.bottom, 10)
                .frame(maxWidth: 640, alignment: .leading)
            Rectangle().fill(Theme.border).frame(height: 1)
            if entries.isEmpty {
                Text("No approvals yet")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.textTertiary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(entries) { record in
                            ApprovalRow(record: record, active: repeats.active.first { $0.id == record.id },
                                        canRepeat: record.kind == .run && repeats.candidate(record.id) != nil,
                                        repeatIt: { repeating = record }, stop: { repeats.stop(record.id) })
                            Rectangle().fill(Theme.border).frame(height: 1).padding(.leading, 48)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(item: $repeating) { record in RepeatSheet(id: record.id) { repeating = nil } }
        .onReceive(NotificationCenter.default.publisher(for: ApprovalHistory.didChange)) { _ in
            entries = ApprovalHistory.shared.entries
        }
    }
}

private struct ApprovalRow: View {
    let record: ApprovalRecord
    /// The repeat approval started from this entry, while it lasts.
    let active: RepeatApprovals.Active?
    let canRepeat: Bool
    let repeatIt: () -> Void
    let stop: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 15))
                .foregroundStyle(tint)
                .frame(width: 16)
                .padding(.top, 1)
                .accessibilityLabel(decision)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(kind)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Theme.text)
                    if record.agent {
                        Text("Agent")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(Theme.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Theme.accent.opacity(0.12), in: Capsule())
                            .help("Handled as an agent's request: Claude Code or keynod mcp among the caller's parents, "
                                  + "or a chain of parents that couldn't be followed")
                    }
                }
                if !record.items.isEmpty {
                    Text(record.items.joined(separator: ", "))
                        .font(.system(size: 12.5))
                        .foregroundStyle(Theme.text)
                        .textSelection(.enabled)
                }
                // The outcome stands apart in its own colour, so a crafted caller or folder name
                // can't pass for it.
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(decision)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(decisionColor)
                    Label(record.caller ?? "Unknown caller", systemImage: "terminal")
                        .help("Who asked, as the approval named it")
                    if let folder = record.folder {
                        Label(folder, systemImage: "folder")
                            .lineLimit(1)
                            .truncationMode(.head)
                            .help(folder)
                    }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textSecondary)
                .labelStyle(DetailLabelStyle())
                .textSelection(.enabled)
                if let detail = record.detail {
                    Text(verbatim: detail).font(.system(size: 11.5)).foregroundStyle(Theme.textSecondary)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 6) {
                Text(record.date, format: .dateTime.day().month(.abbreviated).hour().minute())
                    .font(.system(size: 11.5))
                    .foregroundStyle(Theme.textSecondary)
                    .help(record.date.formatted(date: .complete, time: .standard))
                if let active {
                    Text(verbatim: RepeatApprovals.left(active)).font(.system(size: 11.5)).foregroundStyle(Theme.accent)
                    Button("Stop Repeats", action: stop).controlSize(.small)
                } else if canRepeat {
                    Button("Allow Repeats\u{2026}", action: repeatIt).controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    private var kind: String {
        switch record.kind {
        case .run: "Run"
        case .inject: "Inject"
        case .get: "Get"
        case .create: "Create secret"
        case .import: "Import"
        case .delete: "Delete"
        case .allow: "Allow mapping"
        case .request: "Key asked for"
        }
    }

    private var decision: String {
        if record.repeated == true { return "Repeated without asking" }
        let device = record.device == .iPhone ? "on iPhone" : "with Touch ID"
        switch record.decision {
        case .approved: return "Approved \(device)"
        case .denied: return record.device == .iPhone ? "Denied on iPhone" : "Denied"
        case .withdrawn: return "Withdrawn: the command stopped first"
        case .expired: return record.kind == .request ? "No answer in time" : "Expired on iPhone"
        case .failed: return "Not approved"
        }
    }

    private var symbol: String {
        if record.repeated == true { return "repeat.circle.fill" }
        switch record.decision {
        case .approved: return "checkmark.circle.fill"
        case .denied: return "xmark.circle.fill"
        case .withdrawn: return "minus.circle"
        case .expired: return "clock"
        case .failed: return "exclamationmark.circle"
        }
    }

    private var decisionColor: Color {
        switch record.decision {
        case .approved, .denied, .failed: tint
        case .withdrawn, .expired: Theme.text
        }
    }

    private var tint: Color {
        switch record.decision {
        case .approved: .green
        case .denied: .red
        case .withdrawn, .expired: Theme.textSecondary
        case .failed: Theme.yellow
        }
    }
}

private struct DetailLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 3) {
            configuration.icon.font(.system(size: 10)).foregroundStyle(Theme.textTertiary)
            configuration.title
        }
    }
}

/// "Allow Repeats…": what exactly may run again, for how long and how often. Touch ID confirms it.
private struct RepeatSheet: View {
    let id: UUID
    let close: () -> Void
    @State private var minutes = 15
    @State private var runs = 20
    @State private var problem: String?
    @State private var asking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Let this run again without asking?")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
            if let run = RepeatApprovals.shared.candidate(id) {
                ScrollView {
                    Text(verbatim: run.command)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 120)
                .fixedSize(horizontal: false, vertical: true)
                .padding(10)
                .background(Theme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                text("Uses \(run.items.joined(separator: ", "))\nAsked by \(run.who) in \(run.folder)")
                HStack(spacing: 16) {
                    Picker("For", selection: $minutes) {
                        ForEach(RepeatApprovals.minutesOffered, id: \.self) { Text("\($0) minutes").tag($0) }
                    }
                    Picker("At most", selection: $runs) {
                        ForEach(RepeatApprovals.runsOffered, id: \.self) { Text("\($0) runs").tag($0) }
                    }
                }
                .fixedSize()
                text("Only this exact command, from the same session, folder and environment, with the same keys and program. "
                     + "The files it reads (a script, a Makefile, a test) can change meanwhile, by the agent too, and Keynod "
                     + "won\u{2019}t ask again. A repeated run gets no input: nothing can be piped into it. It ends when you "
                     + "press Stop, change one of its keys, lock the screen or put the Mac to sleep.")
            } else {
                text("Keynod no longer remembers this run. Approve it once more, then allow repeats of that one.")
            }
            if let problem { Text(verbatim: problem).font(.system(size: 12)).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Allow\u{2026}") {
                    asking = true
                    RepeatApprovals.shared.start(id, minutes: minutes, runs: runs) { message in
                        asking = false
                        problem = message
                        if message == nil, RepeatApprovals.shared.isActive(id) { close() }
                    }
                }
                .disabled(asking || RepeatApprovals.shared.candidate(id) == nil)
            }
        }
        .padding(20)
        .frame(width: 480)
        .background(Theme.bg)
    }

    private func text(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 12))
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
