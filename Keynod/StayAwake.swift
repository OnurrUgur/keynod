import Combine
import Foundation

/// Keeps the Mac awake overnight (even with the lid closed and monitors off) using
/// a narrowly scoped sudoers rule for `pmset -a disablesleep 1|0`.
///
/// An `AwakeGuard` process turns sleep off and on again. This class starts it, tells it to stop, and shows
/// what it reports: a session is over only when the guard says that sleep is back on.
@MainActor
final class StayAwake: ObservableObject {
    enum Phase: Equatable {
        case off
        case starting(until: Date)
        case on(until: Date)
        case ending(until: Date?)
        /// Sleep is still off and couldn't be turned back on. Nil when an earlier run of Keynod left it.
        case stuck(until: Date?)
    }

    @Published private(set) var phase = Phase.off
    @Published private(set) var needsSetup = false
    @Published private(set) var notice: String?
    /// Sleep is off, and Keynod isn't the one that turned it off.
    @Published private(set) var isSleepOffElsewhere = false
    @Published var asksAboutElsewhere = false

    /// The session's end while this Mac is being kept awake, also when ending it didn't work.
    var until: Date? { Self.until(phase) }
    nonisolated static func until(_ phase: Phase) -> Date? {
        switch phase {
        case .off, .starting: nil
        case .on(let until): until
        case .ending(let until), .stuck(let until): until
        }
    }
    var isStuck: Bool { if case .stuck = phase { true } else { false } }
    var untilText: String? { until.map(LinkAwake.clock) }

    static let setupCommand =
        "echo \"\(NSUserName()) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0\""
        + " | sudo EDITOR=tee visudo -f /etc/sudoers.d/keynod-pmset"

    /// Keynod 0.6.0 and older kept the end of a session here, and nothing else.
    private static let oldKey = "stayAwakeUntil"

    /// What the class needs from the Mac. Tests bring their own.
    struct World {
        var mark: AwakeMark
        var isSleepOff: () -> Bool?
        var onACPower: () -> Bool
        var startGuard: (@escaping (AwakeGuard.Event?) -> Void) throws -> AwakeGuardLink
        /// How long an end may take. The guard says so when a step fails, so one that says nothing for this long hangs.
        var patience: TimeInterval = 90
        var defaults: UserDefaults = .standard
    }

    private let world: World
    private var link: AwakeGuardLink?
    /// Tells the events of the current guard from those of an earlier one.
    private var linkNumber = 0
    /// Which answer the guard owes: that the session has begun, or whether sleep is back on.
    private var awaited: Int?
    private var questions = 0
    private var restarts = 0
    /// The user asked for normal sleep, so it doesn't matter who turned it off.
    private var restoresAnyones = false
    private var timer: Timer?
    private var activity: NSObjectProtocol?
    private var noticeToken = 0
    private var waiting: [UUID: CheckedContinuation<Bool, Never>] = [:]

    init(world: World) { self.world = world }

    // MARK: Keynod starts and quits

    /// Turns normal sleep back on if an earlier run of Keynod turned it off and didn't get to that.
    /// Sleep that is off for any other reason is left alone and only shown.
    func start() {
        if world.defaults.object(forKey: Self.oldKey) != nil {
            try? world.mark.place()
            world.defaults.removeObject(forKey: Self.oldKey)
        }
        if world.mark.exists { restore() } else { lookElsewhere() }
    }

    /// Keynod quits: end the session, and give that a few seconds. After them the guard goes on alone.
    /// False when sleep is still off by then. `isLoggingOut`: a closed Mac isn't put to sleep, which would hold up a restart.
    @discardableResult func stop(isLoggingOut: Bool = false) -> Bool {
        guard phase != .off || isOffAgain else { return true }
        if let link {
            if isLoggingOut { link.send(.skipSleep) }
            link.send(.stop)
        } else {
            restore()
            if isLoggingOut { link?.send(.skipSleep) }
        }
        guard link?.waitUntilOver(5) == true, !(world.mark.exists && world.isSleepOff() != false) else {
            NSLog("Keynod stay awake: could not turn sleep back on before quitting")
            if !isStuck { isStuckNow() }
            if link != nil { expectAnAnswer() } // For someone who doesn't quit after all.
            return false
        }
        finish()
        return true
    }

    // MARK: Sessions

    func toggle() {
        switch phase {
        case .off:
            lookElsewhere()
            if isSleepOffElsewhere { asksAboutElsewhere = true } else { turnOn() }
        case .on, .stuck: turnOff()
        case .starting, .ending: break
        }
    }

    func turnOn() {
        // The iPhone doesn't know that ending the last session didn't work.
        if isStuck { return turnOff() }
        guard phase == .off else { return }
        let morning = Calendar.current.nextDate(
            after: Date(), matching: DateComponents(hour: 9, minute: 0), matchingPolicy: .nextTime
        )
        guard world.onACPower() else {
            NSLog("Keynod stay awake: not on AC power, staying off")
            showNotice("Plug in charger")
            return
        }
        let end = morning ?? Date().addingTimeInterval(8 * 3600)
        phase = .starting(until: end)
        restarts = 0
        startGuard(until: end)
    }

    /// Also tries again when ending the session didn't work.
    func turnOff() {
        switch phase {
        case .off, .ending: return
        case .starting(let until), .on(let until):
            phase = .ending(until: until)
            if link != nil { expectAnAnswer() }
        case .stuck:
            restarts = 0
            if link != nil { expectAnAnswer() }
        }
        if let link { link.send(.stop) } else { restore() }
    }

    /// Ends the session. True once normal sleep is back on (or Keynod had nothing to end).
    func end(within seconds: TimeInterval = 30) async -> Bool {
        if phase == .off { return true }
        let id = UUID()
        return await withCheckedContinuation {
            waiting[id] = $0
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
                MainActor.assumeIsolated { self?.waiting.removeValue(forKey: id)?.resume(returning: false) }
            }
            turnOff()
        }
    }

    /// The user's explicit wish, whoever turned sleep off.
    func restoreNormalSleep() {
        guard phase == .off else { return }
        restoresAnyones = true
        restore()
    }

    /// Whether another app (or an old, unfinished session) keeps this Mac from sleeping.
    func lookElsewhere() {
        if isOffAgain { return restore() }
        isSleepOffElsewhere = phase == .off && !world.mark.exists && world.isSleepOff() == true
    }

    /// The session is over, but sleep is off with Keynod's mark: a command of the last guard came too late.
    private var isOffAgain: Bool { phase == .off && world.mark.exists && world.isSleepOff() == true }

    // MARK: The guard

    private func startGuard(until end: Date) {
        run { $0.send(.start(version: AwakeGuard.version, deadline: end, seconds: end.timeIntervalSinceNow)) }
        if link != nil { expectAnAnswer() }
    }

    private func restore() {
        // Still awake until it worked, for the iPhone too.
        if !isStuck { phase = .ending(until: until) }
        run { $0.send(.restore(anyones: restoresAnyones)) }
        if link != nil { expectAnAnswer() }
    }

    /// Without an answer, nobody knows whether sleep is off or on. Another guard finds out.
    private func expectAnAnswer() {
        questions += 1
        let number = linkNumber, question = questions
        awaited = question
        DispatchQueue.main.asyncAfter(deadline: .now() + world.patience) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.awaited == question, self.linkNumber == number else { return }
                NSLog("Keynod stay awake: the guard doesn't answer")
                self.link?.kill()
                self.linkNumber += 1
                self.guardIsGone()
            }
        }
    }

    private func run(_ begin: (AwakeGuardLink) -> Void) {
        linkNumber += 1
        let number = linkNumber
        do {
            let link = try world.startGuard { [weak self] event in
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        guard let self, self.linkNumber == number else { return }
                        self.follow(event)
                    }
                }
            }
            self.link = link
            begin(link)
        } catch {
            NSLog("%@", "Keynod stay awake: could not start the guard: \(error)")
            link = nil
            follow(nil)
        }
    }

    private func follow(_ event: AwakeGuard.Event?) {
        if event != .on { awaited = nil }
        switch event {
        case .on?:
            needsSetup = false
            guard case .starting(let until) = phase else { return } // Stop is already on its way.
            awaited = nil
            phase = .on(until: until)
            watch()
        case .notStarted(let problem)?:
            // The second guard of a session: the first one died and left sleep off.
            if world.mark.exists, world.isSleepOff() != false { return undo() }
            finish()
            lookElsewhere()
            switch problem {
            case .needsSetup: needsSetup = true
            case .takenByOther: isSleepOffElsewhere = true
            case .busy: showNotice("Still ending the last session")
            case .failed: showNotice("Couldn\u{2019}t keep the Mac awake")
            }
        case .stuck(let problem)?:
            if problem == .needsSetup { needsSetup = true }
            isStuckNow()
        case .off(let end)?:
            NSLog("%@", "Keynod stay awake: sleep is back on (\(end.rawValue))")
            needsSetup = false
            finish()
        case nil:
            guardIsGone()
        }
    }

    /// The guard ended without a last word: killed, or it couldn't start. Sleep may still be off.
    private func guardIsGone() {
        link = nil
        guard phase != .off else { return }
        NSLog("Keynod stay awake: the guard is gone")
        if case .on(let until) = phase, restarts == 0, until > Date() {
            restarts = 1
            phase = .starting(until: until)
            startGuard(until: until)
        } else {
            undo()
        }
    }

    /// Without a guard, and sleep may still be off: a new guard turns it back on, or this Mac is stuck awake.
    private func undo() {
        link = nil
        guard world.mark.exists || restoresAnyones else {
            finish()
            showNotice("Couldn\u{2019}t keep the Mac awake")
            return
        }
        restarts += 1
        guard restarts > 2 else { return restore() }
        isStuckNow()
        // A guard that is stuck tries again by itself. Without one, this does.
        linkNumber += 1
        let number = linkNumber
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.linkNumber == number, self.isStuck else { return }
                self.restarts = 2
                self.restore()
            }
        }
    }

    private func isStuckNow() {
        phase = .stuck(until: until)
        answer(false)
    }

    private func finish() {
        phase = .off
        link = nil
        linkNumber += 1
        timer?.invalidate()
        timer = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        isSleepOffElsewhere = false
        restarts = 0
        restoresAnyones = false
        answer(true)
        if world.mark.exists { lookAgain() }
    }

    /// Another guard, or its last command, was still at work when this one turned sleep back on. The next one finds out
    /// whether that is over, and removes the mark.
    private func lookAgain() {
        let number = linkNumber
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.phase == .off, self.linkNumber == number, self.world.mark.exists else { return }
                self.restore()
            }
        }
    }

    private func answer(_ isOver: Bool) {
        let all = waiting.values
        waiting = [:]
        all.forEach { $0.resume(returning: isOver) }
    }

    private func watch() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.world.onACPower() else { return }
                self.turnOff()
            }
        }
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Keynod keeps the Mac awake overnight"
            )
        }
    }

    private func showNotice(_ text: String, for seconds: TimeInterval = 4) {
        noticeToken += 1
        let token = noticeToken
        notice = text
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            if self?.noticeToken == token { self?.notice = nil }
        }
    }
}
