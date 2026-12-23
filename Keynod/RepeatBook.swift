import Foundation

/// What one approved `keynod run` was, exactly: a repeat has to be the same in every part.
struct RepeatScope: Equatable {
    /// `ApprovalText.repeatAnchor`: the agent session (or shell) it came from.
    let anchor: String
    let cwd: String
    let argv: [String]
    /// The ids of the concealed fields it released.
    let fields: Set<String>
    /// The real program file with its identity, the path the lookup found, and the mapping file with its digest.
    let program: [String]
    /// A digest for each environment variable (`ApprovalText.variableDigests`), never a value.
    let environment: [String: String]

    /// Shells set these for every command they start. PWD counts: a command may trust it over its real folder.
    static let unstableVariables: Set<String> = ["_", "SHLVL", "OLDPWD"]

    init?(anchor: String?, cwd: String?, argv: [String], fields: [String], program: [String?], environment: [String: String]?) {
        guard let anchor, let cwd, !cwd.isEmpty, !argv.isEmpty, !fields.isEmpty, let environment else { return nil }
        self.anchor = anchor
        self.cwd = cwd
        self.argv = argv
        self.fields = Set(fields)
        // An absent part is not the same as an empty one.
        self.program = program.map { $0.map { "+" + $0 } ?? "-" }
        self.environment = environment.filter { !Self.unstableVariables.contains($0.key) }
    }

    /// The variables that differ when everything else is the same (none: it is the same request);
    /// nil when something else differs.
    func changedVariables(in other: RepeatScope) -> [String]? {
        guard Self.same([anchor, cwd], [other.anchor, other.cwd]), Self.same(argv, other.argv), fields == other.fields,
              Self.same(program, other.program) else { return nil }
        return Set(environment.keys).union(other.environment.keys)
            .filter { environment[$0] != other.environment[$0] }.sorted()
    }

    static func == (one: RepeatScope, other: RepeatScope) -> Bool { one.changedVariables(in: other) == [] }

    /// Byte for byte: Swift's own `==` also takes canonically equivalent text (U+037E and ";") as equal.
    private static func same(_ one: [String], _ other: [String]) -> Bool {
        one.count == other.count && zip(one, other).allSatisfy { $0.utf8.elementsEqual($1.utf8) }
    }
}

/// The `keynod run` requests the user lets repeat without asking, for some minutes and a number of
/// runs. Kept in memory only. `Grant` is what opens the keys (an `LAContext`); tests use a stand-in.
///
/// Only the app's own window starts one (`start`, after Touch ID). Nothing a command sends can.
final class RepeatBook<Grant> {
    /// An approved run that could be repeated.
    struct Candidate {
        let scope: RepeatScope
        /// The command as the approval showed it, whole.
        let command: String
        let folder: String
        let who: String
        let items: [String]
    }

    struct Active: Identifiable {
        let id: UUID
        let candidate: Candidate
        let expires: Date
        let runs: Int
        fileprivate(set) var runsLeft: Int
        fileprivate let grant: Grant
    }

    enum Use {
        case allowed(Grant, id: UUID)
        /// It would have been allowed, but these environment variables are different.
        case changed([String])
        case notCovered
    }

    static var candidateLimit: Int { 20 }

    private let lock = NSLock()
    private var candidates: [(id: UUID, candidate: Candidate)] = []
    private var active: [Active] = []
    private var stops = 0
    /// Called for a grant that ended before its runs were used up (a used-up one may still be reading keys).
    private let onEnd: (Grant) -> Void

    init(onEnd: @escaping (Grant) -> Void) { self.onEnd = onEnd }

    /// Keeps what an approved run was, under its id in Recent Approvals. Only the newest are kept.
    func remember(_ candidate: Candidate, id: UUID) {
        lock.lock(); defer { lock.unlock() }
        candidates.removeAll { $0.candidate.scope == candidate.scope }
        candidates.insert((id, candidate), at: 0)
        if candidates.count > Self.candidateLimit { candidates.removeLast(candidates.count - Self.candidateLimit) }
    }

    func candidate(_ id: UUID) -> Candidate? {
        lock.lock(); defer { lock.unlock() }
        return candidates.first { $0.id == id }?.candidate
    }

    /// Changes with every `stopAll`, so a start confirmed before the screen locked can't take effect after it.
    var epoch: Int {
        lock.lock(); defer { lock.unlock() }
        return stops
    }

    /// Lets a remembered run repeat; one that already does starts over with the new limits.
    /// False when it isn't remembered, or everything was stopped since `epoch`.
    @discardableResult
    func start(_ id: UUID, minutes: Int, runs: Int, grant: Grant, epoch: Int, now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard epoch == stops, minutes > 0, runs > 0, let candidate = candidates.first(where: { $0.id == id })?.candidate else { return false }
        end { $0.candidate.scope == candidate.scope }
        active.append(Active(id: id, candidate: candidate, expires: now.addingTimeInterval(Double(minutes) * 60),
                             runs: runs, runsLeft: runs, grant: grant))
        return true
    }

    /// Counts one run against a repeat approval that covers it.
    func use(_ scope: RepeatScope, now: Date = Date()) -> Use {
        lock.lock(); defer { lock.unlock() }
        end { $0.expires <= now }
        var changed: [String]?
        for i in active.indices {
            guard let variables = active[i].candidate.scope.changedVariables(in: scope) else { continue }
            guard variables.isEmpty else { changed = variables; continue }
            let grant = active[i].grant, id = active[i].id
            active[i].runsLeft -= 1
            if active[i].runsLeft == 0 { active.remove(at: i) }
            return .allowed(grant, id: id)
        }
        return changed.map(Use.changed) ?? .notCovered
    }

    func current(now: Date = Date()) -> [Active] {
        lock.lock(); defer { lock.unlock() }
        end { $0.expires <= now }
        return active
    }

    /// Returns what it ended, here and below.
    @discardableResult
    func stop(_ id: UUID) -> [RepeatScope] {
        lock.lock(); defer { lock.unlock() }
        return end { $0.id == id }
    }

    /// Ends the ones that release this field: its value is replaced or deleted.
    @discardableResult
    func stop(field: String) -> [RepeatScope] {
        lock.lock(); defer { lock.unlock() }
        return end { $0.candidate.scope.fields.contains(field) }
    }

    func stopAll() {
        lock.lock(); defer { lock.unlock() }
        stops += 1
        end { _ in true }
    }

    @discardableResult
    private func end(_ which: (Active) -> Bool) -> [RepeatScope] {
        let ended = active.filter(which)
        guard !ended.isEmpty else { return [] }
        active.removeAll(where: which)
        ended.forEach { onEnd($0.grant) }
        return ended.map(\.candidate.scope)
    }
}
