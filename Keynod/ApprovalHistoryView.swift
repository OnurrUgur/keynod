import SwiftUI

extension ApprovalHistory {
    /// `<data dir>/approvals.json`; a development build keeps its own (see `DevMode`).
    static let shared = ApprovalHistory(url: Store.dataDir.appendingPathComponent("approvals.json"))
}

/// Recent Approvals: what the `keynod` command asked to approve on this Mac, newest first.
struct ApprovalsSectionView: View {
    @State private var entries = ApprovalHistory.shared.entries
    @State private var confirmingClear = false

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
                 + "repeats within 5 minutes that didn't ask again aren't listed.")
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
                            ApprovalRow(record: record)
                            Rectangle().fill(Theme.border).frame(height: 1).padding(.leading, 48)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onReceive(NotificationCenter.default.publisher(for: ApprovalHistory.didChange)) { _ in
            entries = ApprovalHistory.shared.entries
        }
    }
}

private struct ApprovalRow: View {
    let record: ApprovalRecord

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
            }
            Spacer(minLength: 8)
            Text(record.date, format: .dateTime.day().month(.abbreviated).hour().minute())
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.textSecondary)
                .help(record.date.formatted(date: .complete, time: .standard))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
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
        switch record.decision {
        case .approved: "checkmark.circle.fill"
        case .denied: "xmark.circle.fill"
        case .withdrawn: "minus.circle"
        case .expired: "clock"
        case .failed: "exclamationmark.circle"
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
