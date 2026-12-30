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
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var uptime: TimeInterval = 5000
        let defaults = UserDefaults(suiteName: "keynod-tests-\(UUID().uuidString)")!

        var held: [FakeHold] { holds.filter(\.isHeld) }
        func pass(_ seconds: TimeInterval) { now += seconds; uptime += seconds }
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
            }, now: { mac.now }, uptime: { mac.uptime }, defaults: mac.defaults))
        return (awake, mac)
    }

    /// Events arrive through the main queue.
    private func report(_ event: AwakeGuard.Event?, _ link: FakeLink) async {
        link.onEvent(event)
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

    func testNotOnBattery() {
        let (awake, mac) = make()
        mac.power = PowerReading(source: .battery, percent: 90)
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
        XCTAssertEqual(awake.session, .init(until: deadline, lid: .covered))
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
        XCTAssertEqual(mac.links[0].sent.last, .change(deadline: mac.now.addingTimeInterval(7200), seconds: 7200, rules: AwakeRules()))
        XCTAssertEqual(awake.session, .init(until: mac.now.addingTimeInterval(7200), lid: .covered))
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
        XCTAssertEqual(awake.session, .init(until: mac.now.addingTimeInterval(1800), lid: .covered))
        XCTAssertEqual(mac.held.count, 1)
        mac.pass(1800)
        await report(.off(.deadline), mac.links[1])
        XCTAssertEqual(awake.phase, .off)
    }

    // MARK: What is shown

    func testAReasonIsShownOnlyOnceItIsOver() async throws {
        let (awake, mac) = make()
        try awake.begin(.minutes(60))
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
        XCTAssertNil(StayAwake.report(awake.phase).sessionEnd(now: mac.now))
        await report(.notStarted(.needsSetup), mac.links[0])
        XCTAssertNil(StayAwake.report(awake.phase).until, "all that an older iPhone reads")
        XCTAssertEqual(StayAwake.report(awake.phase).lidOpenUntil, awake.until)
        try awake.begin(.minutes(60))
        await report(.on, mac.links[1])
        XCTAssertEqual(StayAwake.report(awake.phase).until, awake.until)
        XCTAssertNil(StayAwake.report(awake.phase).lidOpenUntil)
    }

    func testTheIPhoneIsToldAboutTheBatteryAndAboutSleepThatIsStuck() async throws {
        let (awake, mac) = make()
        mac.hasLid = false
        try awake.begin(.minutes(60))
        XCTAssertNil(StayAwake.report(awake.phase).battery)
        try awake.begin(.minutes(60), allowsBattery: true)
        XCTAssertEqual(StayAwake.report(awake.phase).battery, true)
        XCTAssertEqual(StayAwake.report(.stuck(until: mac.now)).stuck, true)
        XCTAssertNil(StayAwake.report(.off).stuck)
        XCTAssertNil(StayAwake.report(.off).until)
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
        let plain = StayAwake.setupCommand(user: "jane", id: 501)
        XCTAssertEqual(plain, "echo 'jane ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0'"
            + " | sudo VISUAL=tee EDITOR=tee visudo -f /etc/sudoers.d/keynod-pmset")
        for user in ["CORP\\jane", "jane doe", "jane'; rm -rf ~; '", "ALL", "%admin", "#501", ""] {
            XCTAssertTrue(StayAwake.setupCommand(user: user, id: 502).hasPrefix("echo '#502 ALL=(root)"), user)
        }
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

    func testBatteryIsAllowedForOneSessionOnly() async throws {
        let (awake, mac) = make()
        mac.power = PowerReading(source: .battery, percent: 80)
        XCTAssertThrowsError(try awake.begin(.minutes(60))) { XCTAssertEqual($0 as? StayAwake.StartProblem, .power(.unplugged)) }
        try awake.begin(.minutes(60), allowsBattery: true)
        guard case .start(_, _, _, let rules)? = mac.links[0].sent.first else { return XCTFail("no start") }
        XCTAssertTrue(rules.allowsBattery)
        await report(.on, mac.links[0])
        XCTAssertEqual(awake.session?.allowsBattery, true)
        awake.turnOff()
        await report(.off(.stopped), mac.links[0])
        XCTAssertThrowsError(try awake.begin(.minutes(60)))
        awake.turnOn()
        XCTAssertEqual(awake.phase, .off, "the iPhone's button needs a charger")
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
        try awake.begin(.minutes(60))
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
        try awake.begin(.minutes(60))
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
        mac.now -= 7200
        mac.uptime += 3600
        awake.tick()
        XCTAssertEqual(awake.phase, .off)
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

    func testAMarkLeftBehindIsUndoneAtTheNextStart() async {
        let (awake, mac) = make()
        mac.mark.exists = true
        mac.sleepOff = true
        awake.start()
        XCTAssertEqual(mac.links.first?.sent, [.restore(anyones: false)])
        XCTAssertNil(awake.until, "an earlier session never goes on by itself")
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
        while mac.links[0].sent.last != .stop { await Task.yield() }
        await report(.off(.stopped), mac.links[0])
        let isOver = await over
        XCTAssertTrue(isOver)
    }

    func testAnEndThatFailsSaysSo() async {
        let (awake, mac) = make()
        awake.turnOn()
        await report(.on, mac.links[0])
        async let over = awake.end()
        while mac.links[0].sent.last != .stop { await Task.yield() }
        await report(.stuck(.failed), mac.links[0])
        let isOver = await over
        XCTAssertFalse(isOver)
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
        awake.stop()
        XCTAssertEqual(mac.links[0].sent.last, .stop)
        XCTAssertEqual(awake.phase, .off)
        XCTAssertTrue(mac.held.isEmpty)
    }

    func testQuittingWithoutAGuardChangesNothing() throws {
        let (awake, mac) = make()
        mac.hasLid = false
        try awake.begin(.minutes(60))
        awake.stop()
        XCTAssertEqual(awake.phase, .off)
        XCTAssertTrue(mac.links.isEmpty && mac.held.isEmpty)
    }

    // MARK: The guard is gone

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
