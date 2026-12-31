import Foundation

/// What the iPhone's card says about the commands it gave one Mac: which ones wait for an answer, and what went wrong
/// last. The iPhone keeps it, because the Mac may answer long after iOS has ended the app.
struct LinkTalk: Codable, Equatable {
    struct Problem: Codable, Equatable {
        /// The command that came to nothing.
        var action: String
        var text: String
        /// Since when someone can see it. Nil while the app is in the background.
        var seen: Date?
        /// The command, when there was no answer to it. It may still come.
        var unanswered: LinkAsked?

        func isShown(now: Date) -> Bool { seen.map { now.timeIntervalSince($0) < 5 * 60 } ?? true }
    }

    /// Commands the Mac hasn't answered, newest last. Only for a Mac that answers.
    private(set) var asked: [LinkAsked] = []
    /// Until the next command, until it is solved, or for a few minutes.
    private(set) var problem: Problem?

    /// Before the command is sent: the answer can be here before iCloud says that it has it.
    mutating func ask(_ one: LinkAsked) {
        asked.append(one)
        problem = nil
    }

    /// `seen`: now, while the app is on the screen.
    mutating func notSent(_ one: LinkAsked, why: String, seen: Date?) {
        // Without it, the Mac has answered already, so iCloud was wrong.
        guard let index = asked.firstIndex(where: { $0.id == one.id }) else { return }
        asked.remove(at: index)
        problem = Problem(action: one.action, text: "It wasn\u{2019}t sent: \(why)", seen: seen)
    }

    /// The Mac reported `state`, after `last`.
    mutating func hear(_ state: LinkAwake, after last: LinkAwake?, seen: Date?, now: Date = Date()) {
        if let problem, state.stuck != true {
            let isNewSession = last.map { $0.sessionEnd(now: now) == nil } == true && state.sessionEnd(now: now) != nil
            if last?.stuck == true || isNewSession && problem.action != "lock" { self.problem = nil }
        }
        if let late = problem?.unanswered, state.answers?.contains(where: { $0.id == late.id }) == true {
            problem = nil
            asked.insert(late, at: 0)
        }
        var settled = 0
        for (index, one) in asked.enumerated() {
            guard let answer = state.answers?.last(where: { $0.id == one.id }) else { continue }
            // The Mac runs them in order, so an older one without an answer won't get any.
            settled = index + 1
            if let text = answer.problem(with: one.action) {
                problem = Problem(action: one.action, text: text, seen: seen)
            } else if one.action != "lock" || problem?.action == "lock" {
                // Whatever went wrong before, this one worked. A lock says that only about another lock.
                problem = nil
            }
        }
        asked.removeFirst(settled)
        // The Mac reports again and says nothing about it.
        if let over = asked.last(where: { $0.isOver(by: state) }) {
            asked.removeAll { $0.isOver(by: state) }
            neverAnswered(over, seen: seen)
        }
        // Whatever the Mac said about the command, that is what it was for.
        if problem?.action == "awake-off", !state.isRepeated(now: now) { problem = nil }
    }

    /// After a look at iCloud: the Mac won't answer any more, and one without a session may not report for weeks.
    /// Says so for a few minutes, and not for as long as that takes. `state`: what the Mac reported last.
    mutating func giveUp(_ state: LinkAwake?, seen: Date?, now: Date = Date()) {
        guard let last = asked.last, last.wait(now: now) == .never else { return }
        asked = []
        // The session is over, so nobody misses the answer.
        if last.action == "awake-off", let state, !state.isRepeated(now: now) { return }
        neverAnswered(last, seen: seen)
    }

    private mutating func neverAnswered(_ one: LinkAsked, seen: Date?) {
        problem = Problem(action: one.action, text: "The Mac never answered. If it hasn\u{2019}t happened by now, it won\u{2019}t.", seen: seen, unanswered: one)
    }

    /// The app is on the screen.
    mutating func see(now: Date = Date()) {
        if problem?.seen == nil { problem?.seen = now }
    }
}
