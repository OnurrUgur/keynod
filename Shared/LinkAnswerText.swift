import Foundation

extension LinkAnswer {
    /// What to tell someone whose command came to nothing. Nil when it worked.
    func problem(with action: String) -> String? {
        switch result {
        case Self.done: nil
        case Self.unplugged: "The Mac isn\u{2019}t on a charger. Allow the battery, or plug it in."
        case Self.powerUnknown: "The Mac can\u{2019}t tell if it is on a charger or how full its battery is."
        case Self.batteryLow: "The Mac\u{2019}s battery is at \(AwakePlan.lowBattery)% or less, and it isn\u{2019}t on a charger."
        case Self.hot: "The Mac is too hot right now."
        case Self.badTime: "The Mac\u{2019}s clock and this iPhone\u{2019}s differ too much. Set both to the right time, then try again."
        case Self.late: "The Mac got this too late and did nothing. Try again, and if that doesn\u{2019}t help, check that both clocks are right."
        case Self.overtaken: "Someone changed this at the Mac after you did, so it did nothing."
        case Self.notOver: "The last session is still ending. Try again in a moment."
        default:
            switch action {
            case "sleep": "The Mac can\u{2019}t sleep, because sleep is still turned off on it."
            case "lock": "The Mac couldn\u{2019}t lock its screen. It turned the display off instead, which locks it only as you have set it there."
            case "awake-off": "The Mac couldn\u{2019}t turn normal sleep back on yet. It keeps trying."
            default: "The Mac couldn\u{2019}t do that."
            }
        }
    }
}
