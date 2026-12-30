import Foundation
#if canImport(IOKit)
import IOKit.ps
#endif

/// Where the Mac's power comes from.
struct PowerReading: Equatable {
    enum Source: Equatable {
        /// Also a desktop Mac, which has nothing else.
        case charger
        /// The Mac's own battery, or a UPS when the mains are out.
        case battery
        /// macOS wouldn't say. That is not a charger.
        case unknown
    }

    var source: Source
    /// 0 to 100, when there is a battery to ask.
    var percent: Int?
    /// Of the Mac's own battery. False on a charger that gives less than the Mac uses, but also on a full battery.
    var isCharging: Bool?

    /// From what macOS says of each source. The keys and values are those of `IOPSKeys.h`, written out so that
    /// tests can use them everywhere.
    ///
    /// Not from `IOPSGetProvidingPowerSourceType`, which also answers "AC Power" when it couldn't find out.
    static func read(_ sources: [[String: Any]], hasLid: Bool) -> PowerReading {
        let isUPS = { (about: [String: Any]) in about["Type"] as? String == "UPS" }
        let state = { (about: [String: Any]) in about["Power Source State"] as? String }
        let percent = { (about: [String: Any]) -> Int? in
            guard about["Is Present"] as? Bool != false, let now = about["Current Capacity"] as? Int,
                  let full = about["Max Capacity"] as? Int, full > 0, (0...full).contains(now) else { return nil }
            return now * 100 / full
        }
        let own = sources.first { $0["Type"] as? String == "InternalBattery" }
        // Never a UPS's charge for a battery that can't be read.
        let left = if let own { percent(own) } else { hasLid ? nil : sources.compactMap(percent).min() }

        if sources.contains(where: { isUPS($0) && state($0) == "Battery Power" }) { return PowerReading(source: .battery, percent: left) }
        guard let own else {
            // A Mac with a lid has a battery, so macOS isn't saying all it knows.
            return PowerReading(source: hasLid ? .unknown : .charger, percent: left)
        }
        let source: Source = switch state(own) {
        case "AC Power"?: .charger
        case "Battery Power"?: .battery
        default: .unknown
        }
        return PowerReading(source: source, percent: left, isCharging: own["Is Charging"] as? Bool)
    }
}

#if os(macOS)
extension PowerReading {
    static func current() -> PowerReading {
        if let power = Try.power { return power }
        let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue()
        let list = info.flatMap { IOPSCopyPowerSourcesList($0)?.takeRetainedValue() as? [CFTypeRef] } ?? []
        return read(list.compactMap { IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] },
                    hasLid: SystemSleepSwitch.hasLid)
    }
}
#endif
