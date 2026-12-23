import Combine
import Foundation
import LocalAuthentication

/// The app's one `RepeatBook`: which approved `keynod run` requests may repeat without asking, and
/// until when. Started from Recent Approvals with Touch ID, shown in the menu bar while it lasts,
/// and ended by its limits, Stop, locking the screen, sleep or quitting (nothing is written to disk).
final class RepeatApprovals: ObservableObject {
    typealias Candidate = RepeatBook<LAContext>.Candidate
    typealias Active = RepeatBook<LAContext>.Active

    static let shared = RepeatApprovals()
    static let minutesOffered = [5, 15, 60]
    static let runsOffered = [5, 20, 50]

    /// On the main thread, for the menu bar and Recent Approvals.
    @Published private(set) var active: [Active] = []

    private let book = RepeatBook<LAContext> { $0.invalidate() }
    private var ticker: Timer?

    private init() {}

    func remember(_ candidate: Candidate, id: UUID) { book.remember(candidate, id: id) }
    func candidate(_ id: UUID) -> Candidate? { book.candidate(id) }
    func isActive(_ id: UUID) -> Bool { book.current().contains { $0.id == id } }

    func use(_ scope: RepeatScope) -> RepeatBook<LAContext>.Use {
        defer { refresh() }
        return book.use(scope)
    }

    func stop(_ id: UUID) { book.stop(id); refresh() }
    func stopAll() { book.stopAll(); refresh() }

    /// Asks for Touch ID (or the password), then lets the run repeat. `done` gets nil, or what went wrong.
    func start(_ id: UUID, minutes: Int, runs: Int, done: @escaping (String?) -> Void) {
        guard let candidate = book.candidate(id) else { return done("Keynod no longer remembers this run.") }
        let context = LAContext()
        let command = ApprovalText.elideMiddle(candidate.command, 120)
        let label = DevMode.isOn ? DevMode.approvalLabel : ""
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: label
            + "let \"\(command)\" run again without asking, for \(minutes) minutes or \(runs) runs") { ok, error in
            DispatchQueue.main.async {
                if ok {
                    let started = self.book.start(id, minutes: minutes, runs: runs, grant: context)
                    if !started { context.invalidate() }
                    self.refresh()
                    return done(started ? nil : "Keynod no longer remembers this run.")
                }
                context.invalidate()
                // Cancel is an answer, not a problem to report.
                let cancelled = [LAError.userCancel, .appCancel, .systemCancel].contains((error as? LAError)?.code)
                done(cancelled ? nil : error?.localizedDescription)
            }
        }
    }

    private func refresh() {
        DispatchQueue.main.async {
            self.active = self.book.current()
            if self.active.isEmpty {
                self.ticker?.invalidate()
                self.ticker = nil
            } else if self.ticker == nil {
                // Ends the ones whose time is up, and keeps the time left in the menu bar true.
                self.ticker = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in self?.refresh() }
            }
        }
    }
}

extension RepeatApprovals {
    /// e.g. "12 min, 18 runs left".
    static func left(_ active: Active) -> String {
        "\(minutesLeft(active.expires)) min, \(active.runsLeft) run\(active.runsLeft == 1 ? "" : "s") left"
    }

    static func minutesLeft(_ date: Date, now: Date = Date()) -> Int { max(1, Int((date.timeIntervalSince(now) / 60).rounded(.up))) }
}
