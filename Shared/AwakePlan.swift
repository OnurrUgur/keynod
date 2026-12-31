import Foundation

/// How long a Stay Awake session lasts, as someone picks it.
enum AwakePlan: Equatable {
    case minutes(Int)
    /// An instant, already picked and shown with its date.
    case until(Date)

    static let shortest: TimeInterval = 60
    /// Next 09:00 can be a little over 25 hours away on the day when daylight saving ends.
    static let longest: TimeInterval = 26 * 3600
    /// From the iPhone: the command takes a while to get to the Mac.
    static let shortestFromAfar: TimeInterval = 3 * 60
    /// In percent. On battery, a session ends here and none starts.
    static let lowBattery = 20

    enum Problem: Error, Equatable {
        /// No time at all, or an end that has passed.
        case over
        case tooShort
        case tooLong
    }

    /// When a session that starts (or is changed) now ends: an instant, the same in every time zone. The session
    /// also ends once the same time has passed on a clock that nobody can set, so setting the Mac's clock back
    /// never makes it longer.
    func end(from now: Date) throws -> Date {
        let end = switch self {
        case .minutes(let minutes): now.addingTimeInterval(TimeInterval(minutes) * 60)
        case .until(let date): date
        }
        let length = end.timeIntervalSince(now)
        guard length > 0 else { throw Problem.over }
        guard length >= Self.shortest else { throw Problem.tooShort }
        guard length <= Self.longest else { throw Problem.tooLong }
        return end
    }

    /// The next time a clock on the wall shows this, at least `shortest` from now and a few seconds more, so that
    /// an end can still be started a moment after it was shown. When daylight saving begins, a time the
    /// clock skips becomes the first one after the gap; when it ends, a time it shows twice is the first of the two.
    static func next(hour: Int, minute: Int, after now: Date, shortest: TimeInterval = shortest, calendar: Calendar = .current) -> Date? {
        guard (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        return calendar.nextDate(after: now.addingTimeInterval(shortest + 5), matching: DateComponents(hour: hour, minute: minute, second: 0),
                                 matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward)
    }

    /// The morning after an evening of unattended work.
    static func nextMorning(after now: Date, shortest: TimeInterval = shortest, calendar: Calendar = .current) -> AwakePlan {
        next(hour: 9, minute: 0, after: now, shortest: shortest, calendar: calendar).map(AwakePlan.until) ?? .minutes(8 * 60)
    }
}

/// What someone picks before a session starts or gets another end.
struct AwakeForm: Equatable {
    enum Choice: Hashable {
        case minutes(Int)
        /// Until the next 09:00.
        case morning
        /// `hours` and `minutes`.
        case custom
        /// Until `time`.
        case time
        /// Until `current`, for someone who changes something else.
        case same
    }

    static let lengths = [15, 30, 60, 120, 240]

    var choice = Choice.minutes(60)
    /// As typed. Kept as text, so that nobody gets a length other than the one in the field.
    var hours = "1"
    var minutes = "30"
    /// Only its hour and minute count: the date follows from them, and is shown.
    var time: Date
    /// On unless someone turns it off, which counts for one session.
    var allowsBattery = true
    /// The end of the session that is being changed.
    var current: Date?
    /// A time of day that is closer than this means tomorrow's.
    var shortest = AwakePlan.shortest

    /// `time` starts at a full hour, one to two hours from now.
    init(now: Date, calendar: Calendar = .current) {
        let inAnHour = now.addingTimeInterval(3600)
        time = calendar.nextDate(after: inAnHour, matching: DateComponents(minute: 0, second: 0), matchingPolicy: .nextTime) ?? inAnHour
    }

    /// For a session that runs: it keeps its end until another one is picked.
    mutating func change(from end: Date?) {
        current = end
        choice = end == nil ? .minutes(60) : .same
    }

    func plan(now: Date, calendar: Calendar = .current) -> AwakePlan {
        switch choice {
        case .minutes(let minutes): return .minutes(minutes)
        case .morning: return .nextMorning(after: now, shortest: shortest, calendar: calendar)
        case .custom:
            // Nothing to start when either isn't a number.
            guard let hours = Self.number(hours), let minutes = Self.number(minutes) else { return .minutes(0) }
            return .minutes(hours * 60 + minutes)
        case .same: return current.map(AwakePlan.until) ?? .minutes(0)
        case .time:
            let parts = calendar.dateComponents([.hour, .minute], from: time)
            return AwakePlan.next(hour: parts.hour ?? 0, minute: parts.minute ?? 0, after: now, shortest: shortest, calendar: calendar)
                .map(AwakePlan.until) ?? .minutes(0)
        }
    }

    func end(now: Date, calendar: Calendar = .current) throws -> Date { try plan(now: now, calendar: calendar).end(from: now) }

    /// An empty field is 0. Nil for anything that isn't a whole number, such as "1.5".
    static func number(_ text: String) -> Int? {
        let text = text.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return 0 }
        guard let number = Int(text), (0...9999).contains(number) else { return nil }
        return number
    }
}

/// Times and lengths as people read them: their region's format, and 12 or 24 hours as they set it.
enum AwakeText {
    static func clock(_ date: Date, calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String {
        // Not `Date.FormatStyle`: with 24 hours it writes "9:00" where the system's own clock says "09:00".
        let format = DateFormatter()
        format.calendar = calendar
        format.locale = locale
        format.timeZone = calendar.timeZone
        format.setLocalizedDateFormatFromTemplate("jmm")
        return format.string(from: date)
    }

    /// The same moment on a clock in the zone with this name, such as the Mac's while the iPhone is somewhere else.
    /// Nil when both clocks show the same, or the name isn't known here.
    static func clock(_ date: Date, elsewhere zone: String?, calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String? {
        guard let zone = zone.flatMap(TimeZone.init(identifier:)),
              zone.secondsFromGMT(for: date) != calendar.timeZone.secondsFromGMT(for: date) else { return nil }
        var there = calendar
        there.timeZone = zone
        return clock(date, calendar: there, locale: locale)
    }

    /// "today at 8:45 PM", "tomorrow at 09:00", or with the date when it is further away.
    static func day(_ date: Date, now: Date, calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String {
        let clock = clock(date, calendar: calendar, locale: locale)
        if calendar.isDate(date, inSameDayAs: now) { return "today at \(clock)" }
        if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now), calendar.isDate(date, inSameDayAs: tomorrow) { return "tomorrow at \(clock)" }
        let day = date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone))
        return "\(day) at \(clock)"
    }

    /// A clock alone is today's.
    static func short(_ date: Date, now: Date, calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String {
        calendar.isDate(date, inSameDayAs: now) ? clock(date, calendar: calendar, locale: locale) : day(date, now: now, calendar: calendar, locale: locale)
    }

    /// "09:00" or "9:00 AM", for `AwakeForm.Choice.morning`.
    static func morning(now: Date = Date(), calendar: Calendar = .autoupdatingCurrent, locale: Locale = .autoupdatingCurrent) -> String {
        guard case .until(let date) = AwakePlan.nextMorning(after: now, calendar: calendar) else { return "morning" }
        return clock(date, calendar: calendar, locale: locale)
    }

    /// "1 hr, 24 min", or "1 hour, 24 minutes" when `isWide`. A started minute counts.
    static func length(_ seconds: TimeInterval, isWide: Bool = false, locale: Locale = .autoupdatingCurrent) -> String {
        let minutes = max(1, Int((seconds / 60).rounded(.up)))
        return Duration.seconds(minutes * 60).formatted(
            Duration.UnitsFormatStyle(allowedUnits: [.hours, .minutes], width: isWide ? .wide : .abbreviated).locale(locale))
    }
}
