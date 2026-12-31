import XCTest

/// The guard's rules, with a stand-in for the Mac: nothing here touches the real sleep setting.
final class AwakeGuardTests: XCTestCase {
    /// A Mac whose sleep setting takes a moment to arrive, as the real one does.
    private final class FakeMac: SleepSwitch, AwakeMark {
        var off = false
        var readable = true
        var saved: Bool?
        /// How many looks it takes until a saved value is used.
        var delay = 2
        var answers: [Bool: SleepSwitchResult] = [:]
        var hasUnfinishedCommand = false
        var closedLidWantsSleep = false
        var refusesSleep = 0
        var turnsOffAnyway = false
        var onCommand: (Bool) -> Void = { _ in }
        private(set) var log: [String] = []
        var exists = false
        var placing: Error?
        private var looks = 0

        var isSleepOff: Bool? {
            if let saved, saved != off {
                looks += 1
                if looks > delay { off = saved; looks = 0 }
            }
            return readable ? off : nil
        }

        func setSleepOff(_ off: Bool) -> SleepSwitchResult {
            log.append(off ? "off" : "on")
            let answer = answers[off] ?? .done
            if answer == .done || (off && turnsOffAnyway) { saved = off; looks = 0 }
            onCommand(off)
            return answer
        }

        /// What a command that hung did.
        func arrivesLate() {
            log.append("late")
            (off, saved) = (true, true)
        }

        func sleepNow() -> Bool {
            log.append("sleep")
            guard refusesSleep == 0 else { refusesSleep -= 1; return false }
            return true
        }

        func place() throws {
            log.append("mark")
            if let placing { throw placing }
            exists = true
        }

        func remove() {
            log.append("unmark")
            exists = false
        }
    }

    private let mac = FakeMac()
    private var now = Date(timeIntervalSince1970: 1_800_000_000)
    private var uptime: TimeInterval = 5000
    private var lockIsFree = true
    /// How long the Mac sleeps in the next pause.
    private var nap: TimeInterval = 0
    private var hasLock = false
    private var conditions = AwakeConditions(power: PowerReading(source: .charger, percent: 100))
    private var events: [AwakeGuard.Event] = []
    private lazy var core = AwakeGuardCore(world: world)
    private var world: AwakeGuardWorld { AwakeGuardWorld(
        sleep: mac, mark: mac, conditions: { [unowned self] in conditions }, takeLock: { [unowned self] _ in hasLock = lockIsFree; return lockIsFree },
        dropLock: { [unowned self] in hasLock = false }, now: { [unowned self] in now },
        uptime: { [unowned self] in uptime }, pause: { [unowned self] in pass($0 + nap); nap = 0 },
        report: { [unowned self] in events.append($0) }) }

    private func pass(_ seconds: TimeInterval) {
        now += seconds
        uptime += seconds
    }

    private func start(_ seconds: TimeInterval = 3600) {
        core.handle(.start(version: AwakeGuard.version, deadline: now.addingTimeInterval(seconds), seconds: seconds, rules: AwakeRules()))
    }

    private func change(_ seconds: TimeInterval) {
        core.handle(.change(deadline: now.addingTimeInterval(seconds), seconds: seconds, rules: AwakeRules()))
    }

    // MARK: Starting

    func testTheMarkIsOnDiskBeforeSleepIsTurnedOffAndTheWayBackIsTriedFirst() {
        start()
        XCTAssertEqual(mac.log, ["mark", "on", "off"])
        XCTAssertEqual(events, [.on])
        XCTAssertTrue(mac.off)
        XCTAssertFalse(core.isDone)
    }

    func testItDoesntSayOnBeforeTheSystemUsesTheNewValue() {
        mac.delay = .max
        start()
        XCTAssertEqual(events, [.notStarted(.failed)])
        XCTAssertFalse(mac.exists)
        XCTAssertEqual(mac.saved, false)
    }

    /// Start, and the lid is closed before the system uses the new value.
    func testAMacThatSleepsInBetweenDoesNotFailTheStart() {
        mac.onCommand = { [unowned self] off in if off { nap = 600 } }
        start()
        XCTAssertEqual(events, [.on])
    }

    func testWithoutTheRuleNothingChangesAndItSaysSo() {
        mac.answers = [true: .refused, false: .refused]
        start()
        XCTAssertEqual(events, [.notStarted(.needsSetup)])
        XCTAssertEqual(mac.log, ["mark", "on", "unmark"], "sleep is never turned off when it couldn't be turned on again")
        XCTAssertFalse(mac.exists)
        XCTAssertTrue(core.isDone)
    }

    func testARuleForOnlyOneOfTheTwoCommandsIsNotEnough() {
        mac.answers = [true: .refused]
        start()
        XCTAssertEqual(events, [.notStarted(.needsSetup)])
        XCTAssertFalse(mac.exists)
    }

    func testAnotherAppsSettingIsLeftAlone() {
        mac.off = true
        start()
        XCTAssertEqual(events, [.notStarted(.takenByOther)])
        XCTAssertEqual(mac.log, [])
        XCTAssertTrue(mac.off)
    }

    func testAnUnreadableSettingStartsNothing() {
        mac.readable = false
        start()
        XCTAssertEqual(events, [.notStarted(.failed)])
        XCTAssertEqual(mac.log, [])
    }

    func testSleepLeftOffByAnEarlierSessionIsOurs() {
        mac.off = true
        mac.exists = true
        start()
        XCTAssertEqual(events, [.on])
        core.handle(.stop)
        XCTAssertFalse(mac.off)
        XCTAssertFalse(mac.exists)
    }

    /// The command said that it failed, and the value changed all the same.
    func testAStartThatHalfWorkedKeepsTheMarkAndTriesAgain() {
        mac.answers = [true: .failed]
        mac.turnsOffAnyway = true
        mac.delay = 0
        mac.onCommand = { [mac] off in if off { mac.answers = [false: .failed] } }
        start()
        XCTAssertEqual(events, [.stuck(.failed)])
        XCTAssertTrue(mac.exists)
        XCTAssertFalse(core.isDone)
        mac.answers = [:]
        pass(core.untilNextTick)
        core.tick()
        XCTAssertEqual(events.last, .off(.restored))
        XCTAssertFalse(mac.off)
    }

    /// Neither command says that it worked, and what the first one did shows only a moment later.
    func testAValueThatIsStillOnItsWayIsNotSleepThatIsBackOn() {
        mac.answers = [true: .failed]
        mac.turnsOffAnyway = true
        mac.onCommand = { [mac] off in if off { mac.answers = [false: .failed] } }
        start()
        XCTAssertEqual(events, [.stuck(.failed)])
        XCTAssertTrue(mac.exists, "nothing else would ever turn it back on")
    }

    func testNorIsItWhenTheRuleIsGoneInBetween() {
        mac.answers = [true: .failed]
        mac.turnsOffAnyway = true
        mac.onCommand = { [mac] off in if off { mac.answers = [false: .refused] } }
        start()
        XCTAssertTrue(mac.off)
        XCTAssertTrue(mac.exists)
        XCTAssertEqual(events, [.stuck(.failed)])
    }

    func testAFullDiskKeepsTheMarkOfASessionThatEndedBadly() {
        mac.off = true
        mac.exists = true
        mac.placing = CocoaError(.fileWriteOutOfSpace)
        start()
        XCTAssertEqual(events, [.notStarted(.failed)])
        XCTAssertTrue(mac.exists)
    }

    func testNoSessionWithoutAMarkOnDisk() {
        mac.placing = CocoaError(.fileWriteOutOfSpace)
        start()
        XCTAssertEqual(events, [.notStarted(.failed)])
        XCTAssertFalse(mac.log.contains("off"))
    }

    func testTwoGuardsCantHaveASessionAtOnce() {
        lockIsFree = false
        start()
        XCTAssertEqual(events, [.notStarted(.busy)])
        XCTAssertEqual(mac.log, [])
    }

    func testAPastDeadlineStartsNothing() {
        start(-5)
        XCTAssertEqual(events, [.notStarted(.failed)])
        XCTAssertEqual(mac.log, [])
    }

    func testAnotherVersionStartsNothing() {
        core.handle(.start(version: AwakeGuard.version + 1, deadline: now.addingTimeInterval(60), seconds: 60, rules: AwakeRules()))
        XCTAssertEqual(events, [.notStarted(.failed)])
        XCTAssertEqual(mac.log, [])
    }

    // MARK: Ending

    func testStopTurnsSleepBackOnAndReadsItBack() {
        start()
        core.handle(.stop)
        XCTAssertEqual(events, [.on, .off(.stopped)])
        XCTAssertEqual(mac.log, ["mark", "on", "off", "on", "unmark"])
        XCTAssertFalse(mac.off)
        XCTAssertTrue(core.isDone)
    }

    func testAFailedStopIsNotOffAndIsTriedAgain() {
        start()
        mac.answers = [false: .failed]
        core.handle(.stop)
        XCTAssertEqual(events, [.on, .stuck(.failed)])
        XCTAssertTrue(mac.exists, "the next start of Keynod has to know")
        XCTAssertFalse(core.isDone)
        pass(core.untilNextTick)
        core.tick()
        XCTAssertEqual(events, [.on, .stuck(.failed)], "said once")
        mac.answers = [:]
        pass(core.untilNextTick)
        core.tick()
        XCTAssertEqual(events.last, .off(.stopped))
        XCTAssertFalse(mac.exists)
    }

    func testACommandThatWorkedButChangedNothingIsNotOff() {
        start()
        mac.delay = .max
        core.handle(.stop)
        XCTAssertEqual(events, [.on, .stuck(.failed)])
        XCTAssertTrue(mac.exists)
    }

    func testALateCommandKeepsTheMark() {
        start()
        mac.hasUnfinishedCommand = true
        core.handle(.stop)
        XCTAssertEqual(events.last, .stuck(.failed), "it may still turn sleep off again")
        XCTAssertTrue(mac.exists)
        mac.hasUnfinishedCommand = false
        core.handle(.stop)
        XCTAssertEqual(events.last, .off(.stopped))
    }

    /// It ends just before the next try, and turns sleep off a moment later.
    func testALateCommandKeepsTheMarkUntilItsValueHasShown() {
        for result in [SleepSwitchResult.done, .failed, .refused] {
            let mac = FakeMac()
            let core = AwakeGuardCore(world: AwakeGuardWorld(
                sleep: mac, mark: mac, conditions: { [unowned self] in conditions }, takeLock: { _ in true }, dropLock: {},
                now: { [unowned self] in now }, uptime: { [unowned self] in uptime },
                pause: { [unowned self] in uptime += $0; if uptime > 7000.3, !mac.log.contains("late") { mac.arrivesLate() } },
                report: { _ in }))
            uptime = 5000
            (mac.exists, mac.hasUnfinishedCommand) = (true, true)
            core.handle(.restore(anyones: false))
            XCTAssertTrue(mac.exists)
            uptime = 7000
            mac.hasUnfinishedCommand = false
            mac.answers = [false: result]
            core.tick()
            XCTAssertTrue(mac.exists, "\(result): sleep is off now")
            mac.answers = [:]
            for _ in 0..<10 where !core.isDone { uptime += max(0.1, core.untilNextTick); core.tick() }
            XCTAssertTrue(core.isDone)
            XCTAssertFalse(mac.exists)
            XCTAssertFalse(mac.off)
        }
    }

    func testARemovedRuleIsNamed() {
        start()
        mac.answers = [false: .refused]
        core.handle(.stop)
        XCTAssertEqual(events.last, .stuck(.needsSetup))
    }

    func testTheDeadlineEndsIt() {
        start(25)
        core.tick()
        XCTAssertEqual(events, [.on])
        while !core.isDone { pass(max(0.1, core.untilNextTick)); core.tick() }
        XCTAssertEqual(events, [.on, .off(.deadline)])
    }

    func testSettingTheClockBackDoesntMakeItLonger() {
        start(3600)
        now -= 7200
        pass(3600)
        core.tick()
        XCTAssertEqual(events.last, .off(.deadline))
    }

    func testSettingTheClockForwardPastTheDeadlineEndsIt() {
        start(3600)
        now += 3600
        core.tick()
        XCTAssertEqual(events.last, .off(.deadline))
    }

    func testNoSessionIsLongerThanTheLongest() {
        core.handle(.start(version: AwakeGuard.version, deadline: .distantFuture, seconds: 1_000_000, rules: AwakeRules()))
        XCTAssertEqual(events, [.on])
        pass(AwakePlan.longest)
        core.tick()
        XCTAssertEqual(events.last, .off(.deadline))
    }

    func testAnotherEndTakesTheOldOnesPlace() {
        start(3600)
        pass(1800)
        change(7200)
        pass(1900)
        core.tick()
        XCTAssertEqual(events, [.on], "the first end has passed")
        change(60)
        pass(60)
        core.tick()
        XCTAssertEqual(events, [.on, .off(.deadline)])
        XCTAssertEqual(mac.log.filter { $0 == "off" }.count, 1, "sleep was turned off once")
    }

    func testAChangeStartsNothingAndRevivesNothing() {
        change(3600)
        XCTAssertTrue(core.isIdle)
        XCTAssertEqual(mac.log, [])
        start(60)
        mac.answers[false] = .failed
        core.handle(.stop)
        change(3600)
        mac.answers = [:]
        pass(5)
        core.tick()
        XCTAssertEqual(events.last, .off(.stopped))
    }

    func testAnEndThatHasPassedEndsItAtOnce() {
        start(3600)
        change(-5)
        core.tick()
        XCTAssertEqual(events, [.on, .off(.deadline)])
    }

    // MARK: Power

    func testUnpluggingEndsIt() {
        start()
        core.tick()
        conditions.power.source = .battery
        core.tick()
        XCTAssertEqual(events, [.on, .off(.unplugged)])
        XCTAssertFalse(mac.off)
    }

    func testOnBatteryItEndsWhenTheBatteryIsLow() {
        let seconds: TimeInterval = 3600
        conditions.power = PowerReading(source: .battery, percent: 22)
        core.handle(.start(version: AwakeGuard.version, deadline: now.addingTimeInterval(seconds), seconds: seconds, rules: AwakeRules(allowsBattery: true)))
        core.tick()
        conditions.power.percent = 21
        core.tick()
        XCTAssertEqual(events, [.on])
        conditions.power.percent = 20
        core.tick()
        XCTAssertEqual(events, [.on, .off(.batteryLow)])
        XCTAssertFalse(mac.off)
    }

    func testABatteryThatCantBeReadEndsIt() {
        conditions.power = PowerReading(source: .battery, percent: nil)
        mac.exists = true // The guard before this one died.
        core.handle(.start(version: AwakeGuard.version, deadline: now.addingTimeInterval(600), seconds: 600, rules: AwakeRules(allowsBattery: true)))
        XCTAssertEqual(events, [.on])
        core.tick()
        XCTAssertEqual(events, [.on, .off(.powerUnknown)], "the start was the first time")
    }

    func testWhatCantBeReadStartsNothing() {
        for (power, allowsBattery) in [(PowerReading(source: .unknown, percent: 80), false), (PowerReading(source: .battery, percent: nil), true)] {
            conditions.power = power
            events = []
            let core = AwakeGuardCore(world: world)
            core.handle(.start(version: AwakeGuard.version, deadline: now.addingTimeInterval(600), seconds: 600, rules: AwakeRules(allowsBattery: allowsBattery)))
            XCTAssertEqual(events, [.notStarted(.failed)])
        }
        XCTAssertEqual(mac.log, [], "sleep was never turned off")
    }

    func testOnlyCriticalHeatEndsIt() {
        conditions = AwakeConditions(power: PowerReading(source: .battery, percent: 80), isLidClosed: true)
        core.handle(.start(version: AwakeGuard.version, deadline: now.addingTimeInterval(600), seconds: 600, rules: AwakeRules(allowsBattery: true)))
        conditions.heat = .serious
        for _ in 1...3 { core.tick() }
        XCTAssertEqual(events, [.on], "long work with the lid closed")
        conditions.heat = .critical
        core.tick()
        XCTAssertEqual(events, [.on, .off(.hot)])
    }

    /// Without the field, nobody allowed the battery in a way that this helper understands.
    func testAMessageWithoutTheRulesIsNoMessage() {
        let line = Data(#"{"start":{"version":3,"deadline":0,"seconds":60,"rules":{}}}"#.utf8)
        XCTAssertNil(try? JSONDecoder().decode(AwakeGuard.Message.self, from: line))
    }

    /// With a display on it, a closed lid alone doesn't put this Mac to sleep.
    func testAMacThatGetsTooHotSleeps() {
        start()
        mac.closedLidWantsSleep = false
        conditions.isLidClosed = true
        conditions.heat = .critical
        core.tick()
        XCTAssertEqual(events, [.on, .off(.hot)])
        leave()
        XCTAssertEqual(mac.log.last, "sleep")
    }

    func testAnOpenMacThatIsTooHotIsNotPutToSleep() {
        start()
        conditions.heat = .critical
        core.tick()
        XCTAssertEqual(events, [.on, .off(.hot)])
        leave()
        XCTAssertFalse(mac.log.contains("sleep"))
    }

    /// Keynod sees the heat too, and may be the first to say stop. It cools down a little before the Mac sleeps.
    func testAMacThatIsTooHotSleepsAlsoWhenKeynodEndsIt() {
        start()
        mac.closedLidWantsSleep = false
        conditions.isLidClosed = true
        conditions.heat = .critical
        core.handle(.stop)
        XCTAssertEqual(events, [.on, .off(.stopped)])
        conditions.heat = .serious
        leave()
        XCTAssertEqual(mac.log.last, "sleep")
    }

    func testAnOpenMacThatIsTooHotIsNotPutToSleepByAStopEither() {
        start()
        mac.closedLidWantsSleep = false
        conditions.heat = .critical
        core.handle(.stop)
        leave()
        XCTAssertFalse(mac.log.contains("sleep"))
    }

    func testAChangeCanTakeTheBatteryAway() {
        let battery = AwakeRules(allowsBattery: true)
        conditions.power = PowerReading(source: .battery, percent: 80)
        core.handle(.start(version: AwakeGuard.version, deadline: now.addingTimeInterval(600), seconds: 600, rules: battery))
        core.tick()
        change(600)
        core.tick()
        XCTAssertEqual(events, [.on, .off(.unplugged)])
    }

    func testUnpluggedBeforeItStartsMeansNoStart() {
        conditions.power.source = .battery
        start()
        XCTAssertEqual(events, [.notStarted(.failed)])
        XCTAssertEqual(mac.log, [])
    }

    func testPowerThatCantBeReadEndsItAtTheSecondTry() {
        start()
        conditions.power.source = .unknown
        core.tick()
        XCTAssertEqual(events, [.on])
        conditions.power.source = .charger
        core.tick()
        conditions.power.source = .unknown
        core.tick()
        XCTAssertEqual(events, [.on], "not two in a row")
        core.tick()
        XCTAssertEqual(events, [.on, .off(.powerUnknown)])
    }

    func testSomeoneElseTurningSleepOnEndsItWithoutAFight() {
        start()
        mac.saved = false
        mac.off = false
        let before = mac.log.count
        core.tick()
        XCTAssertEqual(events.last, .off(.turnedOnElsewhere))
        XCTAssertEqual(Array(mac.log[before...]), ["unmark"])
    }

    func testOneWrongReadingEndsNothing() {
        start()
        mac.off = false // `saved` is still off, so the next look is right again.
        mac.delay = 0
        core.tick()
        XCTAssertEqual(events, [.on])
        XCTAssertTrue(mac.off)
    }

    func testTheNextLookIsSoonAndNeverAfterTheEnd() {
        start(3600)
        XCTAssertLessThanOrEqual(core.untilNextTick, 15)
        pass(3597)
        XCTAssertEqual(core.untilNextTick, 3, accuracy: 0.5)
    }

    func testAFailedReadDuringASessionProvesNothing() {
        start()
        mac.readable = false
        core.tick()
        XCTAssertEqual(events, [.on])
        XCTAssertFalse(core.isDone)
    }

    // MARK: Keynod is gone

    func testACrashOfKeynodTurnsSleepBackOn() {
        start()
        core.appIsGone()
        XCTAssertFalse(mac.off)
        XCTAssertFalse(mac.exists)
        XCTAssertTrue(core.isDone)
    }

    func testWithoutKeynodItGivesUpAfterTwoMinutesAndLeavesTheMark() {
        start()
        mac.answers = [false: .failed]
        core.appIsGone()
        let began = uptime
        // As `run` does it: Keynod is still gone at every look.
        while !core.isDone, uptime - began < 1000 { pass(max(0.1, core.untilNextTick)); core.appIsGone() }
        XCTAssertLessThan(uptime - began, AwakeGuardCore.patience + 60)
        XCTAssertGreaterThanOrEqual(uptime - began, AwakeGuardCore.patience)
        XCTAssertTrue(mac.exists)
    }

    func testASignalGetsOneTry() {
        start()
        core.terminate()
        XCTAssertFalse(mac.off)
        XCTAssertTrue(core.isDone)
    }

    func testASignalWhileStuckLeavesTheMark() {
        start()
        mac.answers = [false: .failed]
        core.terminate()
        XCTAssertTrue(core.isDone)
        XCTAssertTrue(mac.exists)
    }

    func testWithNothingToldItDoesNothing() {
        core.tick()
        core.appIsGone()
        XCTAssertTrue(core.isDone)
        XCTAssertEqual(mac.log, [])
        XCTAssertEqual(events, [])
    }

    // MARK: Leftovers

    func testRestoreTurnsSleepOnAlsoWhenAnotherGuardHangs() {
        lockIsFree = false
        mac.off = true
        mac.exists = true
        core.handle(.restore(anyones: false))
        XCTAssertFalse(mac.off, "at once")
        XCTAssertEqual(events, [], "the other one may still have a command on its way")
        for _ in 0..<12 { pass(5); core.tick() }
        XCTAssertEqual(events, [.off(.restored)])
        XCTAssertTrue(mac.exists, "so Keynod looks again")
    }

    func testACommandThatComesTooLateIsUndone() {
        lockIsFree = false
        mac.off = true
        mac.exists = true
        core.handle(.restore(anyones: false))
        (mac.off, mac.saved) = (true, nil) // The other guard's.
        lockIsFree = true
        pass(5)
        core.tick()
        XCTAssertEqual(events, [.off(.restored)])
        XCTAssertFalse(mac.off)
        XCTAssertFalse(mac.exists)
    }

    func testAStartThatTakesLongDoesNotMakeTheSessionLonger() {
        mac.onCommand = { [unowned self] _ in pass(9) }
        start(60)
        XCTAssertEqual(events, [.on])
        now -= 7200
        pass(60 - 18)
        core.tick()
        XCTAssertEqual(events.last, .off(.deadline))
    }

    func testEveryStopGetsAnAnswer() {
        start()
        mac.answers = [false: .failed]
        mac.delay = .max
        core.handle(.stop)
        for _ in 0..<3 { pass(5); core.tick() }
        XCTAssertEqual(events, [.on, .stuck(.failed)], "once is enough while it keeps trying")
        core.handle(.stop)
        XCTAssertEqual(events, [.on, .stuck(.failed), .stuck(.failed)], "someone clicked Try Again")
    }

    func testARestoreThatIsRefusedKeepsTrying() {
        mac.off = true
        mac.exists = true
        mac.answers = [false: .refused]
        core.handle(.restore(anyones: false))
        XCTAssertEqual(events, [.stuck(.needsSetup)])
        XCTAssertFalse(core.isDone)
        XCTAssertTrue(mac.exists)
    }

    func testAnotherAppsSettingWithoutTheRuleIsNotKeynodsProblem() {
        mac.off = true
        mac.answers = [false: .refused]
        core.handle(.restore(anyones: true))
        XCTAssertEqual(events, [.notStarted(.needsSetup)])
        XCTAssertTrue(core.isDone)
    }

    func testRestoreWithoutAMarkNeedsTheUsersWord() {
        mac.off = true
        core.handle(.restore(anyones: false))
        XCTAssertEqual(mac.log, [])
        XCTAssertTrue(mac.off)
        XCTAssertEqual(events, [.off(.restored)])
    }

    func testTheUserMayUndoWhatAnotherAppDid() {
        mac.off = true
        core.handle(.restore(anyones: true))
        XCTAssertEqual(events, [.off(.restored)])
        XCTAssertFalse(mac.off)
    }

    // MARK: The lid

    func testAClosedMacIsPutToSleepAfterTheSession() {
        start(5)
        mac.closedLidWantsSleep = true
        mac.refusesSleep = 1
        pass(5)
        core.tick()
        XCTAssertEqual(events.last, .off(.deadline))
        XCTAssertFalse(mac.log.contains("sleep"), "Keynod gets a moment to tell the iPhone")
        leave()
        XCTAssertEqual(mac.log.suffix(3), ["unmark", "sleep", "sleep"], "the kernel may need a moment")
    }

    /// What `AwakeGuard.run` does until the guard is done.
    private func leave(isAppGone: Bool = false) {
        let began = uptime
        while !core.isDone, uptime - began < 60 {
            pass(max(0.05, core.untilNextTick))
            if isAppGone { core.appIsGone() } else { core.tick() }
        }
        XCTAssertTrue(core.isDone)
    }

    func testAClosedMacIsPutToSleepWhenKeynodCrashed() {
        start()
        mac.closedLidWantsSleep = true
        core.appIsGone()
        leave(isAppGone: true)
        XCTAssertEqual(mac.log.filter { $0 == "sleep" }.count, 1)
    }

    /// Stop and Start on the iPhone, one right after the other.
    func testTheLastSessionDoesntPutTheMacToSleepOverTheNextOne() {
        start()
        mac.closedLidWantsSleep = true
        core.handle(.stop)
        XCTAssertEqual(events.last, .off(.stopped))
        XCTAssertFalse(hasLock, "the next one starts at once")
        mac.exists = true
        leave()
        XCTAssertFalse(mac.log.contains("sleep"))
    }

    /// It couldn't take the mark away, or left it for the next look. No session has begun.
    func testItsOwnMarkDoesNotKeepAClosedMacAwake() {
        lockIsFree = false
        (mac.off, mac.exists, mac.closedLidWantsSleep) = (true, true, true)
        core.handle(.restore(anyones: false))
        for _ in 0..<40 where !core.isDone {
            pass(max(0.05, core.untilNextTick))
            core.tick()
        }
        XCTAssertEqual(events, [.off(.restored)])
        XCTAssertTrue(mac.exists)
        XCTAssertEqual(mac.log.last, "sleep")
    }

    func testNorOverAnotherAppsSetting() {
        start()
        mac.closedLidWantsSleep = true
        core.handle(.stop)
        mac.off = true
        mac.saved = true
        leave()
        XCTAssertFalse(mac.log.contains("sleep"))
    }

    func testKeynodCanSayThatTheMacMustNotSleepNow() {
        start()
        mac.closedLidWantsSleep = true
        core.handle(.stop)
        core.handle(.skipSleep)
        XCTAssertTrue(core.isDone)
        XCTAssertFalse(mac.log.contains("sleep"))
    }

    func testNorAfterItSaidSoBefore() {
        start()
        mac.closedLidWantsSleep = true
        core.handle(.skipSleep)
        XCTAssertEqual(events, [.on])
        core.handle(.stop)
        XCTAssertEqual(events.last, .off(.stopped))
        XCTAssertTrue(core.isDone)
        XCTAssertFalse(mac.log.contains("sleep"))
    }

    /// Keynod's own timer fires at the end too, and its Stop arrives while the guard is busy with sudo.
    func testASecondStopDoesNotKeepAClosedMacAwake() {
        start(5)
        mac.closedLidWantsSleep = true
        pass(5)
        core.tick()
        XCTAssertEqual(events.last, .off(.deadline))
        core.handle(.stop)
        leave()
        XCTAssertTrue(mac.log.contains("sleep"))
    }

    func testAnOpenMacIsNot() {
        start()
        core.handle(.stop)
        XCTAssertEqual(events.last, .off(.stopped))
        XCTAssertTrue(core.isDone)
        XCTAssertFalse(mac.log.contains("sleep"))
    }

    func testNorOneThatWasOpenedMeanwhile() {
        start()
        mac.closedLidWantsSleep = true
        core.handle(.stop)
        mac.closedLidWantsSleep = false
        leave()
        XCTAssertFalse(mac.log.contains("sleep"))
    }

    func testAClosedMacIsNotPutToSleepWhileLoggingOut() {
        start()
        mac.closedLidWantsSleep = true
        core.terminate()
        XCTAssertEqual(events.last, .off(.signal))
        XCTAssertFalse(mac.log.contains("sleep"))
    }

    func testNorAfterSomeoneRanPmset() {
        start()
        mac.closedLidWantsSleep = true
        mac.saved = false
        mac.off = false
        core.tick()
        XCTAssertEqual(events.last, .off(.turnedOnElsewhere))
        XCTAssertTrue(core.isDone)
        XCTAssertFalse(mac.log.contains("sleep"))
    }

    // MARK: Checking the setup

    func testACheckChangesNothing() {
        core.handle(.check)
        XCTAssertEqual(events, [.ready])
        XCTAssertEqual(mac.log, ["on"], "sleep was on")
        XCTAssertTrue(core.isDone)
    }

    func testACheckSaysThatTheRuleIsMissing() {
        mac.answers[false] = .refused
        core.handle(.check)
        XCTAssertEqual(events, [.notStarted(.needsSetup)])
    }

    func testACheckThatFailsOrHasToWaitSaysSo() {
        mac.answers[false] = .failed
        core.handle(.check)
        XCTAssertEqual(events, [.notStarted(.failed)])
    }

    func testNoCheckWhileAnotherGuardWorks() {
        lockIsFree = false
        core.handle(.check)
        XCTAssertEqual(events, [.notStarted(.busy)])
        XCTAssertEqual(mac.log, [])
    }

    /// Then the same command would turn it on.
    func testNoCheckWhileSleepIsOff() {
        mac.off = true
        core.handle(.check)
        XCTAssertEqual(events, [.notStarted(.takenByOther)])
        XCTAssertEqual(mac.log, [])
    }

    // MARK: Messages

    func testMessagesSurviveTheTrip() throws {
        for message in [AwakeGuard.Message.start(version: 1, deadline: now, seconds: 12.5, rules: AwakeRules()),
                        .change(deadline: now, seconds: 1, rules: AwakeRules(allowsBattery: true)), .restore(anyones: true), .check, .stop, .skipSleep] {
            XCTAssertEqual(try JSONDecoder().decode(AwakeGuard.Message.self, from: JSONEncoder().encode(message)), message)
        }
        for event in [AwakeGuard.Event.on, .ready, .notStarted(.busy), .stuck(.failed), .off(.deadline), .off(.batteryLow), .off(.hot)] {
            XCTAssertEqual(try JSONDecoder().decode(AwakeGuard.Event.self, from: JSONEncoder().encode(event)), event)
        }
    }

    func testLinesAreCutWhereverTheBytesAre() {
        var lines = AwakeGuardLines()
        XCTAssertEqual(lines.add(Array("one\ntw".utf8)), [Data("one".utf8)])
        XCTAssertEqual(lines.add(Array("o\n\nthree\nfo".utf8)), [Data("two".utf8), Data("three".utf8)])
        XCTAssertEqual(lines.add(Array("ur\n".utf8)), [Data("four".utf8)])
    }

    // MARK: A real process, with a script in place of the guard

    private func script(_ text: String) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("keynod-guard-\(UUID().uuidString)")
        try Data("#!/bin/sh\n\(text)\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        return file
    }

    func testKeynodHearsTheGuardAndCanWaitForItsLastWord() throws {
        let heard = expectation(description: "on, off and gone")
        heard.expectedFulfillmentCount = 3
        let guardProcess = try AwakeGuardProcess(executable: script("""
        [ "$1" = --awake-guard ] && echo '{"on":{}}'
        read line
        [ "$line" = '{"stop":{}}' ] && echo '{"off":{"_0":"stopped"}}'
        """)) { _ in heard.fulfill() }
        XCTAssertFalse(guardProcess.waitUntilOver(0.05))
        guardProcess.send(.stop)
        XCTAssertTrue(guardProcess.waitUntilOver(10))
        wait(for: [heard], timeout: 10)
    }

    /// Someone who quits shouldn't wait for the whole time when the guard has said already that it didn't work.
    func testAGuardThatIsStuckEndsTheWaitButNotTheSession() throws {
        let guardProcess = try AwakeGuardProcess(executable: script("""
        read line
        echo '{"stuck":{"_0":"needsSetup"}}'
        read line
        echo '{"off":{"_0":"stopped"}}'
        """)) { _ in }
        guardProcess.send(.stop)
        let asked = Date()
        XCTAssertFalse(guardProcess.waitUntilOver(10))
        XCTAssertLessThan(Date().timeIntervalSince(asked), 9)
        guardProcess.send(.stop)
        XCTAssertTrue(guardProcess.waitUntilOver(10), "it can still work later")
    }

    func testAGuardThatDiesWithoutALastWordIsNotOver() throws {
        let guardProcess = try AwakeGuardProcess(executable: script("exit 1")) { _ in }
        XCTAssertFalse(guardProcess.waitUntilOver(10))
        guardProcess.send(.stop) // must not end Keynod with a SIGPIPE
    }

    func testTheGuardHearsThatKeynodIsGone() throws {
        let sign = FileManager.default.temporaryDirectory.appendingPathComponent("keynod-gone-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: sign) }
        var guardProcess: AwakeGuardProcess? = try AwakeGuardProcess(
            executable: script("while read line; do :; done; echo gone > '\(sign.path)'")) { _ in }
        guardProcess?.send(.stop)
        guardProcess = nil
        let end = Date().addingTimeInterval(10)
        while !FileManager.default.fileExists(atPath: sign.path), Date() < end { usleep(50_000) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: sign.path))
    }

    func testAGuardThatHangsCanBeEnded() throws {
        let gone = expectation(description: "gone")
        let guardProcess = try AwakeGuardProcess(executable: script("trap '' TERM; while :; do sleep 0.1; done")) {
            if $0 == nil { gone.fulfill() }
        }
        guardProcess.kill()
        wait(for: [gone], timeout: 10)
    }

    #if os(macOS)
    // MARK: The real switch, with a command that changes nothing

    /// `sudo` can't be ended once it runs, and may turn sleep off after the guard that started it was killed.
    func testACommandThatIsLateKeepsTheNextGuardOut() throws {
        let folder = try folder(), lock = AwakeLock(folder: folder), next = AwakeLock(folder: folder)
        XCTAssertTrue(lock.take(for: 0))
        XCTAssertFalse(next.take(for: 0))
        let sleep = SystemSleepSwitch(lock: lock, timeout: 0.1)
        XCTAssertNil(sleep.run("/bin/sleep", ["2"], turnsOff: true))
        XCTAssertTrue(sleep.hasUnfinishedCommand)
        lock.drop() // As if the guard was killed.
        XCTAssertFalse(next.take(for: 0))
        XCTAssertTrue(next.take(for: 10))
    }

    func testALateCommandThatTurnsSleepOnDoesNoHarm() throws {
        let sleep = SystemSleepSwitch(timeout: 0.1)
        XCTAssertNil(sleep.run("/bin/sleep", ["1"]))
        XCTAssertFalse(sleep.hasUnfinishedCommand)
        XCTAssertEqual(sleep.run("/usr/bin/true", []), 0)
    }
    #endif

    // MARK: The mark

    private func folder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    func testAMarkThatCantBeWrittenThrows() {
        XCTAssertThrowsError(try AwakeMarkFile(folder: URL(fileURLWithPath: "/nowhere-\(UUID().uuidString)")).place())
    }

    func testTheMarkFile() throws {
        let folder = try folder()
        let mark = AwakeMarkFile(folder: folder), file = folder.appendingPathComponent(AwakeMarkFile.fileName)
        XCTAssertFalse(mark.exists)
        try mark.place()
        XCTAssertTrue(mark.exists)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.intValue, 0o600)
        try mark.place()
        mark.remove()
        XCTAssertFalse(mark.exists)
        mark.remove()
        try Data("damaged".utf8).write(to: file)
        XCTAssertTrue(mark.exists, "a damaged one still counts")
    }
}
