import XCTest

/// What the Mac and the iPhone tell each other about Stay Awake. Signatures are tested in LinkFlowTests and LinkModeTests.
final class AwakeLinkTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func command(_ offset: TimeInterval, _ action: String = "awake-set") -> LinkCommand {
        LinkCommand(id: UUID(), action: action, at: now.addingTimeInterval(offset))
    }

    // MARK: Old and new versions together

    /// The fields that Keynod 0.6.0 reads.
    private struct OldAwake: Codable, Equatable { var v: Int; var until: Date?; var at: Date }
    private struct OldCommand: Codable { var v: Int; var id: UUID; var action: String; var at: Date }

    func testAnOlderIPhoneReadsANewMacsState() throws {
        let state = LinkAwake(until: now.addingTimeInterval(60), at: now, battery: true, zone: "Europe/Istanbul",
                              answers: [LinkAnswer(id: UUID(), result: LinkAnswer.done)])
        let old = try LinkCoding.decode(OldAwake.self, from: LinkCoding.encode(state))
        XCTAssertEqual(old, OldAwake(v: 1, until: now.addingTimeInterval(60), at: now))
    }

    func testAnOlderIPhoneShowsNoSessionThatNeedsAnOpenLid() throws {
        let state = LinkAwake(until: nil, at: now, lidOpenUntil: now.addingTimeInterval(60), answers: [])
        XCTAssertNil(try LinkCoding.decode(OldAwake.self, from: LinkCoding.encode(state)).until)
        XCTAssertEqual(state.sessionEnd(now: now), now.addingTimeInterval(60))
    }

    func testAnOlderMacsStateHasNoAnswers() throws {
        let state = try LinkCoding.decode(LinkAwake.self, from: LinkCoding.encode(OldAwake(v: 1, until: now.addingTimeInterval(60), at: now)))
        XCTAssertFalse(state.answersCommands)
        XCTAssertEqual(state.sessionEnd(now: now), now.addingTimeInterval(60))
        XCTAssertFalse(state.isStale(now: now.addingTimeInterval(59)))
    }

    func testANewMacAnswersFromItsFirstState() throws {
        let state = try LinkCoding.decode(LinkAwake.self, from: LinkCoding.encode(LinkAwake(until: nil, at: now, answers: [])))
        XCTAssertTrue(state.answersCommands)
    }

    func testCommandsBetweenOldAndNew() throws {
        // A new iPhone's command on an older Mac keeps its action, which that Mac doesn't know and ignores.
        let new = LinkCommand(id: UUID(), action: "awake-set", at: now, until: now.addingTimeInterval(60), battery: true)
        XCTAssertEqual(try LinkCoding.decode(OldCommand.self, from: LinkCoding.encode(new)).action, "awake-set")
        // An older iPhone's command on a new Mac.
        let old = OldCommand(v: 1, id: UUID(), action: "awake-on", at: now)
        let read = try LinkCoding.decode(LinkCommand.self, from: LinkCoding.encode(old))
        XCTAssertEqual(read, LinkCommand(id: old.id, action: "awake-on", at: now))
    }

    // MARK: Order

    /// Which commands run, and what the others are told.
    private func sort(_ commands: [LinkCommand], after newest: Date? = nil, answered: Set<UUID> = [],
                      changedHere: TimeInterval? = nil) -> (run: [LinkCommand], refused: [UUID: String]) {
        let sorted = LinkCommand.sort(commands, after: newest, answered: answered,
                                      changedHere: changedHere.map { now.addingTimeInterval($0) }, now: now)
        return (sorted.run, Dictionary(uniqueKeysWithValues: sorted.refused.map { ($0.id, $0.result) }))
    }

    func testCommandsRunInTheOrderTheyWereGiven() {
        let first = command(-20), second = command(-10, "awake-off"), third = command(0)
        let sorted = sort([third, first, second])
        XCTAssertEqual(sorted.run, [first, second, third])
        XCTAssertEqual(sorted.refused, [:])
    }

    func testACommandRunsOnlyOnceAlsoAfterARestart() {
        let ran = command(-20), new = command(-10, "awake-off")
        XCTAssertEqual(sort([ran], after: ran.at).run, [])
        XCTAssertEqual(sort([ran], after: ran.at).refused, [:], "it had its answer")
        XCTAssertEqual(sort([ran, new], after: ran.at).run, [new])
        XCTAssertEqual(sort([ran], after: new.at).run, [])
        XCTAssertEqual(sort([ran], after: new.at).refused, [ran.id: LinkAnswer.late], "it was overtaken")
        XCTAssertEqual(sort([new, new], after: ran.at).run, [new], "a copy next to it")
    }

    func testARefusedCommandDoesNotRunLater() {
        // From a clock that was ahead. A few minutes later its time would be right.
        let early = command(Link.clockSkew)
        XCTAssertEqual(sort([early]).refused, [early.id: LinkAnswer.badTime])
        let later = LinkCommand.sort([early], after: nil, answered: [early.id], now: early.at)
        XCTAssertEqual(later.run, [])
        XCTAssertEqual(later.refused, [])
    }

    func testAClockThatWasFarAheadDoesNotBlockCommands() {
        let new = command(0)
        XCTAssertEqual(sort([new], after: now.addingTimeInterval(3600)).run, [new])
        XCTAssertEqual(sort([new], after: now.addingTimeInterval(Link.clockSkew - 1)).run, [])
    }

    func testWhatSomeoneDidAtTheMacStaysAsItIs() {
        // Sent while the Mac was offline. Then someone sat down at it and started a session.
        for action in ["awake-set", "awake-on", "awake-off", "sleep"] {
            let old = command(-60, action)
            XCTAssertEqual(sort([old], changedHere: -59).run, [], action)
            XCTAssertEqual(sort([old], changedHere: -59).refused, [old.id: LinkAnswer.overtaken])
            XCTAssertEqual(sort([old], changedHere: -61).run, [old], "asked for after that")
            // The Mac's clock was ahead when that happened.
            XCTAssertEqual(sort([old], changedHere: 3600).run, [old])
        }
        let lock = command(-60, "lock")
        XCTAssertEqual(sort([lock], changedHere: 0).run, [lock])
    }

    func testAnOldStopDoesNotRunInPlaceOfTheStartAfterIt() {
        let stop = command(-400, "awake-off"), lock = command(-390, "lock"), start = command(-300)
        let sorted = sort([start, stop, lock])
        XCTAssertEqual(sorted.run, [lock])
        XCTAssertEqual(sorted.refused, [stop.id: LinkAnswer.late, start.id: LinkAnswer.late])
        // A lock that is too late says nothing about staying awake.
        let old = command(-Link.commandTTL, "lock")
        XCTAssertEqual(sort([old, stop]).run, [stop])
        XCTAssertEqual(sort([stop, command(-10)]).run.map(\.action), ["awake-off", "awake-set"])
    }

    func testTheLimitsThatAreWrittenDown() {
        // In SECURITY.md and docs/stay-awake.md.
        XCTAssertEqual([Link.commandTTL, Link.awakeSetTTL, Link.awakeRepeat, Link.awakeStale, Link.answerWait], [600, 240, 300, 720, 45])
    }

    func testTheIPhonesCommandsKeepTheirOrder() {
        XCTAssertEqual(LinkCommand.time(after: nil, now: now), now)
        XCTAssertEqual(LinkCommand.time(after: now.addingTimeInterval(-5), now: now), now)
        for last in [now, now.addingTimeInterval(90)] {
            let next = LinkCommand.time(after: last, now: now)
            XCTAssertGreaterThan(next, last)
            XCTAssertLessThan(next, now.addingTimeInterval(Link.clockSkew))
        }
        XCTAssertEqual(LinkCommand.time(after: now.addingTimeInterval(3600), now: now), now)
    }

    func testTheOrderSurvivesTheWayToTheMac() throws {
        let first = command(0.0001)
        var second = command(0, "awake-off")
        second.at = LinkCommand.time(after: first.at, now: now)
        let sent = try [second, first].map { try LinkCoding.decode(LinkCommand.self, from: LinkCoding.encode($0)) }
        XCTAssertEqual(sort(sent).run.map(\.id), [first.id, second.id])
        // Saved as a number, as the Mac does.
        let newest = Date(timeIntervalSinceReferenceDate: sent[1].at.timeIntervalSinceReferenceDate)
        XCTAssertEqual(sort(sent, after: newest).run.map(\.id), [second.id])
        XCTAssertEqual(sort(sent, after: newest).refused, [:])
    }

    func testACommandHasItsTime() {
        XCTAssertNil(command(0).refusal(now: now))
        XCTAssertNil(command(Link.clockSkew - 1).refusal(now: now))
        XCTAssertEqual(command(Link.clockSkew).refusal(now: now), LinkAnswer.badTime)
        // Nobody expects a session to start that long after.
        for action in ["awake-set", "awake-on"] {
            XCTAssertNil(command(1 - Link.awakeSetTTL, action).refusal(now: now))
            XCTAssertEqual(command(-Link.awakeSetTTL, action).refusal(now: now), LinkAnswer.late)
        }
        for action in ["awake-off", "lock", "sleep"] {
            XCTAssertNil(command(1 - Link.commandTTL, action).refusal(now: now))
            XCTAssertEqual(command(-Link.commandTTL, action).refusal(now: now), LinkAnswer.late)
        }
    }

    // MARK: What the iPhone shows

    func testANewerStateReplacesAnOlderOne() {
        let current = LinkAwake(until: nil, at: now, answers: [])
        func at(_ offset: TimeInterval) -> LinkAwake { LinkAwake(until: nil, at: now.addingTimeInterval(offset), answers: []) }
        XCTAssertTrue(current.replaces(nil, now: now))
        XCTAssertTrue(at(1).replaces(current, now: now))
        XCTAssertFalse(at(-1).replaces(current, now: now), "saved to iCloud again")
        XCTAssertFalse(current.replaces(current, now: now))
        // The Mac's clock was a day ahead, and is right again.
        XCTAssertTrue(current.replaces(at(86400), now: now))
        XCTAssertFalse(at(86400).replaces(at(86400), now: now))
    }

    func testAMacThatStoppedReportingIsNotTrusted() {
        let state = LinkAwake(until: now.addingTimeInterval(3600), at: now, answers: [])
        XCTAssertFalse(state.isStale(now: now.addingTimeInterval(2 * Link.awakeRepeat)))
        XCTAssertTrue(state.isStale(now: now.addingTimeInterval(Link.awakeStale + 1)))
        XCTAssertTrue(state.isStale(now: now.addingTimeInterval(-86400)), "from a clock that was ahead")
        let stuck = LinkAwake(until: now.addingTimeInterval(-60), at: now, stuck: true, answers: [])
        XCTAssertFalse(stuck.isStale(now: now))
        XCTAssertTrue(stuck.isStale(now: now.addingTimeInterval(86400)))
        // Without a session the Mac has nothing to repeat.
        XCTAssertFalse(LinkAwake(until: nil, at: now, answers: []).isStale(now: now.addingTimeInterval(86400)))
    }

    func testTheCardSaysWhatCameOfTheLastCommands() {
        let start = LinkAsked(id: UUID(), action: "awake-set", at: now)
        let again = LinkAsked(id: UUID(), action: "awake-set", at: now.addingTimeInterval(300))
        let lock = LinkAsked(id: UUID(), action: "lock", at: now.addingTimeInterval(1))
        func answer(_ asked: LinkAsked, _ result: String) -> LinkAnswer { LinkAnswer(id: asked.id, result: result) }
        let unplugged = answer(start, LinkAnswer.unplugged)

        var outcome = LinkAsked.settle([start], with: [])
        XCTAssertEqual(outcome.left, [start])
        XCTAssertNil(outcome.problem)
        // The lock worked, but that is no reason to hide why the session didn't start.
        outcome = LinkAsked.settle([start, lock], with: [unplugged, answer(lock, LinkAnswer.done)])
        XCTAssertEqual(outcome.left, [])
        XCTAssertEqual(outcome.problem, .some(unplugged.problem(with: "awake-set")))
        // The first try was too late, the second one worked.
        outcome = LinkAsked.settle([start, again], with: [answer(again, LinkAnswer.done), answer(start, LinkAnswer.late)])
        XCTAssertEqual(outcome.left, [])
        XCTAssertEqual(outcome.problem, .some(nil))
        // The first one's answer was lost.
        outcome = LinkAsked.settle([start, again, lock], with: [answer(again, LinkAnswer.done)])
        XCTAssertEqual(outcome.left, [lock])
    }

    func testTheCardStopsWaiting() {
        let asked = LinkAsked(id: UUID(), action: "awake-off", at: now)
        func wait(_ seconds: TimeInterval) -> LinkAsked.Wait { asked.wait(now: now.addingTimeInterval(seconds)) }
        XCTAssertEqual([wait(0), wait(44), wait(45), wait(719), wait(720)], [.waiting, .waiting, .noAnswer, .noAnswer, .never])
        // The Mac reports again and doesn't mention it, so it never got there.
        func isOver(_ seconds: TimeInterval) -> Bool { asked.isOver(by: LinkAwake(until: nil, at: now.addingTimeInterval(seconds), answers: [])) }
        XCTAssertFalse(isOver(600))
        XCTAssertTrue(isOver(721))
    }

    func testTheLastProblemGoesOnceItIsSolved() {
        func state(_ minutes: Double?, lidOpen: Bool = false, stuck: Bool? = nil) -> LinkAwake {
            let end = minutes.map { now.addingTimeInterval($0 * 60) }
            return LinkAwake(until: lidOpen ? nil : end, at: now, lidOpenUntil: lidOpen ? end : nil, stuck: stuck, answers: [])
        }
        func isBetter(_ new: LinkAwake, than old: LinkAwake?) -> Bool { new.isBetter(than: old, now: now) }
        XCTAssertTrue(isBetter(state(60), than: state(nil)))
        XCTAssertTrue(isBetter(state(60), than: state(-1)), "the last one is over")
        XCTAssertTrue(isBetter(state(60, lidOpen: true), than: state(nil)))
        XCTAssertTrue(isBetter(state(nil), than: state(60, stuck: true)))
        // A change that didn't work: the session is still the same one.
        XCTAssertFalse(isBetter(state(60), than: state(60)))
        XCTAssertFalse(isBetter(state(nil), than: state(60)))
        XCTAssertFalse(isBetter(state(60, stuck: true), than: state(nil)))
        XCTAssertFalse(isBetter(state(60), than: nil), "right after the app was opened")
    }

    func testEveryProblemHasWords() {
        func problem(_ result: String, _ action: String = "awake-set") -> String? {
            LinkAnswer(id: UUID(), result: result).problem(with: action)
        }
        XCTAssertNil(problem(LinkAnswer.done))
        let known = [LinkAnswer.unplugged, LinkAnswer.powerUnknown, LinkAnswer.batteryLow, LinkAnswer.hot,
                     LinkAnswer.badTime, LinkAnswer.late, LinkAnswer.overtaken, LinkAnswer.notOver, LinkAnswer.failed].map { problem($0) }
        XCTAssertEqual(Set(known).count, known.count)
        XCTAssertFalse(known.contains(nil))
        // From a newer Mac: a problem all the same, and none of its words are shown.
        XCTAssertEqual(problem("something <new>"), problem(LinkAnswer.failed))
        XCTAssertNotEqual(problem(LinkAnswer.failed, "sleep"), problem(LinkAnswer.failed, "awake-off"))
    }

    func testTheMacsTimeIsShownOnlyWhenItDiffers() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Istanbul"))
        let locale = Locale(identifier: "tr_TR")
        func there(_ zone: String?) -> String? { AwakeText.clock(now, elsewhere: zone, calendar: calendar, locale: locale) }
        var berlin = calendar
        berlin.timeZone = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
        XCTAssertEqual(there("Europe/Berlin"), AwakeText.clock(now, calendar: berlin, locale: locale))
        XCTAssertNotEqual(there("Europe/Berlin"), AwakeText.clock(now, calendar: calendar, locale: locale))
        XCTAssertNil(there("Europe/Istanbul"))
        XCTAssertNil(there("Asia/Riyadh"), "another name for the same time")
        XCTAssertNil(there("Nowhere/Land"))
        XCTAssertNil(there(nil))
    }
}
