import Foundation

/// What `keynod allow` asks the user to trust: every line of the mapping file with the field it
/// names now. A short one is named in full by the Touch ID text. A longer one is shown line by line
/// in Keynod's own window first (`MapReviewWindow`), and only the fields seen there may later be
/// released by a run whose dialog can't name them all (`MapGrants.covers`).
struct MapReview {
    struct Row: Identifiable, Equatable {
        /// The line's place in the list.
        let id: Int
        /// The variable, as the file names it.
        let name: String
        /// The reference, as the file writes it.
        let ref: String
        /// From `[files]`: the variable holds the path of a temporary file.
        let isFile: Bool
        /// The field the reference names now; nil when nothing (or more than one thing) in the Vault matches.
        let hit: Hit?
    }

    struct Hit: Equatable {
        let field: UUID
        let secret: String
        let label: String
        let concealed: Bool
    }

    /// The mapping file, home shortened to "~".
    let file: String
    /// Who asked, as the dialog names it.
    let who: String
    let rows: [Row]

    /// The references, each once, in order.
    var refs: [String] {
        var seen = Set<String>()
        return rows.map(\.ref).filter { seen.insert($0).inserted }
    }

    /// The fields a run releases through the file that need an approval, each once.
    private var concealed: [ApprovalText.FieldName] {
        var seen = Set<UUID>()
        return rows.compactMap(\.hit).filter { $0.concealed && seen.insert($0.field).inserted }
            .map { ApprovalText.FieldName(secret: $0.secret, label: $0.label) }
    }

    /// What each line names: the field as the Vault titles it, or the reference when nothing matches.
    var names: [ApprovalText.FieldName] {
        var seen = Set<String>()
        return rows.filter { seen.insert($0.ref).inserted }.map { row in
            row.hit.map { ApprovalText.FieldName(secret: $0.secret, label: $0.label) }
                ?? ApprovalText.FieldName(reference: row.ref)
        }
    }

    /// The dialog can't name everything in full: the references now, or the fields a run would name.
    var needsWindow: Bool {
        !ApprovalText.fieldsFit(refs.map(ApprovalText.FieldName.init(reference:))) || !ApprovalText.fieldsFit(concealed)
    }

    /// What the user has seen once they looked through the list. A line that names nothing yet isn't in it.
    var reviewed: [MapGrants.Reviewed] {
        var seen = Set<String>()
        return rows.compactMap { row in
            guard let hit = row.hit, seen.insert(row.ref).inserted else { return nil }
            return MapGrants.Reviewed(ref: row.ref, field: hit.field, secret: hit.secret, label: hit.label)
        }
    }

    /// The secrets and fields on one line, for the iPhone's card (without the variables' names).
    var summary: String { "let \(file) request " + ApprovalText.fieldText(names) }

    /// True when the end of the list, `bottom` below the top of the visible part, is in view (or was passed).
    static func endShows(at bottom: CGFloat, viewHeight: CGFloat) -> Bool {
        viewHeight > 0 && bottom <= viewHeight + 0.5
    }

    /// True when the iPhone's card shows `summary` whole: neither cut nor with anything replaced.
    func fitsPhone(redact: (String) -> String) -> Bool {
        let shortened = names.contains { ApprovalText.flatten($0.secret).count > ApprovalText.fieldNameLimit
            || ApprovalText.flatten($0.full).count > ApprovalText.fieldNameLimit }
        return !shortened && ApprovalText.phoneSummary(summary, redact: redact) == ApprovalText.flatten(summary)
    }
}
