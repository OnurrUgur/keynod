import XCTest

/// What Keynod shows and does with what its guard reports. The guard is a stand-in.
@MainActor
final class StayAwakeTests: XCTestCase {
    private final class FakeLink: AwakeGuardLink {
        var sent: [AwakeGuard.Message] = []
        var isOver = false
        let onEvent: (AwakeGuard.Event?) -> Void
        init(_ onEvent: @escaping (AwakeGuard.Event?) -> Void) { self.onEvent = onEvent }
        func send(_ message: AwakeGuard.Message) { sent.append(message) }
        func waitUntilOver(_ timeout: TimeInterval) -> Bool { isOver }
        var isKilled = false
        func kill() { isKilled = true }
    }

    private final class FakeMark: AwakeMark {
        var exists = false
        func place() throws { exists = true }
        func remove() { exists = false }
    }

    private final class FakeHold: AwakeHold {
        let seconds: TimeInterval
        private(set) var isHeld = true
        init(_ seconds: TimeInterval) { self.seconds = seconds }
        func release() { isHeld = false }
    }

    private final class Mac {
        var links: [FakeLink] = []
        var mark = FakeMark()
        var sleepOff: Bool? = false
        var conditions = AwakeConditions(power: PowerReading(source: .charger, percent: 100))
        var power: PowerReading { get { conditions.power } set { conditions.power = newValue } }
        var hasLid = true
        var hasSetupFile = true
        var holds: [FakeHold] = []
        var refusesHolds = false
        var startFails = false
        var locks = 0
        /// One for each password dialog: true once the rule was added.
        var setupAnswers: [(Bool) -> Void] = []
        var closedSetups = 0
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var uptime: TimeInterval = 5000
        var patience: TimeInterval = 90
        var tick: TimeInterval = 10
        var pause: TimeInterval = 60
        let defaults = UserDefaults(suiteName: "keynod-tests-\(UUID().uuidString)")!

        var held: [FakeHold] { holds.filter(\.isHeld) }
        /// Passes right after the next look at the clock, so that a session is almost over once it has begun.
        var jump: TimeInterval = 0
        func pass(_ seconds: TimeInterval) { now += seconds; uptime += seconds }
        func look() -> Date {
            defer { pass(jump); jump = 0 }
            return now
        }
    }

    private func make(_ mac: Mac = Mac()) -> (StayAwake, Mac) {
        let awake = StayAwake(world: .init(
            mark: mac.mark, isSleepOff: { mac.sleepOff }, hasLid: { mac.hasLid },
            hasSetupFile: { mac.hasSetupFile }, conditions: { mac.conditions },
            holdAwake: { seconds in
                if mac.refusesHolds { return nil }
                mac.holds.append(FakeHold(seconds))
                return mac.holds.last
            },
            startGuard: { onEvent in
                if mac.startFails { throw CocoaError(.fileNoSuchFile) }
                let link = FakeLink(onEvent)
                mac.links.append(link)
                return link
            }, askForSetup: { answer in
                mac.setupAnswers.append(answer)
                return { mac.closedSetups += 1 }
            }, lockScreen: { mac.locks += 1 }, patience: mac.patience, tick: mac.tick, pause: mac.pause, now: { mac.look() }, uptime: { mac.uptime }, defaults: mac.defaults))
        return (awake, mac)
    }

    /// Events arrive through the main queue.
    private func report(_ event: AwakeGuard.Event?, _ link: FakeLink) async {
        link.onEvent(event)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }

    private func answerSetup(_ isDone: Bool, _ mac: Mac) async {
        mac.setupAnswers.last?(isDone)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }

    private func isStart(_ message: AwakeGuard.Message?) -> Bool { if case .start? = message { true } else { false } }

    func testItIsOnOnlyWhenTheGuardSaysSo() async {
        let (awake, mac) = make()
        awake.turnOn()
        XCTAssertTrue(isStart(mac.links.first?.sent.first))
        XCTAssertNil(awake.until)
        await report(.on, mac.links[0])
        XCTAssertNotNil(awake.until)
    }

    func testItIsOffOnlyWhenTheGuardSaysSo() async {
        let (awake, mac) = make()
        awake.turnOn()
        await report(.on, mac.links[0])
        awake.turnOff()
        XCTAssertEqual(mac.links[0].sent.last, .stop)
        XCTAssertNotNil(awake.until, "still awake until the guard has turned sleep back on")
        await report(.off(.stopped), mac.links[0])
        XCTAssertEqual(awake.phase, .off)
    }

    func testAStopThatFailsShowsAsStuckAndCanBeTriedAgain() async {
        let (awake, mac) = make()
        awake.turnOn()
        await report(.on, mac.links[0])
        awake.turnOff()
        await report(.stuck(.failed), mac.links[0])
        XCTAssertTrue(awake.isStuck)
        XCTAssertNotNil(awake.until)
        awake.turnOff()
        XCTAssertEqual(mac.links[0].sent.filter { $0 == .stop }.count, 2)
        await report(.off(.stopped), mac.links[0])
        XCTAssertEqual(awake.phase, .off)
    }

    func testStoppingWhileItStartsIsNotForgotten() async {
        let (awake, mac) = make()
        awake.turnOn()
        awake.turnOff()
        XCTAssertEqual(mac.links[0].sent.last, .stop)
        await report(.on, mac.links[0])
        if case .ending = awake.phase {} else { XCTFail("\(awake.phase)") }
        await report(.off(.stopped), mac.links[0])
        XCTAssertEqual(awake.phase, .off)
    }

    func testNotOnALowBattery() {
        let (awake, mac) = make()
        mac.power = PowerReading(source: .battery, percent: 20)
        awake.turnOn()
        XCTAssertTrue(mac.links.isEmpty && mac.holds.isEmpty)
        XCTAssertEqual(awake.phase, .off)
        XCTAssertEqual(awake.notice, "Plug in charger")
    }

    /// Before, a Mac that couldn't tell counted as one on a charger.
    func testNotWithoutKnowingAboutTheCharger() {
        let (awake, mac) = make()
        mac.power = PowerReading(source: .unknown)
        XCTAssertThrowsError(try awake.begin(.minutes(60))) { XCTAssertEqual($0 as? StayAwake.StartProblem, .power(.powerUnknown)) }
        awake.turnOn()
        XCTAssertEqual(awake.phase, .off)
        XCTAssertNotEqual(awake.notice, "Plug in charger")
        XCTAssertTrue(mac.links.isEmpty && mac.holds.isEmpty)
    }

    // MARK: Lengths

    func testASessionHasTheLengthThatWasPicked() async throws {
        let (awake, mac) = make()
        try awake.begin(.minutes(30))
        guard case .start(_, let deadline, let seconds, _)? = mac.links[0].sent.first else { return XCTFail("no start") }
        XCTAssertEqual(deadline, mac.now.addingTimeInterval(1800))
        XCTAssertEqual(seconds, 1800)
        XCTAssertEqual(mac.held.map(\.seconds), [1800])
        await report(.on, mac.links[0])
        XCTAssertEqual(awake.session, .init(until: deadline, lid: .covered, allowsBattery: true))
    }

    func testAPlanThatMakesNoSenseChangesNothing() async throws {
        let (awake, mac) = make()
        XCTAssertThrowsError(try awake.begin(.until(mac.now))) { XCTAssertEqual($0 as? StayAwake.StartProblem, .plan(.over)) }
        XCTAssertEqual(awake.phase, .off)
        try awake.begin(.minutes(30))
        await report(.on, mac.links[0])
        let session = awake.session
        XCTAssertThrowsError(try awake.begin(.minutes(100_000))) { XCTAssertEqual($0 as? StayAwake.StartProblem, .plan(.tooLong)) }
        XCTAssertEqual(awake.session, session)
        XCTAssertEqual(mac.held.count, 1)
    }

    func testAnotherEndKeepsTheSameGuard() async throws {
        let (awake, mac) = make()
        try awake.begin(.minutes(30))
        await report(.on, mac.links[0])
        mac.pass(600)
        try awake.begin(.minutes(120))
        XCTAssertEqual(mac.links.count, 1)
        XCTAssertEqual(mac.links[0].sent.last, .change(deadline: mac.now.addingTimeInterval(7200), seconds: 7200, rules: AwakeRules(allowsBattery: true)))
        XCTAssertEqual(awake.session, .init(until: mac.now.addingTimeInterval(7200), lid: .covered, allowsBattery: true))
        XCTAssertEqual(mac.held.map(\.seconds), [7200])
        mac.pass(1800)
        awake.tick()
        XCTAssertNotNil(awake.session, "the first end has passed")
        mac.pass(5400)
        awake.tick()
        XCTAssertEqual(mac.links[0].sent.last, .stop)
        XCTAssertTrue(mac.held.isEmpty)
    }

    func testNoNewSessionWhileTheLastOneEnds() async throws {
        let (awake, mac) = make()
        try awake.begin(.minutes(30))
        await report(.on, mac.links[0])
        awake.turnOff()
        XCTAssertThrowsError(try awake.begin(.minutes(30))) { XCTAssertEqual($0 as? StayAwake.StartProblem, .notOver) }
        await report(.stuck(.failed), mac.links[0])
        XCTAssertThrowsError(try awake.begin(.minutes(30))) { XCTAssertEqual($0 as? StayAwake.StartProblem, .notOver) }
        XCTAssertTrue(awake.isStuck)
        XCTAssertTrue(mac.held.isEmpty)
    }

    func testMacOSRefusingTheAssertionStartsNothing() {
        let (awake, mac) = make()
        mac.refusesHolds = true
        XCTAssertThrowsError(try awake.begin(.minutes(30))) { XCTAssertEqual($0 as? StayAwake.StartProblem, .failed) }
        XCTAssertEqual(awake.phase, .off)
        XCTAssertTrue(mac.links.isEmpty)
    }

    func testAnEndThatComesTooLateForTheGuardStillCounts() async throws {
        let (awake, mac) = make()
        try awake.begin(.minutes(30))
        await report(.on, mac.links[0])
        mac.pass(1800)
        try awake.begin(.minutes(30))
        await report(.off(.deadline), mac.links[0])
        XCTAssertTrue(isStart(mac.links[1].sent.first))
        await report(.on, mac.links[1])
        XCTAssertEqual(awake.session, .init(until: mac.now.addingTimeInterval(1800), lid: .covered, allowsBattery: true))
        XCTAssertEqual(mac.held.count, 1)
        mac.pass(1800)
        await report(.off(.deadline), mac.links[1])
        XCTAssertEqual(awake.phase, .off)
    }

    // MARK: What is shown

    func testAReasonIsShownOnlyOnceItIsOver() async throws {
        let (awake, mac) = make()
        try awake.begin(.minutes(60), allowsBattery: false)
        await report(.on, mac.links[0])
        mac.power.source = .battery
        awake.tick()
        XCTAssertNil(awake.notice, "still awake")
        await report(.stuck(.failed), mac.links[0])
        XCTAssertNil(awake.notice)
        XCTAssertTrue(awake.isStuck)
        await report(.off(.stopped), mac.links[0])
        XCTAssertEqual(awake.notice, "Ended: unplugged")
        mac.power.source = .charger
        try awake.begin(.minutes(60))
        XCTAssertNil(awake.notice, "that was the last session")
    }

    func testASessionIsShownInPlaceOfSleepThatWasOffBefore() throws {
        let (awake, mac) = make()
        mac.hasLid = false
        mac.sleepOff = true
        awake.start()
        XCTAssertTrue(awake.isSleepOffElsewhere)
        try awake.begin(.minutes(60))
        XCTAssertFalse(awake.isSleepOffElsewhere)
        awake.turnOff()
        XCTAssertTrue(awake.isSleepOffElsewhere)
    }

    // MARK: The iPhone

    func testAnOlderIPhoneIsShownOnlyASessionThatOutlastsAClosedLid() async throws {
        let (awake, mac) = make()
        try awake.begin(.minutes(60))
        XCTAssertNil(StayAwake.report(awake.phase)?.sessionEnd(now: mac.now))
        await report(.notStarted(.needsSetup), mac.links[0])
        await answerSetup(false, mac)
        XCTAssertNil(StayAwake.report(awake.phase)?.until, "all that an older iPhone reads")
        XCTAssertEqual(StayAwake.report(awake.phase)?.lidOpenUntil, awake.until)
        try awake.begin(.minutes(60))
        await report(.on, mac.links[1])
        XCTAssertEqual(StayAwake.report(awake.phase)?.until, awake.until)
        XCTAssertNil(StayAwake.report(awake.phase)?.lidOpenUntil)
    }

    func testTheIPhoneIsToldAboutTheBatteryAndAboutSleepThatIsStuck() async throws {
        let (awake, mac) = make()
        mac.hasLid = false
        try awake.begin(.minutes(60), allowsBattery: false)
        XCTAssertNil(StayAwake.report(awake.phase)?.battery)
        try awake.begin(.minutes(60), allowsBattery: true)
        XCTAssertEqual(StayAwake.report(awake.phase)?.battery, true)
        XCTAssertEqual(StayAwake.report(.stuck(until: mac.now))?.stuck, true)
        XCTAssertNil(StayAwake.report(.off)?.stuck)
        XCTAssertNil(StayAwake.report(.off)?.until)
    }

    func testTheIPhoneStartsASessionAndHearsWhatCameOfIt() async throws {
        let (awake, mac) = make()
        async let first = awake.set(until: mac.now.addingTimeInterval(3600), allowsBattery: false)
        while mac.links.isEmpty { await Task.yield() }
        await report(.on, mac.links[0])
        let answer = await first
        XCTAssertEqual(answer, LinkAnswer.done)
        XCTAssertEqual(awake.until, mac.now.addingTimeInterval(3600))
    }

    func testTheIPhoneHearsWhyASessionDidNotStart() async throws {
        let (awake, mac) = make()
        mac.hasLid = false
        let anHour = mac.now.addingTimeInterval(3600)
        func answer(until: Date? = nil, battery: Bool = false) async -> String {
            await awake.set(until: until ?? anHour, allowsBattery: battery)
        }
        var result = await answer(until: mac.now.addingTimeInterval(-1))
        XCTAssertEqual(result, LinkAnswer.late)
        result = await answer(until: mac.now.addingTimeInterval(AwakePlan.longest + Link.clockSkew))
        XCTAssertEqual(result, LinkAnswer.badTime, "the Mac checks the length itself")
        XCTAssertNil(awake.session)
        mac.power = PowerReading(source: .battery, percent: 80)
        result = await answer()
        XCTAssertEqual(result, LinkAnswer.unplugged)
        mac.power = PowerReading(source: .battery, percent: AwakePlan.lowBattery)
        result = await answer(battery: true)
        XCTAssertEqual(result, LinkAnswer.batteryLow)
        XCTAssertNil(awake.session)
        mac.power = PowerReading(source: .battery, percent: 80)
        result = await answer(battery: true)
        XCTAssertEqual(result, LinkAnswer.done)
        // The iPhone's clock is a little ahead.
        result = await answer(until: mac.now.addingTimeInterval(AwakePlan.longest + 10), battery: true)
        XCTAssertEqual(result, LinkAnswer.done)
        XCTAssertEqual(awake.until, mac.now.addingTimeInterval(AwakePlan.longest))
    }

    /// The answer to the iPhone when the guard says nothing in time.
    private func answerWithoutGuard(_ awake: StayAwake, _ mac: Mac, until end: Date, meanwhile: () throws -> Void = {}) async throws -> String {
        let links = mac.links.count
        async let answer = awake.set(until: end, allowsBattery: false)
        while mac.links.count == links, awake.session?.until != end { await Task.yield() }
        try meanwhile()
        mac.uptime += 44
        try await Task.sleep(nanoseconds: 500_000_000)
        mac.uptime += 2
        return await answer
    }

    func testAStartThatTheIPhoneHeardHadFailedDoesNotGoOn() async throws {
        let (awake, mac) = make()
        let anHour = mac.now.addingTimeInterval(3600)
        var answer = try await answerWithoutGuard(awake, mac, until: anHour)
        XCTAssertEqual(answer, LinkAnswer.failed, "the guard hangs")
        XCTAssertNil(awake.session)
        XCTAssertNil(StayAwake.report(awake.phase)?.sessionEnd(now: mac.now), "the iPhone doesn't get to see it as one that runs")
        XCTAssertTrue(mac.held.isEmpty)
        XCTAssertEqual(mac.links[0].sent.last, .stop)
        XCTAssertNil(awake.changedHere, "nobody did anything at this Mac")
        answer = await awake.set(until: anHour, allowsBattery: false)
        XCTAssertEqual(answer, LinkAnswer.notOver)
        // It answers after all.
        await report(.on, mac.links[0])
        XCTAssertNil(awake.session)
        XCTAssertTrue(mac.held.isEmpty)
        await report(.off(.stopped), mac.links[0])
        XCTAssertEqual(awake.phase, .off)
    }

    func testAChangeThatTheIPhoneHeardHadFailedLeavesTheSessionAlone() async throws {
        let (awake, mac) = make()
        try awake.begin(.minutes(30))
        let answer = try await answerWithoutGuard(awake, mac, until: mac.now.addingTimeInterval(3600))
        XCTAssertEqual(answer, LinkAnswer.failed)
        XCTAssertNotNil(awake.session, "it was there before")
    }

    func testAStartThatSomeoneTookOverAtTheMacGoesOn() async throws {
        let (awake, mac) = make()
        let answer = try await answerWithoutGuard(awake, mac, until: mac.now.addingTimeInterval(3600)) { try awake.begin(.minutes(30)) }
        XCTAssertEqual(answer, LinkAnswer.failed)
        XCTAssertEqual(awake.session?.until, mac.now.addingTimeInterval(1800))
    }

    func testOnlyWhatSomeoneDoesAtThisMacCountsAsDoneHere() async throws {
        let (awake, mac) = make()
        mac.hasLid = false
        awake.turnOn(needsClosedLid: true)
        XCTAssertNotNil(awake.session)
        _ = await awake.set(until: mac.now.addingTimeInterval(3600), allowsBattery: false)
        _ = await awake.end()
        XCTAssertEqual(awake.phase, .off)
        XCTAssertNil(awake.changedHere)
        XCTAssertThrowsError(try awake.begin(.minutes(0)))
        XCTAssertNil(awake.changedHere)

        try awake.begin(.minutes(60))
        XCTAssertEqual(awake.changedHere, mac.now)
        mac.pass(60)
        try awake.begin(.minutes(30))
        XCTAssertEqual(awake.changedHere, mac.now)
        let changed = mac.now
        mac.pass(1800)
        awake.tick() // It ends by itself.
        XCTAssertEqual(awake.phase, .off)
        XCTAssertEqual(awake.changedHere, changed)
        awake.turnOff()
        XCTAssertEqual(awake.changedHere, mac.now)
        mac.pass(1)
        awake.restoreNormalSleep()
        XCTAssertEqual(awake.changedHere, mac.now)
    }

    func testWhatSomeoneDidHereIsRememberedAfterARestartOfKeynod() async throws {
        let (awake, mac) = make()
        mac.hasLid = false
        awake.stop()
        XCTAssertNil(awake.changedHere, "nothing was ended")
        try awake.begin(.minutes(60))
        mac.pass(10)
        awake.stop() // Quitting ends the session.
        let (again, _) = make(mac)
        again.start()
        XCTAssertEqual(again.changedHere, mac.now)
    }

    func testSleepFromTheIPhoneNeedsAMacThatCanSleep() async {
        let (awake, mac) = make()
        var canSleep = await awake.letSleep()
        XCTAssertTrue(canSleep)
        mac.sleepOff = true // By another app.
        canSleep = await awake.letSleep()
        XCTAssertFalse(canSleep)
        mac.sleepOff = false
        canSleep = await awake.letSleep()
        XCTAssertTrue(canSleep)
    }

    // MARK: With and without a lid

    func testAMacWithoutALidNeedsNoGuardAndNoSetup() async throws {
        let (awake, mac) = make()
        mac.hasLid = false
        try awake.begin(.minutes(60))
        XCTAssertTrue(mac.links.isEmpty)
        XCTAssertEqual(awake.session?.lid, .covered)
        XCTAssertNotNil(awake.until)
        mac.pass(3599)
        awake.tick()
        XCTAssertNotNil(awake.session)
        mac.pass(1)
        awake.tick()
        XCTAssertEqual(awake.phase, .off)
        XCTAssertTrue(mac.held.isEmpty)
        XCTAssertTrue(mac.links.isEmpty)
    }

    func testWithoutTheRuleItLastsWhileTheLidIsOpen() async throws {
        let (awake, mac) = make()
        try awake.begin(.minutes(60))
        await report(.notStarted(.needsSetup), mac.links[0])
        await report(nil, mac.links[0])
        await answerSetup(false, mac)
        XCTAssertEqual(awake.session?.lid, .mustStayOpen(.needsSetup))
        XCTAssertNotNil(awake.until)
        XCTAssertTrue(awake.needsSetup)
        XCTAssertEqual(mac.held.count, 1)
        awake.turnOff()
        XCTAssertEqual(awake.phase, .off)
        XCTAssertTrue(mac.held.isEmpty)
        XCTAssertEqual(mac.links.count, 1)
    }

    func testTheRuleCanBeAddedDuringASession() async throws {
        let (awake, mac) = make()
        try awake.begin(.minutes(60))
        await report(.notStarted(.needsSetup), mac.links[0])
        await answerSetup(false, mac)
        try awake.begin(.minutes(60))
        XCTAssertTrue(isStart(mac.links[1].sent.first))
        XCTAssertEqual(awake.session?.lid, .mustStayOpen(.needsSetup), "until the guard says otherwise")
        await report(.on, mac.links[1])
        XCTAssertEqual(awake.session?.lid, .covered)
        XCTAssertFalse(awake.needsSetup)
    }

    // MARK: Setup

    func testTheSetupIsAskedForOnlyWhereItIsNeeded() {
        let (laptop, mac) = make()
        laptop.lookAtSetup()
        XCTAssertEqual(laptop.setup, .unknown, "the file is there")
        mac.hasSetupFile = false
        laptop.lookAtSetup()
        XCTAssertEqual(laptop.setup, .missing(nil))
        let (desktop, other) = make()
        other.hasLid = false
        other.hasSetupFile = false
        desktop.lookAtSetup()
        XCTAssertFalse(desktop.needsSetup)
        desktop.checkSetup()
        XCTAssertTrue(mac.links.isEmpty && other.links.isEmpty)
    }

    func testASetupThatWasJustDoneIsNoticed() async {
        let (awake, mac) = make()
        mac.hasSetupFile = false
        awake.lookAtSetup()
        awake.lookAtSetup()
        XCTAssertTrue(mac.links.isEmpty)
        mac.hasSetupFile = true
        awake.lookAtSetup()
        XCTAssertEqual(mac.links.map(\.sent), [[.check]])
        await report(.ready, mac.links[0])
        XCTAssertEqual(awake.setup, .ready)
    }

    func testTurningSleepOnDoesntLeaveACheckHanging() async {
        let (awake, mac) = make()
        awake.checkSetup()
        awake.restoreNormalSleep()
        XCTAssertEqual(mac.links.last?.sent, [.restore(anyones: true)])
        await report(.ready, mac.links[0])
        await report(.off(.restored), mac.links[1])
        XCTAssertEqual(awake.setup, .unknown)
        XCTAssertEqual(awake.phase, .off)
    }

    func testCheckingTheSetupStartsNoSession() async {
        let (awake, mac) = make()
        mac.hasSetupFile = false
        awake.lookAtSetup()
        awake.checkSetup()
        awake.checkSetup()
        XCTAssertEqual(mac.links.map(\.sent), [[.check]])
        XCTAssertEqual(awake.setup, .checking)
        await report(.notStarted(.needsSetup), mac.links[0])
        XCTAssertEqual(awake.setup, .missing(.needsSetup))
        XCTAssertNil(awake.notice)
        awake.checkSetup()
        await report(.ready, mac.links[1])
        XCTAssertEqual(awake.setup, .ready)
        XCTAssertEqual(awake.phase, .off)
        XCTAssertTrue(mac.holds.isEmpty)
    }

    func testACheckThatDiesIsNoYes() async {
        let (awake, mac) = make()
        awake.checkSetup()
        await report(nil, mac.links[0])
        XCTAssertEqual(awake.setup, .missing(.failed))
        mac.startFails = true
        awake.checkSetup()
        XCTAssertEqual(awake.setup, .missing(.failed))
    }

    func testCheckingDuringASessionCoversTheLid() async throws {
        let (awake, mac) = make()
        try awake.begin(.minutes(60))
        await report(.notStarted(.needsSetup), mac.links[0])
        await answerSetup(false, mac)
        let end = awake.until
        awake.checkSetup()
        XCTAssertTrue(isStart(mac.links[1].sent.first))
        XCTAssertNotNil(awake.until)
        await report(.on, mac.links[1])
        XCTAssertEqual(awake.session?.lid, .covered)
        XCTAssertEqual(awake.until, end)
        XCTAssertEqual(awake.setup, .ready)
        XCTAssertEqual(mac.held.count, 1)
    }

    func testASessionDoesntWaitForACheck() async throws {
        let (awake, mac) = make()
        awake.checkSetup()
        try awake.begin(.minutes(60))
        XCTAssertTrue(isStart(mac.links[1].sent.first))
        await report(.ready, mac.links[0])
        XCTAssertEqual(awake.session?.lid, .asking, "that was the check")
        await report(.on, mac.links[1])
        XCTAssertEqual(awake.setup, .ready)
    }

    func testTheRuleNamesTheUserInAWaySudoReads() {
        let plain = StayAwake.setupScript(user: "jane", id: 501)
        XCTAssertEqual(plain, "echo 'jane ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0'"
            + " | VISUAL='/usr/bin/tee -a' EDITOR='/usr/bin/tee -a' /usr/sbin/visudo -f /etc/sudoers.d/keynod-pmset",
            "adds a line, and leaves another account's")
        for user in ["CORP\\jane", "jane doe", "jane'; rm -rf ~; '", "jane\" & \"", "jane\n", "ALL", "%admin", "#501", ""] {
            let script = StayAwake.setupScript(user: user, id: 502)
            XCTAssertTrue(script.hasPrefix("echo '#502 ALL=(root)"), user)
            XCTAssertFalse(script.contains("\"") || script.contains("\\") || script.contains("\n"), "it goes into AppleScript as it is")
        }
    }

    func testTheFirstStartAsksForThePasswordAndThenCoversTheLid() async throws {
        let (awake, mac) = make()
        try awake.begin(.minutes(60))
        await report(.notStarted(.needsSetup), mac.links[0])
        await report(nil, mac.links[0])
        XCTAssertEqual(mac.setupAnswers.count, 1)
        XCTAssertEqual(awake.setup, .asking)
        XCTAssertEqual(awake.session?.lid, .asking)
        XCTAssertEqual(mac.held.count, 1)
        try awake.begin(.minutes(30))
        XCTAssertEqual(mac.links.count, 1, "the answer starts the guard")
        await answerSetup(true, mac)
        guard case .start(_, _, let seconds, let rules)? = mac.links[1].sent.first else { return XCTFail("no start") }
        XCTAssertEqual(seconds, 1800)
        XCTAssertTrue(rules.allowsBattery)
        await report(.on, mac.links[1])
        XCTAssertEqual(awake.session?.lid, .covered)
        XCTAssertEqual(awake.setup, .ready)
        XCTAssertEqual(mac.setupAnswers.count, 1)
    }

    func testARuleThatDoesntHelpIsntAskedForAgain() async throws {
        let (awake, mac) = make()
        try awake.begin(.minutes(60))
        await report(.notStarted(.needsSetup), mac.links[0])
        await answerSetup(true, mac)
        await report(.notStarted(.needsSetup), mac.links[1])
        XCTAssertEqual(mac.setupAnswers.count, 1)
        XCTAssertEqual(awake.session?.lid, .mustStayOpen(.needsSetup))
    }

    func testANoForASessionThatStartedMeanwhileIsANo() async throws {
        let (awake, mac) = make()
        mac.hasSetupFile = false
        awake.setUp()
        try awake.begin(.minutes(60))
        await answerSetup(false, mac)
        XCTAssertEqual(mac.setupAnswers.count, 1)
        XCTAssertEqual(awake.session?.lid, .mustStayOpen(.needsSetup))
    }

    func testStoppingTakesThePasswordDialogBack() async throws {
        let (awake, mac) = make()
        try awake.begin(.minutes(60))
        await report(.notStarted(.needsSetup), mac.links[0])
        awake.turnOff()
        XCTAssertEqual(awake.phase, .off)
        XCTAssertEqual(mac.closedSetups, 1)
        XCTAssertTrue(awake.needsSetup)
        await answerSetup(true, mac)
        XCTAssertEqual(awake.phase, .off, "an answer that comes too late starts nothing")
        XCTAssertEqual(mac.links.count, 1)
    }

    func testTheSetupCanBeDoneLater() async throws {
        let (awake, mac) = make()
        try awake.begin(.minutes(60))
        await report(.notStarted(.needsSetup), mac.links[0])
        await answerSetup(false, mac)
        XCTAssertEqual(awake.session?.lid, .mustStayOpen(.needsSetup))
        awake.setUp()
        XCTAssertNotNil(awake.until, "the session goes on meanwhile")
        await answerSetup(true, mac)
        await report(.on, mac.links[1])
        XCTAssertEqual(awake.session?.lid, .covered)
    }

    func testNobodyIsAskedForAPasswordFromTheIPhone() async {
        let (awake, mac) = make()
        async let answer = awake.set(until: mac.now.addingTimeInterval(3600), allowsBattery: true)
        while mac.links.isEmpty { await Task.yield() }
        await report(.notStarted(.needsSetup), mac.links[0])
        let result = await answer
        XCTAssertEqual(result, LinkAnswer.done)
        XCTAssertEqual(awake.session?.lid, .mustStayOpen(.needsSetup))
        XCTAssertTrue(mac.setupAnswers.isEmpty)
    }

    /// Someone with an iPhone can't see that the lid has to stay open.
    func testTheIPhoneGetsNoSessionThatAClosedLidEnds() async {
        let (awake, mac) = make()
        awake.turnOn(needsClosedLid: true)
        XCTAssertNil(awake.until)
        await report(.notStarted(.needsSetup), mac.links[0])
        XCTAssertEqual(awake.phase, .off)
        XCTAssertEqual(awake.notice, "Setup needed")
        XCTAssertTrue(mac.held.isEmpty)
        awake.turnOn()
        await report(.notStarted(.needsSetup), mac.links[1])
        XCTAssertNotNil(awake.until, "the next one at the Mac may")
    }

    // MARK: On battery

    func testTheBatteryIsAllowedUnlessSomeoneSaysNo() async throws {
        let (awake, mac) = make()
        try awake.begin(.minutes(60))
        await report(.on, mac.links[0])
        XCTAssertEqual(awake.session?.allowsBattery, true)
        mac.power = PowerReading(source: .battery, percent: 80)
        awake.tick()
        XCTAssertNotNil(awake.session, "unplugging changes nothing")
        awake.turnOff()
        await report(.off(.stopped), mac.links[0])
        XCTAssertThrowsError(try awake.begin(.minutes(60), allowsBattery: false)) {
            XCTAssertEqual($0 as? StayAwake.StartProblem, .power(.unplugged))
        }
        awake.turnOn()
        guard case .start(_, _, _, let rules)? = mac.links[1].sent.first else { return XCTFail("no start") }
        XCTAssertTrue(rules.allowsBattery, "that no was for one session")
    }

    func testExtendingKeepsTheChoice() async throws {
        let (awake, mac) = make()
        try awake.begin(.minutes(60), allowsBattery: true)
        await report(.on, mac.links[0])
        mac.power = PowerReading(source: .battery, percent: 50)
        try awake.begin(.minutes(120))
        XCTAssertEqual(mac.links[0].sent.last, .change(deadline: mac.now.addingTimeInterval(7200), seconds: 7200, rules: AwakeRules(allowsBattery: true)))
        XCTAssertThrowsError(try awake.begin(.minutes(30), allowsBattery: false), "that would end it") {
            XCTAssertEqual($0 as? StayAwake.StartProblem, .power(.unplugged))
        }
        XCTAssertEqual(awake.session?.allowsBattery, true)
        XCTAssertEqual(mac.held.map(\.seconds), [7200])
    }

    func testALowBatteryEndsItWithoutAGuardToo() async throws {
        let (awake, mac) = make()
        mac.power = PowerReading(source: .battery, percent: 25)
        try awake.begin(.minutes(60), allowsBattery: true)
        await report(.notStarted(.needsSetup), mac.links[0])
        awake.tick()
        XCTAssertNotNil(awake.session)
        mac.power.percent = 20
        awake.tick()
        XCTAssertEqual(awake.phase, .off)
        XCTAssertEqual(awake.notice, "Ended: battery low")
    }

    func testHeatEndsItWithoutAGuardToo() throws {
        let (awake, mac) = make()
        mac.hasLid = false
        try awake.begin(.minutes(60))
        mac.conditions.heat = .critical
        awake.tick()
        XCTAssertEqual(awake.phase, .off)
        XCTAssertEqual(awake.notice, "Ended: the Mac got too hot")
    }

    func testTheNextGuardMayUseTheBatteryToo() async throws {
        let (awake, mac) = make()
        try awake.begin(.minutes(60), allowsBattery: true)
        await report(.on, mac.links[0])
        mac.mark.exists = true
        await report(nil, mac.links[0])
        guard case .start(_, _, _, let rules)? = mac.links[1].sent.first else { return XCTFail("no start") }
        XCTAssertTrue(rules.allowsBattery)
    }

    func testAHotMacStartsNothing() {
        let (awake, mac) = make()
        mac.conditions.heat = .critical
        XCTAssertThrowsError(try awake.begin(.minutes(60))) { XCTAssertEqual($0 as? StayAwake.StartProblem, .power(.hot)) }
        XCTAssertTrue(mac.links.isEmpty && mac.holds.isEmpty)
    }

    // MARK: Power during a session

    func testUnpluggingEndsItWithoutAGuardToo() throws {
        let (awake, mac) = make()
        mac.hasLid = false
        try awake.begin(.minutes(60), allowsBattery: false)
        mac.power.source = .battery
        awake.tick()
        XCTAssertEqual(awake.phase, .off)
        XCTAssertEqual(awake.notice, "Ended: unplugged")
    }

    func testTheGuardSaysWhyItEnded() async throws {
        let (awake, mac) = make()
        try awake.begin(.minutes(60))
        await report(.on, mac.links[0])
        await report(.off(.unplugged), mac.links[0])
        XCTAssertEqual(awake.phase, .off)
        XCTAssertEqual(awake.notice, "Ended: unplugged")
        XCTAssertTrue(mac.held.isEmpty)
    }

    func testOneFailedPowerReadingEndsNothing() throws {
        let (awake, mac) = make()
        mac.hasLid = false
        try awake.begin(.minutes(60), allowsBattery: false)
        mac.power.source = .unknown
        awake.tick()
        XCTAssertNotNil(awake.session)
        awake.tick()
        XCTAssertEqual(awake.phase, .off)
    }

    func testSettingTheClockBackDoesntMakeItLonger() throws {
        let (awake, mac) = make()
        mac.hasLid = false
        try awake.begin(.minutes(60))
        XCTAssertNotNil(awake.session)
        mac.now -= 7200
        mac.uptime += 3600
        awake.tick()
        XCTAssertEqual(awake.phase, .off)
    }

    func testAfterSettingTheClockBackTheEndIsStillTheRightTimeAway() throws {
        let (awake, mac) = make()
        mac.hasLid = false
        try awake.begin(.minutes(60))
        mac.pass(600)
        mac.now -= 7200
        awake.tick()
        let left = try XCTUnwrap(awake.until).timeIntervalSince(mac.now)
        XCTAssertEqual(left, 3000, accuracy: 0.01)
        try awake.begin(.until(mac.now.addingTimeInterval(left + 900)))
        mac.pass(3899)
        awake.tick()
        XCTAssertNotNil(awake.session)
        mac.pass(1)
        awake.tick()
        XCTAssertEqual(awake.phase, .off, "15 minutes more, not two hours and 15")
    }

    /// Someone tries something with another date, and turns the automatic time on again.
    func testAClockThatIsPutRightAgainEndsNothing() async throws {
        let (awake, mac) = make()
        try awake.begin(.minutes(60))
        let end = mac.now.addingTimeInterval(3600)
        await report(.on, mac.links[0])
        mac.pass(600)
        mac.now -= 7200
        awake.tick()
        XCTAssertEqual(try XCTUnwrap(awake.until).timeIntervalSince(mac.now), 3000, accuracy: 1)
        // A guard that takes over meanwhile gets the end that was picked too.
        (mac.mark.exists, mac.sleepOff) = (true, true)
        await report(nil, mac.links[0])
        guard case .start(_, let deadline, let seconds, _)? = mac.links[1].sent.first else { return XCTFail("no new guard") }
        XCTAssertEqual(deadline, end)
        XCTAssertEqual(seconds, 3000, accuracy: 1)
        await report(.on, mac.links[1])
        mac.pass(10)
        mac.now += 7200
        awake.tick()
        XCTAssertEqual(awake.until, end, "49 minutes are left")
        mac.pass(3000)
        awake.tick()
        XCTAssertNil(awake.session)
    }

    func testAnEndMoreThanADayAwayIsShownWithItsDay() throws {
        let (awake, mac) = make()
        mac.hasLid = false
        try awake.begin(.minutes(30))
        let soon = awake.untilText
        XCTAssertEqual(soon, awake.until.map { AwakeText.clock($0) })
        try awake.begin(.minutes(24 * 60 + 30))
        XCTAssertNotEqual(awake.untilText, soon)
    }

    func testAClockThatIsPutRightByASecondMovesNothing() throws {
        let (awake, mac) = make()
        mac.hasLid = false
        try awake.begin(.minutes(60))
        let until = awake.until
        mac.now -= 1
        awake.tick()
        XCTAssertEqual(awake.until, until)
    }

    // MARK: Without anyone calling `tick`

    func testTheEndComesByItself() async throws {
        let (awake, mac) = make()
        mac.hasLid = false
        mac.jump = 59.9
        try awake.begin(.minutes(1))
        XCTAssertNotNil(awake.session)
        mac.pass(0.1)
        await wait(until: awake.phase == .off)
    }

    func testAndAfterALookThatFoundNothing() async throws {
        let (awake, mac) = make()
        mac.hasLid = false
        try awake.begin(.minutes(60))
        mac.pass(3599.9)
        awake.tick()
        XCTAssertNotNil(awake.session)
        mac.pass(0.1)
        await wait(until: awake.phase == .off)
    }

    func testAllowingTheBatteryDuringASessionCounts() throws {
        let (awake, mac) = make()
        mac.hasLid = false
        try awake.begin(.minutes(60))
        try awake.begin(.minutes(60), allowsBattery: true)
        mac.power = PowerReading(source: .battery, percent: 80)
        awake.tick()
        XCTAssertNotNil(awake.session)
    }

    func testARefusedExtensionLeavesTheSessionAlone() throws {
        let (awake, mac) = make()
        mac.hasLid = false
        try awake.begin(.minutes(60))
        let until = awake.until
        mac.refusesHolds = true
        XCTAssertThrowsError(try awake.begin(.minutes(90)))
        XCTAssertEqual(awake.until, until)
        XCTAssertEqual(mac.held.count, 1)
    }

    /// The Mac worked alone, and someone comes back in the morning.
    func testWhyItEndedStaysUntilTheNextSession() throws {
        let (awake, mac) = make()
        mac.hasLid = false
        try awake.begin(.minutes(60), allowsBattery: false)
        mac.pass(600)
        mac.power = PowerReading(source: .battery)
        awake.tick()
        XCTAssertEqual(awake.notice, "Ended: unplugged")
        XCTAssertEqual(awake.ended, .init(why: "Ended: unplugged", at: mac.now))
        awake.sawTheEnd()
        XCTAssertNil(awake.notice)
        XCTAssertNotNil(awake.ended, "the panel goes on showing it")
        mac.power = PowerReading(source: .charger)
        try awake.begin(.minutes(60))
        XCTAssertNil(awake.ended)
        awake.turnOff()
        XCTAssertNil(awake.notice)
        XCTAssertNil(awake.ended, "nothing to say about an end that was asked for")
    }

    // MARK: Closing the lid

    func testClosingTheLidLocksTheScreenOnceEachTime() async {
        let (awake, mac) = make()
        awake.turnOn()
        await report(.on, mac.links[0])
        awake.tick()
        XCTAssertEqual(mac.locks, 0)
        mac.conditions.isLidClosed = true
        mac.conditions.closedLidWantsSleep = true
        awake.tick()
        awake.tick()
        XCTAssertEqual(mac.locks, 1, "someone may have unlocked it from afar")
        mac.conditions.isLidClosed = false
        mac.conditions.closedLidWantsSleep = false
        awake.tick()
        mac.conditions.closedLidWantsSleep = true
        awake.tick()
        XCTAssertEqual(mac.locks, 2)
        XCTAssertNotNil(awake.session)
    }

    /// Every change puts off the next look at the lid.
    func testAChangeDoesNotPutOffTheLock() async throws {
        let (awake, mac) = make()
        try awake.begin(.minutes(30))
        await report(.on, mac.links[0])
        (mac.conditions.isLidClosed, mac.conditions.closedLidWantsSleep) = (true, true)
        try awake.begin(.minutes(60))
        XCTAssertEqual(mac.locks, 1)
    }

    /// The Mac doesn't sleep then either, so nothing else would ask for the password.
    func testAClosedMacIsLockedAlsoWhileSleepIsStuckOff() async throws {
        let (awake, mac) = make()
        try awake.begin(.minutes(60))
        await report(.on, mac.links[0])
        (mac.mark.exists, mac.sleepOff) = (true, true)
        awake.turnOff()
        await report(.stuck(.needsSetup), mac.links[0])
        awake.tick()
        XCTAssertEqual(mac.locks, 0, "the lid is open")
        (mac.conditions.isLidClosed, mac.conditions.closedLidWantsSleep) = (true, true)
        awake.tick()
        await report(.stuck(.needsSetup), mac.links[0])
        awake.tick()
        XCTAssertEqual(mac.locks, 1)
        (mac.mark.exists, mac.sleepOff) = (false, false)
        await report(.off(.stopped), mac.links[0])
        XCTAssertEqual(awake.phase, .off)
        XCTAssertNil(awake.ended, "somebody asked for that")
    }

    /// By itself, without anyone calling `tick`.
    func testItGoesOnLookingAtTheLidWhileSleepIsStuckOff() async throws {
        let mac = Mac()
        mac.tick = 0.05
        let (awake, _) = make(mac)
        try awake.begin(.minutes(60))
        await report(.on, mac.links[0])
        (mac.mark.exists, mac.sleepOff) = (true, true)
        awake.turnOff()
        await report(.stuck(.failed), mac.links[0])
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(mac.locks, 0)
        (mac.conditions.isLidClosed, mac.conditions.closedLidWantsSleep) = (true, true)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(mac.locks, 1)
    }

    /// The mark can't be removed. The Mac was put to sleep after the session, and someone woke it up again from afar.
    func testLookingAgainDoesNotPutTheMacToSleep() async throws {
        for isOffAgain in [false, true] {
            let mac = Mac()
            mac.pause = 0.05
            let (awake, _) = make(mac)
            try awake.begin(.minutes(60))
            await report(.on, mac.links[0])
            (mac.mark.exists, mac.sleepOff) = (true, false)
            awake.turnOff()
            await report(.off(.stopped), mac.links[0])
            mac.sleepOff = isOffAgain
            try await Task.sleep(nanoseconds: 300_000_000)
            XCTAssertEqual(mac.links.count, 2)
            XCTAssertEqual(mac.links.last?.sent, isOffAgain ? [.restore(anyones: false)] : [.restore(anyones: false), .skipSleep])
        }
    }

    func testAQuickLookDoesNotLeaveAClosedMacUnlocked() async {
        let (awake, mac) = make()
        awake.turnOn()
        await report(.on, mac.links[0])
        mac.conditions.closedLidWantsSleep = true
        awake.tick()
        XCTAssertEqual(mac.locks, 1)
        // From afar, with the lid still closed.
        awake.screenWasUnlocked()
        awake.tick()
        XCTAssertEqual(mac.locks, 1)
        // Opened, unlocked and closed again between two looks at the lid.
        mac.conditions.closedLidWantsSleep = false
        awake.screenWasUnlocked()
        mac.conditions.closedLidWantsSleep = true
        awake.tick()
        XCTAssertEqual(mac.locks, 2)
    }

    func testAClosedMacThatDrivesADisplayIsNotLocked() async {
        let (awake, mac) = make()
        awake.turnOn()
        await report(.on, mac.links[0])
        mac.conditions.isLidClosed = true
        awake.tick()
        XCTAssertEqual(mac.locks, 0, "without a session it wouldn't sleep either")
    }

    func testAMacThatFallsAsleepWhenClosedLocksByItself() async {
        let (awake, mac) = make()
        awake.turnOn()
        mac.conditions.closedLidWantsSleep = true
        awake.tick()
        XCTAssertEqual(mac.locks, 0, "nothing covers the lid yet")
        await report(.on, mac.links[0])
        XCTAssertEqual(mac.locks, 1)
        let (other, second) = make()
        other.turnOn()
        await report(.notStarted(.needsSetup), second.links[0])
        second.conditions.closedLidWantsSleep = true
        other.tick()
        XCTAssertEqual(second.locks, 0)
    }

    func testTryingAgainDuringASessionDoesntBlameTheSetup() async throws {
        let (awake, mac) = make()
        try awake.begin(.minutes(60))
        await report(.notStarted(.takenByOther), mac.links[0])
        awake.checkSetup()
        await report(.notStarted(.takenByOther), mac.links[1])
        XCTAssertEqual(awake.session?.lid, .mustStayOpen(.takenByOther))
        awake.turnOff()
        XCTAssertFalse(awake.needsSetup)
        XCTAssertEqual(awake.setup, .unknown)
    }

    // MARK: The menu bar

    func testTheMenuBarTellsTheKindsOfSessionsApart() {
        let until = Date()
        func sign(_ lid: StayAwake.Session.Lid) -> StayAwake.Sign { StayAwake.sign(.on(.init(until: until, lid: lid))) }
        XCTAssertEqual(sign(.asking), .off)
        XCTAssertEqual(sign(.covered), .awake)
        XCTAssertEqual(sign(.mustStayOpen(.needsSetup)), .lidOpen)
        XCTAssertEqual(StayAwake.sign(.off), .off)
        XCTAssertEqual(StayAwake.sign(.ending(until: nil)), .ending, "undoing what an earlier run left")
        XCTAssertEqual(StayAwake.sign(.ending(until: until)), .awake)
        XCTAssertEqual(StayAwake.sign(.stuck(until: nil)), .stuck)
    }

    /// One `sudo` that takes too long is enough for that.
    func testASessionThatNoGuardCouldGoOnWithSaysSo() async throws {
        for hasBegun in [false, true] {
            let (awake, mac) = make()
            try awake.begin(.minutes(480))
            if hasBegun { await report(.on, mac.links[0]) }
            (mac.mark.exists, mac.sleepOff) = (true, true)
            if hasBegun { await report(nil, mac.links[0]) }
            await report(.stuck(.failed), try XCTUnwrap(mac.links.last))
            (mac.mark.exists, mac.sleepOff) = (false, false)
            await report(.off(.restored), try XCTUnwrap(mac.links.last))
            XCTAssertEqual(awake.phase, .off)
            XCTAssertEqual(awake.ended?.why, "Ended by a problem")
            try awake.begin(.minutes(1))
            await report(.on, try XCTUnwrap(mac.links.last))
            mac.pass(60)
            await report(.off(.deadline), try XCTUnwrap(mac.links.last))
            XCTAssertEqual(awake.phase, .off)
            XCTAssertNil(awake.ended, "the next one went well")
        }
    }

    func testAGuardThatWasAskedToEndIsAProblemWorthSaying() async {
        let (awake, mac) = make()
        awake.turnOn()
        await report(.on, mac.links[0])
        await report(.off(.signal), mac.links[0])
        XCTAssertEqual(awake.phase, .off)
        XCTAssertEqual(awake.notice, "Ended by a problem")
    }

    /// The first guard was killed, the second can't start, and nobody can say whether sleep is on.
    func testASettingThatCantBeReadIsNotTakenForOn() async {
        let (awake, mac) = make()
        awake.turnOn()
        await report(.on, mac.links[0])
        mac.mark.exists = true
        mac.sleepOff = nil
        await report(nil, mac.links[0])
        await report(.notStarted(.failed), mac.links[1])
        XCTAssertEqual(mac.links.last?.sent, [.restore(anyones: false)])
    }

    // MARK: Whose setting it is

    func testStartingKeynodChangesNothingThatIsntItsOwn() {
        let (awake, mac) = make()
        mac.sleepOff = true
        awake.start()
        XCTAssertTrue(mac.links.isEmpty)
        XCTAssertTrue(awake.isSleepOffElsewhere)
        XCTAssertEqual(awake.phase, .off)
    }

    func testWhatAnotherAppDidIsUndoneOnlyWhenAsked() async {
        let (awake, mac) = make()
        mac.sleepOff = true
        awake.lookElsewhere()
        XCTAssertTrue(awake.isSleepOffElsewhere)
        awake.turnOff()
        XCTAssertTrue(mac.links.isEmpty)
        awake.restoreNormalSleep()
        XCTAssertEqual(mac.links.first?.sent, [.restore(anyones: true)])
        mac.sleepOff = false
        await report(.off(.restored), mac.links[0])
        XCTAssertFalse(awake.isSleepOffElsewhere)
    }

    /// The setup is for a closed lid.
    func testAMacWithoutALidIsNotToldToDoTheSetup() async {
        let (awake, mac) = make()
        (mac.hasLid, mac.sleepOff) = (false, true)
        awake.lookElsewhere()
        awake.restoreNormalSleep()
        await report(.notStarted(.needsSetup), mac.links[0])
        XCTAssertFalse(awake.needsSetup)
        XCTAssertTrue(awake.isSleepOffElsewhere)
    }

    func testUndoingAnotherAppsSettingWithoutTheRuleEndsWithTheSetup() async {
        let (awake, mac) = make()
        mac.sleepOff = true
        awake.lookElsewhere()
        awake.restoreNormalSleep()
        await report(.notStarted(.needsSetup), mac.links[0])
        XCTAssertEqual(awake.phase, .off, "not stuck: Keynod didn't turn it off")
        XCTAssertTrue(awake.isSleepOffElsewhere)
        XCTAssertTrue(awake.needsSetup)
    }

    func testTheIPhoneHearsNothingBeforeItIsKnownWhetherSleepIsBackOn() async {
        let (awake, mac) = make()
        (mac.mark.exists, mac.sleepOff) = (true, true)
        awake.start()
        XCTAssertNil(StayAwake.report(awake.phase), "off would be too early")
        await report(.stuck(.needsSetup), mac.links[0])
        XCTAssertEqual(StayAwake.report(awake.phase)?.stuck, true)
        (mac.mark.exists, mac.sleepOff) = (false, false)
        await report(.off(.restored), mac.links[0])
        XCTAssertNotNil(StayAwake.report(awake.phase))
        XCTAssertNil(StayAwake.report(awake.phase)?.stuck)
    }

    func testAMarkLeftBehindIsUndoneAtTheNextStart() async {
        let (awake, mac) = make()
        mac.mark.exists = true
        mac.sleepOff = true
        awake.start()
        XCTAssertEqual(mac.links.first?.sent, [.restore(anyones: false)])
        XCTAssertNil(awake.until, "an earlier session never goes on by itself")
        (mac.mark.exists, mac.sleepOff) = (false, false)
        await report(.off(.restored), mac.links[0])
        XCTAssertEqual(awake.phase, .off)
    }

    func testASessionOfAnOldKeynodIsUndoneToo() {
        let (awake, mac) = make()
        mac.defaults.set(mac.now.addingTimeInterval(3600), forKey: "stayAwakeUntil")
        awake.start()
        XCTAssertTrue(mac.mark.exists)
        XCTAssertNil(mac.defaults.object(forKey: "stayAwakeUntil"))
        XCTAssertEqual(mac.links.first?.sent, [.restore(anyones: false)])
    }

    // MARK: Waiting for the end

    func testAskingTheMacToSleepWaitsForTheEnd() async {
        let (awake, mac) = make()
        awake.turnOn()
        await report(.on, mac.links[0])
        async let over = awake.end()
        await wait(until: mac.links[0].sent.last == .stop)
        await report(.off(.stopped), mac.links[0])
        let isOver = await over
        XCTAssertTrue(isOver)
    }

    func testAnEndThatFailsSaysSo() async {
        let (awake, mac) = make()
        awake.turnOn()
        await report(.on, mac.links[0])
        let asked = Date()
        async let over = awake.end()
        await wait(until: mac.links[0].sent.last == .stop)
        await report(.stuck(.failed), mac.links[0])
        let isOver = await over
        XCTAssertFalse(isOver)
        XCTAssertLessThan(Date().timeIntervalSince(asked), 15, "at once, not after the time limit")
    }

    func testAnEndNobodyAnswersTimesOut() async {
        let (awake, mac) = make()
        awake.turnOn()
        await report(.on, mac.links[0])
        let isOver = await awake.end(within: 0.05)
        XCTAssertFalse(isOver)
        XCTAssertNotEqual(awake.phase, .off)
    }

    func testWithNoSessionThereIsNothingToWaitFor() async {
        let (awake, mac) = make()
        let isOver = await awake.end()
        XCTAssertTrue(isOver)
        XCTAssertTrue(mac.links.isEmpty)
    }

    func testQuittingEndsIt() async {
        let (awake, mac) = make()
        awake.turnOn()
        await report(.on, mac.links[0])
        mac.links[0].isOver = true
        XCTAssertTrue(awake.stop())
        XCTAssertEqual(mac.links[0].sent.filter { $0 == .stop }.count, 1)
        XCTAssertEqual(awake.phase, .off)
        XCTAssertTrue(mac.held.isEmpty)
    }

    func testQuittingWithoutAGuardChangesNothing() throws {
        let (awake, mac) = make()
        mac.hasLid = false
        try awake.begin(.minutes(60))
        XCTAssertEqual(mac.held.count, 1)
        XCTAssertTrue(awake.stop())
        XCTAssertEqual(awake.phase, .off)
        XCTAssertTrue(mac.links.isEmpty && mac.held.isEmpty)
    }

    func testQuittingWithoutTheGuardsWordSaysThatTheMacIsStillAwake() async {
        let (awake, mac) = make()
        awake.turnOn()
        await report(.on, mac.links[0])
        XCTAssertFalse(awake.stop())
        XCTAssertTrue(awake.isStuck)
        // The user cancelled quitting, and the guard went on.
        await report(.off(.stopped), mac.links[0])
        XCTAssertEqual(awake.phase, .off)
    }

    func testAGuardThatDidntStartIsNoWordWhenSleepIsStillOff() async {
        let (awake, mac) = make()
        awake.turnOn()
        await report(.on, mac.links[0])
        mac.mark.exists = true
        mac.sleepOff = true
        mac.links[0].isOver = true
        XCTAssertFalse(awake.stop())
        XCTAssertTrue(awake.isStuck)
    }

    func testQuittingWhileItIsStuckTriesOnceMore() async {
        let (awake, mac) = make()
        mac.startFails = true
        mac.mark.exists = true
        awake.start()
        XCTAssertTrue(awake.isStuck)
        mac.startFails = false
        awake.stop()
        XCTAssertEqual(mac.links.last?.sent, [.restore(anyones: false)])
    }

    /// Otherwise a closed Mac would go to sleep in the middle of a restart.
    func testLoggingOutTellsTheGuardNotToPutTheMacToSleep() async {
        let (awake, mac) = make()
        awake.turnOn()
        await report(.on, mac.links[0])
        mac.links[0].isOver = true
        XCTAssertTrue(awake.stop(skipsSleep: true))
        XCTAssertEqual(mac.links[0].sent.suffix(2), [.skipSleep, .stop])
    }

    /// The guard couldn't be sure that it was alone, so the mark stayed. Then the late command turned sleep off.
    func testSleepThatIsOffAgainIsNoticed() async {
        let (awake, mac) = make()
        mac.mark.exists = true
        awake.start()
        await report(.off(.restored), mac.links[0])
        XCTAssertEqual(awake.phase, .off)
        XCTAssertTrue(awake.stop(), "so far everything is fine")
        mac.sleepOff = true
        XCTAssertFalse(awake.stop(), "quitting says so")
        mac.sleepOff = false
        await report(.off(.restored), mac.links[1])
        XCTAssertEqual(awake.phase, .off)
        mac.sleepOff = true
        awake.lookElsewhere() // The panel opens.
        XCTAssertFalse(awake.isSleepOffElsewhere)
        XCTAssertEqual(mac.links.count, 3)
        XCTAssertEqual(mac.links.last?.sent, [.restore(anyones: false)])
        XCTAssertNotEqual(awake.phase, .off)
    }

    /// Someone quits, reads that this Mac still can't sleep, and cancels.
    func testAGuardThatHangsIsReplacedAlsoWhenKeynodStays() async {
        let mac = Mac()
        mac.patience = 0.05
        let (awake, _) = make(mac)
        awake.turnOn()
        await report(.on, mac.links[0])
        (mac.mark.exists, mac.sleepOff) = (true, true)
        XCTAssertFalse(awake.stop())
        await wait(until: mac.links.count == 2)
        XCTAssertTrue(mac.links[0].isKilled)
        // Another one that reports once and hangs then.
        await report(.stuck(.failed), mac.links[1])
        awake.turnOff() // Try Again
        await wait(until: mac.links[1].isKilled)
    }

    func testAGuardThatHangsAtTheStartIsNoticed() async {
        let mac = Mac()
        mac.patience = 0.05
        let (awake, _) = make(mac)
        awake.turnOn()
        await wait(until: mac.links[0].isKilled)
        XCTAssertEqual(awake.session?.lid, .mustStayOpen(.failed), "it changed nothing, so an open lid still keeps the Mac awake")
    }

    func testACheckThatHangsEndsToo() async {
        let mac = Mac()
        mac.patience = 0.05
        let (awake, _) = make(mac)
        awake.checkSetup()
        await wait(until: mac.links[0].isKilled)
        XCTAssertEqual(awake.setup, .missing(.failed))
        XCTAssertEqual(awake.phase, .off)
    }

    func testAGuardThatStartedASessionIsLeftAlone() async {
        let mac = Mac()
        mac.patience = 0.05
        let (awake, _) = make(mac)
        awake.turnOn()
        await report(.on, mac.links[0])
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertFalse(mac.links[0].isKilled, "it has nothing to say until the end")
        XCTAssertNotNil(awake.until)
    }

    func testAnAnswerInTimeKeepsTheGuard() async {
        let mac = Mac()
        mac.patience = 0.5
        let (awake, _) = make(mac)
        awake.turnOn()
        await report(.on, mac.links[0])
        try? await Task.sleep(nanoseconds: 300_000_000)
        let asked = Date()
        awake.turnOff()
        await wait(until: mac.links[0].isKilled)
        XCTAssertGreaterThan(Date().timeIntervalSince(asked), 0.45, "the time for the start doesn't count for the end")
    }

    private func wait(until isTrue: @autoclosure () -> Bool, _ what: String = "", line: UInt = #line) async {
        let end = Date().addingTimeInterval(10)
        while !isTrue(), Date() < end { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(isTrue(), what, line: line)
    }

    // MARK: Keynod and its guard together

    private final class FakeSleep: SleepSwitch {
        var isSleepOff: Bool? = false
        var hasUnfinishedCommand = false
        var closedLidWantsSleep = true
        var sleeps = 0
        func setSleepOff(_ off: Bool) -> SleepSwitchResult { isSleepOff = off; return .done }
        func sleepNow() -> Bool { sleeps += 1; return true }
    }

    private final class RealLink: AwakeGuardLink {
        let core: AwakeGuardCore
        init(_ core: AwakeGuardCore) { self.core = core }
        func send(_ message: AwakeGuard.Message) { core.handle(message) }
        func waitUntilOver(_ timeout: TimeInterval) -> Bool { true }
        func kill() {}
    }

    /// Both look at the clock at the end of a session, and either can be first.
    func testAClosedMacSleepsAtTheEndWhoeverSeesItFirst() async throws {
        for isGuardFirst in [true, false] {
            let (mac, sleep, awake, core) = try await together(.minutes(1))
            mac.pass(60)
            if isGuardFirst { core.tick() }
            awake.tick()
            core.tick()
            await wait(until: awake.phase == .off)
            XCTAssertEqual(sleep.isSleepOff, false)
            XCTAssertEqual(sleep.sleeps, 0, "the iPhone hears of it first")
            mac.pass(AwakeGuardCore.sleepDelay)
            core.tick()
            XCTAssertEqual(sleep.sleeps, 1, isGuardFirst ? "the guard was first" : "Keynod was first")
        }
    }

    /// A display on a charger keeps a closed Mac awake, but not one that is too hot. macOS asks for that sleep only once.
    func testAMacThatIsTooHotSleepsWhoeverSeesItFirst() async throws {
        for isGuardFirst in [true, false] {
            let (mac, sleep, awake, core) = try await together(.minutes(60))
            sleep.closedLidWantsSleep = false
            mac.pass(10)
            mac.conditions.isLidClosed = true
            mac.conditions.heat = .critical
            if isGuardFirst { core.tick() }
            awake.tick()
            core.tick()
            await wait(until: awake.phase == .off)
            XCTAssertEqual(awake.notice, "Ended: the Mac got too hot")
            mac.pass(AwakeGuardCore.sleepDelay)
            core.tick()
            XCTAssertEqual(sleep.sleeps, 1, isGuardFirst ? "the guard was first" : "Keynod was first")
        }
    }

    private func together(_ plan: AwakePlan) async throws -> (mac: Mac, sleep: FakeSleep, awake: StayAwake, core: AwakeGuardCore) {
        let mac = Mac(), sleep = FakeSleep()
        var links: [RealLink] = []
        let awake = StayAwake(world: .init(
            mark: mac.mark, isSleepOff: { sleep.isSleepOff }, hasLid: { true }, hasSetupFile: { true }, conditions: { mac.conditions },
            holdAwake: { FakeHold($0) },
            startGuard: { onEvent in
                links.append(RealLink(AwakeGuardCore(world: .init(
                    sleep: sleep, mark: mac.mark, conditions: { mac.conditions }, takeLock: { _ in true }, dropLock: {}, now: { mac.now },
                    uptime: { mac.uptime }, pause: { mac.pass($0) }, report: onEvent))))
                return links[links.count - 1]
            }, askForSetup: { _ in {} }, lockScreen: {}, now: { mac.now }, uptime: { mac.uptime }, defaults: mac.defaults))
        try awake.begin(plan)
        await wait(until: awake.session?.lid == .covered)
        XCTAssertEqual(sleep.isSleepOff, true)
        return (mac, sleep, awake, links[0].core)
    }

    // MARK: The guard is gone

    func testAGuardThatNeverAnswersIsReplaced() async {
        let mac = Mac()
        mac.patience = 0.05
        let (awake, _) = make(mac)
        awake.turnOn()
        await report(.on, mac.links[0])
        mac.mark.exists = true
        awake.turnOff()
        await wait(until: mac.links.count > 1)
        XCTAssertTrue(mac.links[0].isKilled)
        XCTAssertEqual(mac.links[1].sent, [.restore(anyones: false)])
        await report(.off(.restored), mac.links[1])
        XCTAssertEqual(awake.phase, .off)
    }

    func testAGuardThatAnsweredIsLeftAlone() async {
        let mac = Mac()
        mac.patience = 0.05
        let (awake, _) = make(mac)
        awake.turnOn()
        await report(.on, mac.links[0])
        awake.turnOff()
        await report(.stuck(.failed), mac.links[0])
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertFalse(mac.links[0].isKilled, "it says that it keeps trying")
        XCTAssertEqual(mac.links.count, 1)
    }

    func testAGuardThatIsKilledIsReplacedOnce() async {
        let (awake, mac) = make()
        awake.turnOn()
        await report(.on, mac.links[0])
        let until = awake.until
        mac.mark.exists = true
        await report(nil, mac.links[0])
        XCTAssertEqual(mac.links.count, 2)
        XCTAssertTrue(isStart(mac.links[1].sent.first))
        await report(.on, mac.links[1])
        XCTAssertEqual(awake.until, until)
        await report(nil, mac.links[1])
        XCTAssertEqual(mac.links[2].sent, [.restore(anyones: false)], "the second time the session ends")
        XCTAssertTrue(mac.held.isEmpty)
        await report(.off(.restored), mac.links[2])
        XCTAssertEqual(awake.notice, "Ended by a problem")
    }

    func testTheNextGuardGetsNoMoreTimeThanIsLeft() async throws {
        let (awake, mac) = make()
        try awake.begin(.minutes(60))
        await report(.on, mac.links[0])
        mac.pass(600)
        mac.now -= 7200
        mac.mark.exists = true
        await report(nil, mac.links[0])
        guard case .start(_, _, let seconds, _)? = mac.links[1].sent.first else { return XCTFail("no start") }
        XCTAssertEqual(seconds, 3000)
    }

    func testAGuardThatNeverStartsLeavesNothingOn() {
        let (awake, mac) = make()
        mac.startFails = true
        awake.turnOn()
        XCTAssertEqual(awake.session?.lid, .mustStayOpen(.failed))
        awake.turnOff()
        XCTAssertEqual(awake.phase, .off)
        XCTAssertTrue(mac.held.isEmpty)
        awake.turnOn(needsClosedLid: true)
        XCTAssertEqual(awake.phase, .off)
        XCTAssertNotNil(awake.notice)
    }

    func testAMarkWithoutAGuardIsStuckNotOff() {
        let (awake, mac) = make()
        mac.startFails = true
        mac.mark.exists = true
        awake.start()
        XCTAssertTrue(awake.isStuck)
        mac.startFails = false
        awake.turnOff()
        XCTAssertEqual(mac.links.first?.sent, [.restore(anyones: false)])
        XCTAssertTrue(awake.isStuck, "until it worked")
    }

    /// The guard was killed, and the next one can't go on with the session.
    func testAReplacementThatCantStartLeavesNothingBehindSilently() async {
        let (awake, mac) = make()
        awake.turnOn()
        await report(.on, mac.links[0])
        mac.mark.exists = true
        mac.sleepOff = true
        await report(nil, mac.links[0])
        await report(.notStarted(.failed), mac.links[1])
        XCTAssertEqual(mac.links[2].sent, [.restore(anyones: false)])
        await report(nil, mac.links[2])
        XCTAssertTrue(awake.isStuck)
    }

    func testAGuardThatDiesBeforeItDidAnythingUndoesNothing() async {
        let (awake, mac) = make()
        awake.turnOn()
        await report(nil, mac.links[0])
        XCTAssertEqual(mac.links.count, 1, "whatever sleep is now, Keynod didn't change it")
        XCTAssertEqual(awake.session?.lid, .mustStayOpen(.failed))
    }

    func testTheIPhoneCanTryAgainWhenItIsStuck() async {
        let (awake, mac) = make()
        awake.turnOn()
        await report(.on, mac.links[0])
        await report(.stuck(.needsSetup), mac.links[0])
        XCTAssertTrue(awake.needsSetup)
        awake.turnOn()
        XCTAssertEqual(mac.links[0].sent.last, .stop)
        await report(.off(.deadline), mac.links[0])
        XCTAssertFalse(awake.needsSetup)
    }

    func testLateWordsOfAnEarlierGuardCountForNothing() async {
        let (awake, mac) = make()
        awake.turnOn()
        await report(.on, mac.links[0])
        awake.turnOff()
        await report(.off(.stopped), mac.links[0])
        awake.turnOn()
        await report(nil, mac.links[0])
        await report(.off(.stopped), mac.links[0])
        XCTAssertEqual(awake.session?.lid, .asking)
        XCTAssertEqual(mac.links.count, 2)
    }
}
