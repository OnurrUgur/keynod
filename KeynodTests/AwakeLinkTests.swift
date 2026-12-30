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

    func testCommandsRunInTheOrderTheyWereGiven() {
        let first = command(-20), second = command(-10, "awake-off"), third = command(0)
        XCTAssertEqual(LinkCommand.next([third, first, second], after: nil, now: now), [first, second, third])
    }

    func testACommandRunsOnlyOnceAlsoAfterARestart() {
        let ran = command(-20), new = command(-10, "awake-off")
        XCTAssertEqual(LinkCommand.next([ran], after: ran.at, now: now), [])
        XCTAssertEqual(LinkCommand.next([ran, new], after: ran.at, now: now), [new])
        XCTAssertEqual(LinkCommand.next([ran], after: new.at, now: now), [], "it was overtaken")
        XCTAssertEqual(LinkCommand.next([new, new], after: ran.at, now: now), [new], "a copy next to it")
    }

    func testAClockThatWasFarAheadDoesNotBlockCommands() {
        let new = command(0)
        XCTAssertEqual(LinkCommand.next([new], after: now.addingTimeInterval(3600), now: now), [new])
        XCTAssertEqual(LinkCommand.next([new], after: now.addingTimeInterval(Link.clockSkew - 1), now: now), [])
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
        XCTAssertEqual(LinkCommand.next(sent, after: nil, now: now).map(\.id), [first.id, second.id])
        // Saved as a number, as the Mac does.
        let newest = Date(timeIntervalSinceReferenceDate: sent[1].at.timeIntervalSinceReferenceDate)
        XCTAssertEqual(LinkCommand.next(sent, after: newest, now: now).map(\.id), [second.id])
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

    func testEveryProblemHasWords() {
        func problem(_ result: String, _ action: String = "awake-set") -> String? {
            LinkAnswer(id: UUID(), result: result).problem(with: action)
        }
        XCTAssertNil(problem(LinkAnswer.done))
        let known = [LinkAnswer.unplugged, LinkAnswer.powerUnknown, LinkAnswer.batteryLow, LinkAnswer.hot,
                     LinkAnswer.badTime, LinkAnswer.late, LinkAnswer.notOver, LinkAnswer.failed].map { problem($0) }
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
