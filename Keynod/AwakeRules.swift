import Foundation

/// What the Mac is like right now, as far as a session cares.
struct AwakeConditions: Equatable {
    /// As macOS sums it up for apps.
    enum Heat: Int { case normal, serious, critical }

    var power: PowerReading
    var heat = Heat.normal
    var isLidClosed = false
    /// The lid is closed, and nothing but the session keeps this Mac from sleeping (such as a display on a charger).
    var closedLidWantsSleep = false
}

/// When a session may start and has to end, whatever its time. The guard and the app use the same rules.
///
/// They matter most with the lid closed: `pmset disablesleep` also blocks the sleep that macOS would force
/// on an empty battery or a hot Mac.
struct AwakeRules: Codable, Equatable {
    /// Someone allowed it for this one session.
    var allowsBattery = false

    /// At or below this, on battery, there is no session.
    static let lowBattery = AwakePlan.lowBattery
    /// At or below this, a charger that doesn't charge is too weak, and the Mac would run empty on it.
    static let emptyOnCharger = 10

    enum Stop: Equatable { case unplugged, powerUnknown, batteryLow, hot }

    /// Why a session can't start now, or nil.
    func stopsStart(_ now: AwakeConditions) -> Stop? {
        if now.heat == .critical { return .hot }
        switch now.power.source {
        case .charger: return nil
        case .battery where !allowsBattery: return .unplugged
        case .unknown where !allowsBattery: return .powerUnknown
        case .battery, .unknown:
            // Not knowing how much is left is no reason to go on.
            guard let percent = now.power.percent else { return .powerUnknown }
            if percent <= Self.lowBattery { return .batteryLow }
            // Closed and off the charger: most likely in a bag.
            return now.heat == .serious && now.isLidClosed ? .hot : nil
        }
    }

    /// Why a running session ends now, or nil. A reading that failed, or something that may pass, has to come twice in a row.
    func ends(_ now: AwakeConditions, before: AwakeConditions?) -> Stop? {
        if isRunningEmpty(now), let before, isRunningEmpty(before) { return .batteryLow }
        guard let stop = stopsStart(now) else { return nil }
        let isSure = stop != .powerUnknown && (stop != .hot || now.heat == .critical)
        return isSure || before.flatMap(stopsStart) == stop ? stop : nil
    }

    /// No reason not to start: charging takes a moment to begin.
    private func isRunningEmpty(_ now: AwakeConditions) -> Bool {
        guard now.power.source == .charger, now.power.isCharging == false, let percent = now.power.percent else { return false }
        return percent <= Self.emptyOnCharger
    }
}

#if os(macOS)
extension AwakeConditions {
    static func current() -> AwakeConditions {
        var heat: Heat = switch ProcessInfo.processInfo.thermalState {
        case .critical: .critical
        case .serious: .serious
        default: .normal
        }
        if Try.read("heat") == "critical" { heat = .critical }
        return AwakeConditions(power: .current(), heat: heat, isLidClosed: SystemSleepSwitch.isLidClosed,
                               closedLidWantsSleep: SystemSleepSwitch().closedLidWantsSleep)
    }
}
#endif
