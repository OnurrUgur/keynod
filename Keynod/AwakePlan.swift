import Foundation

/// How long a Stay Awake session lasts, as someone picks it.
enum AwakePlan: Equatable {
    case minutes(Int)
    /// An instant, already picked and shown with its date.
    case until(Date)

    static let presets: [AwakePlan] = [15, 30, 60, 120, 240].map(AwakePlan.minutes)
    static let shortest: TimeInterval = 60
    /// Next 09:00 can be a little over 25 hours away on the day when daylight saving ends.
    static let longest: TimeInterval = 26 * 3600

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

    /// The next time a clock on the wall shows this, at least a minute from now. When daylight saving begins, a time the
    /// clock skips becomes the first one after the gap; when it ends, a time it shows twice is the first of the two.
    static func next(hour: Int, minute: Int, after now: Date, calendar: Calendar = .current) -> Date? {
        guard (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        return calendar.nextDate(after: now.addingTimeInterval(shortest), matching: DateComponents(hour: hour, minute: minute, second: 0),
                                 matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward)
    }

    /// The morning after an evening of unattended work.
    static func nextMorning(after now: Date, calendar: Calendar = .current) -> AwakePlan {
        next(hour: 9, minute: 0, after: now, calendar: calendar).map(AwakePlan.until) ?? .minutes(8 * 60)
    }
}

/// When a session may start and has to end, whatever its time. The guard and the app use the same rules.
struct AwakeRules: Codable, Equatable {
    enum Stop: String, Codable { case unplugged, powerUnknown }

    /// Why a session can't start now, or nil.
    func stopsStart(_ power: PowerReading) -> Stop? {
        switch power.source {
        case .charger: nil
        case .battery: .unplugged
        case .unknown: .powerUnknown
        }
    }

    /// Why a running session ends now, or nil. One reading that fails is no reason; a second one in a row is.
    func ends(_ power: PowerReading, before: PowerReading?) -> Stop? {
        if power.source == .unknown, before?.source != .unknown { return nil }
        return stopsStart(power)
    }
}
