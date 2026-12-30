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

    private final class Mac {
        var links: [FakeLink] = []
        var mark = FakeMark()
        var sleepOff: Bool? = false
        var onAC = true
        var startFails = false
        var patience: TimeInterval = 90
        let defaults = UserDefaults(suiteName: "keynod-tests-\(UUID().uuidString)")!
    }

    private func make(_ mac: Mac = Mac()) -> (StayAwake, Mac) {
        let awake = StayAwake(world: .init(
            mark: mac.mark, isSleepOff: { mac.sleepOff }, onACPower: { mac.onAC },
            startGuard: { onEvent in
                if mac.startFails { throw CocoaError(.fileNoSuchFile) }
                let link = FakeLink(onEvent)
                mac.links.append(link)
                return link
            }, patience: mac.patience, defaults: mac.defaults))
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
        awake.toggle()
        XCTAssertTrue(isStart(mac.links.first?.sent.first))
        XCTAssertNil(awake.until)
        await report(.on, mac.links[0])
        XCTAssertNotNil(awake.until)
    }

    func testItIsOffOnlyWhenTheGuardSaysSo() async {
        let (awake, mac) = make()
        awake.toggle()
        await report(.on, mac.links[0])
        awake.toggle()
        XCTAssertEqual(mac.links[0].sent.last, .stop)
        XCTAssertNotNil(awake.until, "still awake until the guard has turned sleep back on")
        await report(.off(.stopped), mac.links[0])
        XCTAssertEqual(awake.phase, .off)
    }

    func testAStopThatFailsShowsAsStuckAndCanBeTriedAgain() async {
        let (awake, mac) = make()
        awake.toggle()
        await report(.on, mac.links[0])
        awake.toggle()
        await report(.stuck(.failed), mac.links[0])
        XCTAssertTrue(awake.isStuck)
        XCTAssertNotNil(awake.until)
        awake.toggle()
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

    func testWithoutTheRuleItAsksForSetup() async {
        let (awake, mac) = make()
        awake.toggle()
        await report(.notStarted(.needsSetup), mac.links[0])
        XCTAssertTrue(awake.needsSetup)
        XCTAssertEqual(awake.phase, .off)
        awake.toggle()
        await report(.on, mac.links[1])
        XCTAssertFalse(awake.needsSetup)
    }

    func testNotOnBattery() {
        let (awake, mac) = make()
        mac.onAC = false
        awake.toggle()
        XCTAssertTrue(mac.links.isEmpty)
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

    func testItAsksBeforeUndoingWhatAnotherAppDid() async {
        let (awake, mac) = make()
        mac.sleepOff = true
        awake.toggle()
        XCTAssertTrue(awake.asksAboutElsewhere)
        XCTAssertTrue(mac.links.isEmpty)
        awake.restoreNormalSleep()
        XCTAssertEqual(mac.links.first?.sent, [.restore(anyones: true)])
        await report(.off(.restored), mac.links[0])
        XCTAssertFalse(awake.isSleepOffElsewhere)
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
        mac.defaults.set(Date().addingTimeInterval(3600), forKey: "stayAwakeUntil")
        awake.start()
        XCTAssertTrue(mac.mark.exists)
        XCTAssertNil(mac.defaults.object(forKey: "stayAwakeUntil"))
        XCTAssertEqual(mac.links.first?.sent, [.restore(anyones: false)])
    }

    // MARK: Waiting for the end

    func testAskingTheMacToSleepWaitsForTheEnd() async {
        let (awake, mac) = make()
        awake.toggle()
        await report(.on, mac.links[0])
        async let over = awake.end()
        await wait(until: mac.links[0].sent.last == .stop)
        await report(.off(.stopped), mac.links[0])
        let isOver = await over
        XCTAssertTrue(isOver)
    }

    func testAnEndThatFailsSaysSo() async {
        let (awake, mac) = make()
        awake.toggle()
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
        awake.toggle()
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
        awake.toggle()
        await report(.on, mac.links[0])
        mac.links[0].isOver = true
        XCTAssertTrue(awake.stop())
        XCTAssertEqual(mac.links[0].sent.filter { $0 == .stop }.count, 1)
        XCTAssertEqual(awake.phase, .off)
    }

    func testQuittingWithoutTheGuardsWordSaysThatTheMacIsStillAwake() async {
        let (awake, mac) = make()
        awake.toggle()
        await report(.on, mac.links[0])
        XCTAssertFalse(awake.stop())
        XCTAssertTrue(awake.isStuck)
        // The user cancelled quitting, and the guard went on.
        await report(.off(.stopped), mac.links[0])
        XCTAssertEqual(awake.phase, .off)
    }

    func testAGuardThatDidntStartIsNoWordWhenSleepIsStillOff() async {
        let (awake, mac) = make()
        awake.toggle()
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
        awake.toggle()
        await report(.on, mac.links[0])
        mac.links[0].isOver = true
        XCTAssertTrue(awake.stop(isLoggingOut: true))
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
        await report(.off(.restored), mac.links[1])
        XCTAssertEqual(awake.phase, .off)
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
        XCTAssertEqual(awake.phase, .off)
        XCTAssertNotNil(awake.notice)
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

    // MARK: The guard is gone

    func testAGuardThatNeverAnswersIsReplaced() async {
        let mac = Mac()
        mac.patience = 0.05
        let (awake, _) = make(mac)
        awake.toggle()
        await report(.on, mac.links[0])
        mac.mark.exists = true
        awake.toggle()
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
        awake.toggle()
        await report(.on, mac.links[0])
        awake.toggle()
        await report(.stuck(.failed), mac.links[0])
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertFalse(mac.links[0].isKilled, "it says that it keeps trying")
        XCTAssertEqual(mac.links.count, 1)
    }

    func testAGuardThatIsKilledIsReplacedOnce() async {
        let (awake, mac) = make()
        awake.toggle()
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
    }

    func testAGuardThatNeverStartsLeavesNothingOn() {
        let (awake, mac) = make()
        mac.startFails = true
        awake.toggle()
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
        awake.toggle()
        XCTAssertEqual(mac.links.first?.sent, [.restore(anyones: false)])
        XCTAssertTrue(awake.isStuck, "until it worked")
    }

    /// The guard was killed, and the next one can't go on with the session.
    func testAReplacementThatCantStartLeavesNothingBehindSilently() async {
        let (awake, mac) = make()
        awake.toggle()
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
        XCTAssertEqual(awake.phase, .off)
    }

    func testTheIPhoneCanTryAgainWhenItIsStuck() async {
        let (awake, mac) = make()
        awake.toggle()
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
        awake.toggle()
        await report(.on, mac.links[0])
        awake.toggle()
        await report(.off(.stopped), mac.links[0])
        awake.toggle()
        await report(nil, mac.links[0])
        await report(.off(.stopped), mac.links[0])
        if case .starting = awake.phase {} else { XCTFail("\(awake.phase)") }
        XCTAssertEqual(mac.links.count, 2)
    }
}
