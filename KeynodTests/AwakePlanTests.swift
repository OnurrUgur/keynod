import XCTest

/// When a session ends: lengths, times of day, clock changes, and what the power says.
final class AwakePlanTests: XCTestCase {
    private func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    // MARK: Lengths

    func testALengthEndsThatMuchLater() throws {
        let now = date("2026-12-30T17:10:42Z")
        XCTAssertEqual(try AwakePlan.minutes(60).end(from: now), date("2026-12-30T18:10:42Z"))
        XCTAssertEqual(try AwakePlan.minutes(1).end(from: now), date("2026-12-30T17:11:42Z"))
        XCTAssertEqual(try AwakePlan.minutes(25 * 60).end(from: now), date("2026-12-31T18:10:42Z"))
    }

    func testLengthsThatMakeNoSense() {
        let now = Date()
        for (plan, problem) in [
            (AwakePlan.minutes(0), AwakePlan.Problem.over), (.minutes(-5), .over), (.minutes(26 * 60 + 1), .tooLong),
            (.minutes(.max / 60), .tooLong), (.until(now), .over), (.until(now.addingTimeInterval(-1)), .over),
            (.until(now.addingTimeInterval(59)), .tooShort), (.until(now.addingTimeInterval(27 * 3600)), .tooLong)
        ] {
            XCTAssertThrowsError(try plan.end(from: now), "\(plan)") { XCTAssertEqual($0 as? AwakePlan.Problem, problem, "\(plan)") }
        }
    }

    func testEveryPresetIsAllowed() throws {
        for minutes in AwakeForm.lengths { XCTAssertNoThrow(try AwakePlan.minutes(minutes).end(from: Date())) }
    }

    // MARK: Times of day

    func testATimeIsTodayOrElseTomorrow() {
        let istanbul = calendar("Europe/Istanbul")
        let now = date("2026-12-30T20:10:00+03:00")
        XCTAssertEqual(AwakePlan.next(hour: 23, minute: 30, after: now, calendar: istanbul), date("2026-12-30T23:30:00+03:00"))
        XCTAssertEqual(AwakePlan.next(hour: 9, minute: 0, after: now, calendar: istanbul), date("2026-12-31T09:00:00+03:00"))
        XCTAssertEqual(AwakePlan.next(hour: 20, minute: 10, after: now, calendar: istanbul), date("2026-12-31T20:10:00+03:00"),
                       "exactly now is no time to stay awake for")
        XCTAssertEqual(AwakePlan.next(hour: 20, minute: 11, after: now, calendar: istanbul), date("2026-12-31T20:11:00+03:00"))
        XCTAssertEqual(AwakePlan.next(hour: 20, minute: 12, after: now, calendar: istanbul), date("2026-12-30T20:12:00+03:00"))
        XCTAssertEqual(AwakePlan.next(hour: 0, minute: 0, after: now, calendar: istanbul), date("2026-12-31T00:00:00+03:00"))
    }

    func testTimesThatDontExistOnAnyClock() {
        XCTAssertNil(AwakePlan.next(hour: 24, minute: 0, after: Date()))
        XCTAssertNil(AwakePlan.next(hour: 9, minute: 60, after: Date()))
        XCTAssertNil(AwakePlan.next(hour: -1, minute: 0, after: Date()))
    }

    /// New York, 14 March 2027: 02:00 becomes 03:00.
    func testATimeTheClockSkipsBecomesTheNextOne() {
        let newYork = calendar("America/New_York")
        let now = date("2027-03-13T22:00:00-05:00")
        XCTAssertEqual(AwakePlan.next(hour: 2, minute: 30, after: now, calendar: newYork), date("2027-03-14T03:00:00-04:00"))
        XCTAssertEqual(AwakePlan.next(hour: 9, minute: 0, after: now, calendar: newYork), date("2027-03-14T09:00:00-04:00"), "ten hours, not eleven")
    }

    /// New York, 1 November 2026: 02:00 becomes 01:00 again.
    func testATimeTheClockShowsTwiceIsTheFirst() {
        let newYork = calendar("America/New_York")
        let now = date("2026-10-31T23:00:00-04:00")
        XCTAssertEqual(AwakePlan.next(hour: 1, minute: 30, after: now, calendar: newYork), date("2026-11-01T01:30:00-04:00"))
    }

    func testTheNextMorningFitsOnTheLongestDay() throws {
        let newYork = calendar("America/New_York")
        let now = date("2026-10-31T09:00:01-04:00")
        let plan = AwakePlan.nextMorning(after: now, calendar: newYork)
        XCTAssertEqual(plan, .until(date("2026-11-01T09:00:00-05:00")))
        XCTAssertNoThrow(try plan.end(from: now), "24 hours, 59 minutes and 59 seconds")
        XCTAssertNoThrow(try AwakePlan.nextMorning(after: date("2026-10-31T08:59:30-04:00"), calendar: newYork).end(from: date("2026-10-31T08:59:30-04:00")))
    }

    /// The moon must start something at any time of any day.
    func testTheNextMorningIsAlwaysPossible() {
        for zone in ["America/New_York", "Europe/Istanbul", "Europe/Berlin", "Australia/Lord_Howe", "Asia/Kathmandu"] {
            let calendar = calendar(zone)
            var now = date("2026-01-01T00:00:30Z")
            while now < date("2027-01-01T00:00:00Z") {
                XCTAssertNoThrow(try AwakePlan.nextMorning(after: now, calendar: calendar).end(from: now), "\(zone) \(now)")
                now += 7 * 3600 + 59 * 60
            }
        }
        let berlin = calendar("Europe/Berlin")
        for second in stride(from: 0.0, to: 3600, by: 7) {
            let now = date("2026-12-30T08:30:00+01:00").addingTimeInterval(second)
            XCTAssertNoThrow(try AwakePlan.nextMorning(after: now, calendar: berlin).end(from: now), "\(now)")
        }
    }

    /// An end is an instant, so taking the Mac to another time zone doesn't move it.
    func testTheEndDoesntMoveWithTheTimeZone() throws {
        let now = date("2026-12-30T20:00:00+03:00")
        let end = try AwakePlan.nextMorning(after: now, calendar: calendar("Europe/Istanbul")).end(from: now)
        XCTAssertEqual(end, date("2026-12-31T06:00:00Z"))
    }

    // MARK: The form

    func testTheFormStartsWithAnHour() throws {
        let now = date("2026-12-30T17:10:42Z")
        let form = AwakeForm(now: now, calendar: calendar("Europe/Istanbul"))
        XCTAssertEqual(try form.end(now: now), date("2026-12-30T18:10:42Z"))
        XCTAssertEqual(form.time, date("2026-12-30T19:00:00Z"), "a full hour, more than one hour away")
    }

    func testACustomLength() throws {
        let now = date("2026-12-30T17:10:42Z")
        var form = AwakeForm(now: now)
        form.choice = .custom
        form.hours = "3"
        form.minutes = "5"
        XCTAssertEqual(try form.end(now: now), date("2026-12-30T20:15:42Z"))
        form.hours = "0"
        form.minutes = ""
        XCTAssertThrowsError(try form.end(now: now)) { XCTAssertEqual($0 as? AwakePlan.Problem, .over) }
        form.minutes = "90"
        XCTAssertEqual(try form.end(now: now), date("2026-12-30T18:40:42Z"))
        form.minutes = "0"
        form.hours = "26"
        XCTAssertNoThrow(try form.end(now: now))
        form.minutes = "1"
        XCTAssertThrowsError(try form.end(now: now)) { XCTAssertEqual($0 as? AwakePlan.Problem, .tooLong) }
        form.minutes = "30"
        for text in ["1.5", "1,5", "-2", "two", "99999999999999999999"] {
            form.hours = text
            XCTAssertThrowsError(try form.end(now: now), text) { XCTAssertEqual($0 as? AwakePlan.Problem, .over, text) }
        }
    }

    /// The date picker keeps the day it was opened on. Only the time counts.
    func testATimeIsTheNextOneOnTheClock() throws {
        let istanbul = calendar("Europe/Istanbul")
        let now = date("2026-12-30T20:10:00+03:00")
        var form = AwakeForm(now: now, calendar: istanbul)
        form.choice = .time
        form.time = date("2026-12-25T07:15:00+03:00")
        XCTAssertEqual(try form.end(now: now, calendar: istanbul), date("2026-12-31T07:15:00+03:00"))
        form.choice = .morning
        XCTAssertEqual(try form.end(now: now, calendar: istanbul), date("2026-12-31T09:00:00+03:00"))
    }

    func testTheBatteryIsAllowedUnlessSomeoneTurnsItOff() {
        XCTAssertTrue(AwakeForm(now: Date()).allowsBattery)
    }

    /// The preview is up to two seconds old when Start is clicked.
    /// Someone who only wants to allow the battery must not get a shorter session with it.
    func testChangingASessionKeepsItsEndUntilAnotherIsPicked() throws {
        let istanbul = calendar("Europe/Istanbul")
        let now = date("2026-12-30T21:00:00+03:00"), end = date("2026-12-31T22:30:20+03:00")
        var form = AwakeForm(now: now)
        form.change(from: end)
        XCTAssertEqual(try form.end(now: now, calendar: istanbul), end)
        XCTAssertEqual(try form.end(now: now.addingTimeInterval(600), calendar: istanbul), end)
        form.choice = .minutes(15)
        XCTAssertEqual(try form.end(now: now, calendar: istanbul), now.addingTimeInterval(900))
        form.change(from: nil)
        XCTAssertEqual(form.choice, .minutes(60))
        form.choice = .same
        XCTAssertThrowsError(try form.end(now: now, calendar: istanbul))
    }

    func testATimeThatIsShownCanStillStart() throws {
        let istanbul = calendar("Europe/Istanbul")
        for second in 0..<60 {
            let shown = date("2026-12-30T20:43:00+03:00").addingTimeInterval(TimeInterval(second))
            guard let end = AwakePlan.next(hour: 20, minute: 45, after: shown, calendar: istanbul) else { return XCTFail("no time") }
            XCTAssertNoThrow(try AwakePlan.until(end).end(from: shown.addingTimeInterval(4)), "\(second)")
        }
    }

    /// From an iPhone a session lasts at least 3 minutes. So a time that is closer means tomorrow, as it does within a minute at the Mac.
    func testATimeThatIsTooCloseForTheIPhoneIsTomorrows() throws {
        let istanbul = calendar("Europe/Istanbul")
        for (now, day) in [("08:56:54", 30), ("08:56:56", 31), ("08:58:30", 31), ("08:59:30", 31), ("09:00:00", 31)] {
            let now = date("2026-12-30T\(now)+03:00")
            var form = AwakeForm(now: now, calendar: istanbul)
            form.shortest = AwakePlan.shortestFromAfar
            form.choice = .morning
            let end = date("2026-12-\(day)T09:00:00+03:00")
            XCTAssertEqual(try form.end(now: now, calendar: istanbul), end)
            form.choice = .time
            form.time = end
            XCTAssertEqual(try form.end(now: now, calendar: istanbul), end)
        }
    }

    func testWhatIsTypedIsAWholeNumberOrNone() {
        for (text, number) in [("3", 3), (" 12 ", 12), ("0", 0), ("", 0), ("90", 90), ("1.5", nil), ("-2", nil), ("10000", nil), ("two", nil)] as [(String, Int?)] {
            XCTAssertEqual(AwakeForm.number(text), number, text)
        }
    }

    // MARK: As people read it

    private func plain(_ text: String) -> String { text.replacingOccurrences(of: "\u{202F}", with: " ").replacingOccurrences(of: "\u{00A0}", with: " ") }

    func testTheClockIsTheRegions() {
        let istanbul = calendar("Europe/Istanbul")
        let evening = date("2026-12-30T20:45:00+03:00")
        func clock(_ locale: String) -> String { plain(AwakeText.clock(evening, calendar: istanbul, locale: Locale(identifier: locale))) }
        XCTAssertEqual(clock("en_US"), "8:45 PM")
        XCTAssertEqual(clock("tr_TR"), "20:45")
        XCTAssertEqual(clock("en_TR"), "20:45", "an app in English on a Mac in Turkey")
        XCTAssertEqual(clock("en_US@hours=h23"), "20:45", "12 or 24 hours is a setting of its own")
        let morning = date("2026-12-31T09:00:00+03:00"), night = date("2026-12-31T00:05:00+03:00")
        for (locale, texts) in ["en_US": ["9:00 AM", "12:05 AM"], "tr_TR": ["09:00", "00:05"], "en_TR": ["09:00", "00:05"], "en_GB": ["09:00", "00:05"]] {
            XCTAssertEqual([morning, night].map { plain(AwakeText.clock($0, calendar: istanbul, locale: Locale(identifier: locale))) }, texts,
                           "as the system's own clock shows it in \(locale)")
        }
        XCTAssertEqual(clock("tr_TR@hours=h12").contains("8:45"), true)
    }

    func testTheDayIsSaid() {
        let newYork = calendar("America/New_York"), us = Locale(identifier: "en_US")
        let now = date("2026-12-30T23:30:00-05:00")
        func day(_ text: String) -> String { plain(AwakeText.day(date(text), now: now, calendar: newYork, locale: us)) }
        XCTAssertEqual(day("2026-12-30T23:45:00-05:00"), "today at 11:45 PM")
        XCTAssertEqual(day("2026-12-31T00:30:00-05:00"), "tomorrow at 12:30 AM")
        XCTAssertEqual(day("2027-01-01T01:00:00-05:00"), "Jan 1, 2027 at 1:00 AM")
        func short(_ text: String) -> String { plain(AwakeText.short(date(text), now: now, calendar: newYork, locale: us)) }
        XCTAssertEqual(short("2026-12-30T23:45:00-05:00"), "11:45 PM")
        XCTAssertEqual(short("2026-12-31T23:45:00-05:00"), "tomorrow at 11:45 PM", "more than a day away, a clock alone would say today")
        XCTAssertEqual(plain(AwakeText.morning(now: now, calendar: newYork, locale: us)), "9:00 AM")
        XCTAssertEqual(AwakeText.morning(now: now, calendar: newYork, locale: Locale(identifier: "tr_TR")), "09:00")
    }

    func testLengthsAreRoundedUp() {
        let us = Locale(identifier: "en_US")
        XCTAssertEqual(plain(AwakeText.length(3600, isWide: true, locale: us)), "1 hour")
        XCTAssertEqual(plain(AwakeText.length(900, isWide: true, locale: us)), "15 minutes")
        XCTAssertEqual(plain(AwakeText.length(5400, isWide: true, locale: us)), "1 hour, 30 minutes")
        XCTAssertEqual(plain(AwakeText.length(5399, isWide: true, locale: us)), "1 hour, 30 minutes")
        XCTAssertEqual(plain(AwakeText.length(20, isWide: true, locale: us)), "1 minute")
        XCTAssertEqual(plain(AwakeText.length(-5, isWide: true, locale: us)), "1 minute")
    }

    // MARK: Power

    private func battery(_ state: String?, _ percent: Int = 80) -> [String: Any] {
        var about: [String: Any] = ["Type": "InternalBattery", "Is Present": true, "Current Capacity": percent, "Max Capacity": 100]
        about["Power Source State"] = state
        return about
    }

    func testWhatMacOSSaysAboutPower() {
        let mains: [String: Any] = ["Type": "UPS", "Power Source State": "AC Power", "Current Capacity": 90, "Max Capacity": 100]
        var ups = mains
        ups["Power Source State"] = "Battery Power"
        for (sources, hasLid, expected) in [
            ([battery("AC Power")], true, PowerReading(source: .charger, percent: 80)),
            ([battery("Battery Power", 19)], true, PowerReading(source: .battery, percent: 19)),
            ([battery("Off Line")], true, PowerReading(source: .unknown, percent: 80)),
            ([battery(nil)], true, PowerReading(source: .unknown, percent: 80)),
            // A laptop always has a battery to tell about. A desktop Mac has nothing to tell.
            ([], true, PowerReading(source: .unknown)),
            ([], false, PowerReading(source: .charger)),
            ([mains], false, PowerReading(source: .charger, percent: 90)),
            ([ups], false, PowerReading(source: .battery, percent: 90)),
            ([ups, battery("AC Power", 70)], true, PowerReading(source: .battery, percent: 70)),
            // A UPS doesn't say how full the Mac's own battery is.
            ([mains], true, PowerReading(source: .unknown)),
            ([mains, ["Type": "InternalBattery", "Power Source State": "Battery Power", "Current Capacity": 0, "Max Capacity": 0]], true,
             PowerReading(source: .battery))
        ] as [([[String: Any]], Bool, PowerReading)] {
            XCTAssertEqual(PowerReading.read(sources, hasLid: hasLid), expected, "\(sources) \(hasLid)")
        }
    }

    func testCapacityIsAShareOfTheWhole() {
        var about = battery("Battery Power")
        about["Current Capacity"] = 1200
        about["Max Capacity"] = 6000
        XCTAssertEqual(PowerReading.read([about], hasLid: true).percent, 20)
        about["Max Capacity"] = 1199
        XCTAssertNil(PowerReading.read([about], hasLid: true).percent, "more than full")
        about["Max Capacity"] = 0
        XCTAssertNil(PowerReading.read([about], hasLid: true).percent)
        about["Max Capacity"] = 6000
        about["Is Present"] = false
        XCTAssertNil(PowerReading.read([about], hasLid: true).percent)
    }

    func testWhetherItChargesComesFromTheBattery() {
        for charging in [true, false] {
            var about = battery("AC Power", 8)
            about["Is Charging"] = charging
            XCTAssertEqual(PowerReading.read([about], hasLid: true).isCharging, charging)
        }
        XCTAssertNil(PowerReading.read([battery("AC Power")], hasLid: true).isCharging)
    }

    private func on(_ source: PowerReading.Source, _ percent: Int? = nil, _ heat: AwakeConditions.Heat = .normal, lidClosed: Bool = false) -> AwakeConditions {
        AwakeConditions(power: PowerReading(source: source, percent: percent), heat: heat, isLidClosed: lidClosed)
    }

    func testOnlyAChargerStartsASession() {
        let rules = AwakeRules()
        XCTAssertNil(rules.stopsStart(on(.charger)))
        XCTAssertNil(rules.stopsStart(on(.charger, 3)))
        XCTAssertEqual(rules.stopsStart(on(.battery, 100)), .unplugged)
        XCTAssertEqual(rules.stopsStart(on(.unknown, 100)), .powerUnknown)
    }

    func testABatteryThatIsAllowed() {
        let rules = AwakeRules(allowsBattery: true)
        XCTAssertNil(rules.stopsStart(on(.battery, 21)))
        XCTAssertEqual(rules.stopsStart(on(.battery, 20)), .batteryLow)
        XCTAssertEqual(rules.stopsStart(on(.battery, 0)), .batteryLow)
        XCTAssertNil(rules.stopsStart(on(.charger, 5)), "it can charge now")
        XCTAssertEqual(rules.stopsStart(on(.battery)), .powerUnknown, "there is no telling when it is empty")
        XCTAssertEqual(rules.stopsStart(on(.unknown)), .powerUnknown)
        XCTAssertNil(rules.stopsStart(on(.unknown, 80)))
        XCTAssertEqual(rules.stopsStart(on(.unknown, 15)), .batteryLow)
    }

    /// A power bank, or the charger of a phone.
    func testAChargerThatIsTooWeak() {
        func charger(_ percent: Int, charging: Bool?) -> AwakeConditions {
            AwakeConditions(power: PowerReading(source: .charger, percent: percent, isCharging: charging))
        }
        for rules in [AwakeRules(), AwakeRules(allowsBattery: true)] {
            let weak = charger(10, charging: false)
            XCTAssertNil(rules.stopsStart(weak), "charging may begin in a moment")
            XCTAssertNil(rules.ends(weak, before: charger(11, charging: false)))
            XCTAssertEqual(rules.ends(charger(9, charging: false), before: weak), .batteryLow)
            XCTAssertNil(rules.ends(charger(5, charging: true), before: weak))
            XCTAssertNil(rules.ends(charger(5, charging: nil), before: charger(5, charging: nil)))
            XCTAssertNil(rules.ends(charger(80, charging: false), before: charger(80, charging: false)), "a battery that is kept at 80%")
        }
    }

    func testHeat() {
        let charger = AwakeRules(), battery = AwakeRules(allowsBattery: true)
        XCTAssertEqual(charger.stopsStart(on(.charger, 100, .critical)), .hot)
        XCTAssertEqual(battery.stopsStart(on(.battery, 100, .critical)), .hot)
        XCTAssertNil(charger.stopsStart(on(.charger, 100, .serious, lidClosed: true)), "a long build gets a Mac that warm")
        XCTAssertNil(battery.stopsStart(on(.battery, 100, .serious, lidClosed: true)))
        let warm = on(.battery, 80, .serious, lidClosed: true)
        XCTAssertNil(battery.ends(warm, before: warm), "however long it takes")
    }

    func testAReadingThatMayPassHasToComeTwice() {
        let rules = AwakeRules()
        XCTAssertNil(rules.ends(on(.unknown), before: on(.charger)))
        XCTAssertNil(rules.ends(on(.unknown), before: nil))
        XCTAssertEqual(rules.ends(on(.unknown), before: on(.unknown)), .powerUnknown)
        XCTAssertNil(rules.ends(on(.charger), before: on(.unknown)))
        XCTAssertEqual(rules.ends(on(.battery), before: on(.charger)), .unplugged, "a reading that says battery is enough")
        XCTAssertEqual(rules.ends(on(.charger, 80, .critical), before: on(.charger, 80)), .hot, "at once")
    }
}
