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

    private final class Mac {
        var links: [FakeLink] = []
        var mark = FakeMark()
        var sleepOff: Bool? = false
        var onAC = true
        var startFails = false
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
            }, defaults: mac.defaults))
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
        while mac.links[0].sent.last != .stop { await Task.yield() }
        await report(.off(.stopped), mac.links[0])
        let isOver = await over
        XCTAssertTrue(isOver)
    }

    func testAnEndThatFailsSaysSo() async {
        let (awake, mac) = make()
        awake.toggle()
        await report(.on, mac.links[0])
        async let over = awake.end()
        while mac.links[0].sent.last != .stop { await Task.yield() }
        await report(.stuck(.failed), mac.links[0])
        let isOver = await over
        XCTAssertFalse(isOver)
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
        awake.stop()
        XCTAssertEqual(mac.links[0].sent.last, .stop)
        XCTAssertEqual(awake.phase, .off)
    }

    // MARK: The guard is gone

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
