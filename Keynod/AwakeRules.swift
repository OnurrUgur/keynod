import Foundation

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
