import Combine
import Foundation

/// Keeps the Mac awake for work that runs without anyone, for a time the user picks.
///
/// Two things do that, and each session uses what it can:
/// - a power assertion stops idle sleep. It needs no rights, and macOS drops it by itself when Keynod is gone;
/// - with a closed lid only `pmset disablesleep` helps. An `AwakeGuard` process turns that on and off again
///   through a narrow sudoers rule. The first session started at the Mac asks for the password that adds it.
///   A Mac without a lid doesn't need it, and a session goes on without it when nobody adds the rule: then it
///   lasts while the lid is open.
///
/// A session is over only when the guard says that sleep is back on.
@MainActor
final class StayAwake: ObservableObject {
    struct Session: Equatable {
        var until: Date
        var lid = Lid.asking
        var allowsBattery = false

        enum Lid: Equatable {
            /// The guard hasn't answered yet.
            case asking
            /// Awake with the lid closed too, or this Mac has none.
            case covered
            /// Closing the lid still puts the Mac to sleep, for this reason.
            case mustStayOpen(AwakeGuard.Problem)
        }
    }

    enum Phase: Equatable {
        case off
        case on(Session)
        case ending(until: Date?)
        /// Sleep is still off and couldn't be turned back on. Nil when an earlier run of Keynod left it.
        case stuck(until: Date?)
    }

    enum StartProblem: Error, Equatable {
        case plan(AwakePlan.Problem)
        case power(AwakeRules.Stop)
        /// The last session isn't over.
        case notOver
        case failed
    }

    /// The sudoers rule, which only a closed lid needs.
    enum Setup: Equatable {
        /// Most likely done, but not tried since Keynod started.
        case unknown
        case checking
        /// macOS asks for an administrator's password, to add the rule.
        case asking
        /// Why it doesn't work. Nil when nobody tried yet.
        case missing(AwakeGuard.Problem?)
        case ready
    }

    @Published private(set) var phase = Phase.off
    @Published private(set) var setup = Setup.unknown
    @Published private(set) var notice: String?
    /// Sleep is off, and Keynod isn't the one that turned it off.
    @Published private(set) var isSleepOffElsewhere = false

    /// The session's end while this Mac is being kept awake, also when ending it didn't work.
    /// Nil until it is known what the session can do.
    var until: Date? { Self.until(phase) }
    nonisolated static func until(_ phase: Phase) -> Date? {
        switch phase {
        case .off: nil
        case .on(let session): session.lid == .asking ? nil : session.until
        case .ending(let until), .stuck(let until): until
        }
    }
    /// What the iPhone gets to know. `at` and the answers are added when it is sent. Nil while sleep may still be off
    /// from an earlier run of Keynod: "off" would be too early, so the last report stays until it is known.
    nonisolated static func report(_ phase: Phase) -> LinkAwake? {
        var state = LinkAwake(until: until(phase), at: .distantPast)
        switch phase {
        case .ending(until: nil): return nil
        case .off, .ending: break
        case .on(let session):
            if case .mustStayOpen = session.lid { (state.until, state.lidOpenUntil) = (nil, session.until) }
            if session.allowsBattery, state.sessionEnd(now: .distantPast) != nil { state.battery = true }
        case .stuck: state.stuck = true
        }
        return state
    }
    /// What the menu bar shows, by the shape of its icon alone.
    enum Sign: Equatable {
        case off
        case awake
        /// Sleep is being turned back on after an earlier run of Keynod, and may still be off.
        case ending
        /// Only while the lid is open.
        case lidOpen
        case stuck
    }

    nonisolated static func sign(_ phase: Phase) -> Sign {
        switch phase {
        case .off: .off
        case .ending(let until): until == nil ? .ending : .awake
        case .stuck: .stuck
        case .on(let session):
            switch session.lid {
            case .asking: .off
            case .covered: .awake
            case .mustStayOpen: .lidOpen
            }
        }
    }
    var session: Session? { if case .on(let session) = phase { session } else { nil } }
    var isStuck: Bool { if case .stuck = phase { true } else { false } }
    /// With the day when the same time comes twice before the end.
    var untilText: String? {
        until.map { $0.timeIntervalSince(world.now()) < 24 * 3600 ? AwakeText.clock($0) : AwakeText.day($0, now: world.now()) }
    }
    var needsSetup: Bool { if hasLid, case .missing = setup { true } else { false } }
    /// Why the Mac's power or heat doesn't allow a session now.
    func problem(allowsBattery: Bool) -> AwakeRules.Stop? { AwakeRules(allowsBattery: allowsBattery).stopsStart(world.conditions()) }
    /// Only then is there a choice to offer.
    var hasBattery: Bool { hasLid || world.conditions().power.percent != nil }

    nonisolated static let setupFile = "/etc/sudoers.d/keynod-pmset"
    /// For root to run. `visudo` refuses a rule that it can't read, and asks `VISUAL` before `EDITOR`.
    /// It adds a line, so the rule of another account on this Mac stays. The same line twice does no harm.
    nonisolated static func setupScript(user: String, id: UInt32) -> String {
        // In a rule, a name with a space or a backslash (a company account) would need escaping. A number doesn't.
        let isPlain = user.range(of: "^[A-Za-z_][A-Za-z0-9_.-]*\\z", options: .regularExpression) != nil
        let who = isPlain && user != "ALL" ? user : "#\(id)"
        return "echo '\(who) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0'"
            + " | VISUAL='/usr/bin/tee -a' EDITOR='/usr/bin/tee -a' /usr/sbin/visudo -f \(setupFile)"
    }

    /// Keynod 0.6.0 and older kept the end of a session here, and nothing else.
    private static let oldKey = "stayAwakeUntil"

    /// What the class needs from the Mac. Tests bring their own.
    struct World {
        var mark: AwakeMark
        var isSleepOff: () -> Bool?
        var hasLid: () -> Bool
        var hasSetupFile: () -> Bool
        var conditions: () -> AwakeConditions
        /// Stops idle sleep for at most this long. Nil when macOS says no.
        var holdAwake: (TimeInterval) -> AwakeHold?
        var startGuard: (@escaping (AwakeGuard.Event?) -> Void) throws -> AwakeGuardLink
        /// Shows macOS's password dialog and says later whether the rule was added. The result closes the dialog.
        var askForSetup: (@escaping (Bool) -> Void) -> () -> Void
        var lockScreen: () -> Void
        /// How long an end may take. The guard says so when a step fails, so one that says nothing for this long hangs.
        var patience: TimeInterval = 90
        /// How long the iPhone's command waits for a session to start. Several calls of sudo fit into it.
        var startPatience: TimeInterval = 45
        /// Between two looks at the lid and the power.
        var tick: TimeInterval = AwakeGuardCore.tick
        /// Before another guard tries what the last one couldn't finish.
        var pause: TimeInterval = 60
        var now: () -> Date = { Date() }
        /// Seconds on a clock that goes on while the Mac sleeps and that setting the time doesn't change.
        var uptime: () -> TimeInterval
        var defaults: UserDefaults = .standard
    }

    private let world: World
    private(set) lazy var hasLid = world.hasLid()
    private var rules = AwakeRules()
    private var hold: AwakeHold?
    /// The end that was picked. The session shows an earlier one while the Mac's clock is behind.
    private var deadline = Date.distantPast
    /// When the session is over on the clock that can't be set.
    private var uptimeEnd: TimeInterval = 0
    private var lastConditions: AwakeConditions?
    /// Until the lid is opened again.
    private var isLockedForLid = false
    /// A session that would end with the lid closed isn't wanted.
    private var needsClosedLid = false
    /// Someone at this Mac clicked Start, so there is someone to ask for a password.
    private var mayAskForSetup = false
    private var closeSetup: (() -> Void)?
    private var setupNumber = 0
    /// Why the session ends, to show once it is over.
    private var endNotice: String?
    /// The guard couldn't begin or go on with a session that wasn't over.
    private var isCutShort = false
    /// When someone at this Mac last started, changed or ended a session. What was asked for on an iPhone before
    /// that, and arrives later, is out of date. Saved: Keynod may be opened again in between.
    private(set) var changedHere: Date? {
        get { world.defaults.object(forKey: Self.changedKey) as? Date }
        set { world.defaults.set(newValue, forKey: Self.changedKey) }
    }
    private static let changedKey = "stayAwakeChangedHere"

    /// How the last session ended, when nobody asked for that. Until the next one starts.
    struct Ended: Equatable {
        let why: String
        let at: Date
    }
    @Published private(set) var ended: Ended?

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
    /// False when sleep is still off by then. `skipsSleep`: a closed Mac isn't put to sleep, which would hold up a restart or an update.
    @discardableResult func stop(skipsSleep: Bool = false) -> Bool {
        guard phase != .off || isOffAgain else { return true }
        changedHere = world.now()
        letGo()
        if let link {
            if skipsSleep { link.send(.skipSleep) }
            link.send(.stop)
        } else {
            guard world.mark.exists else {
                finish()
                return true
            }
            restore()
            if skipsSleep { link?.send(.skipSleep) }
        }
        guard link?.waitUntilOver(5) == true, !(world.mark.exists && world.isSleepOff() != false) else {
            NSLog("Keynod stay awake: could not turn sleep back on before quitting")
            isStuckNow()
            if link != nil { expectAnAnswer() } // For someone who doesn't quit after all.
            return false
        }
        finish()
        return true
    }

    // MARK: Sessions

    /// Someone at this Mac starts a session, or gives the running one another end.
    /// `allowsBattery`: nil leaves it as it is, and a new session may use it.
    func begin(_ plan: AwakePlan, allowsBattery: Bool? = nil) throws {
        try launch(plan, allowsBattery: allowsBattery, mayAskForSetup: true)
        changedHere = world.now()
    }

    /// `needsClosedLid`: for someone who can't see the Mac. Without a guard there is no session then.
    private func launch(_ plan: AwakePlan, allowsBattery: Bool? = nil, needsClosedLid: Bool = false,
                        mayAskForSetup: Bool = false) throws {
        let now = world.now(), end: Date
        do { end = try plan.end(from: now) } catch { throw StartProblem.plan(error as? AwakePlan.Problem ?? .over) }
        let rules = AwakeRules(allowsBattery: allowsBattery ?? session?.allowsBattery ?? true), conditions = world.conditions()
        if let stop = rules.stopsStart(conditions) { throw StartProblem.power(stop) }
        let seconds = end.timeIntervalSince(now)

        let isNew = phase == .off
        var session = session ?? Session(until: end, lid: hasLid ? .asking : .covered)
        guard isNew || self.session != nil else { throw StartProblem.notOver }
        guard let newHold = world.holdAwake(seconds) else { throw StartProblem.failed }
        hold?.release()
        hold = newHold
        deadline = end
        uptimeEnd = world.uptime() + seconds
        lastConditions = conditions
        self.rules = rules
        session.until = end
        session.allowsBattery = rules.allowsBattery
        if isNew {
            restarts = 0
            dropLink() // One that checks the setup.
        }
        if isNew || !needsClosedLid { self.needsClosedLid = needsClosedLid }
        self.mayAskForSetup = mayAskForSetup
        phase = .on(session)
        notice = nil
        ended = nil
        isSleepOffElsewhere = false
        lockIfClosed(conditions) // The next look is put off by this.
        watch()
        if let link {
            link.send(.change(deadline: end, seconds: seconds, rules: rules))
        } else if hasLid, setup != .asking { // The answer to that starts one.
            // Also for a session that runs without one: the setup may be done by now.
            startGuard()
        }
    }

    /// The iPhone's button: until the next 09:00.
    func turnOn(needsClosedLid: Bool = false) {
        // The iPhone doesn't know that ending the last session didn't work.
        if isStuck { return quit() }
        guard phase == .off else { return }
        do { try launch(.nextMorning(after: world.now()), needsClosedLid: needsClosedLid) } catch {
            NSLog("%@", "Keynod stay awake: not started: \(error)")
            switch error as? StartProblem {
            case .power(.unplugged)?, .power(.batteryLow)?: showNotice("Plug in charger")
            case .power(.powerUnknown)?: showNotice("Can\u{2019}t tell if a charger is connected")
            case .power(.hot)?: showNotice("The Mac is too hot")
            default: showNotice("Couldn\u{2019}t keep the Mac awake")
            }
        }
    }

    /// For the iPhone: starts or changes a session, and waits until it is known what it can do.
    /// Returns a `LinkAnswer` result. A session that it says has failed doesn't start later.
    func set(until end: Date, allowsBattery: Bool) async -> String {
        // The iPhone's clock may be a little ahead.
        let longest = world.now().addingTimeInterval(AwakePlan.longest)
        let end = end > longest && end < longest.addingTimeInterval(Link.clockSkew) ? longest : end
        let isNew = phase == .off, before = changedHere
        do { try launch(.until(end), allowsBattery: allowsBattery) } catch {
            NSLog("%@", "Keynod stay awake: not started for the iPhone: \(error)")
            return (error as? StartProblem ?? .failed).answer
        }
        let deadline = world.uptime() + world.startPatience
        while session?.lid == .asking, world.uptime() < deadline { try? await Task.sleep(nanoseconds: 200_000_000) }
        guard session?.lid == .asking else { return session == nil ? LinkAnswer.failed : LinkAnswer.done }
        // Without an answer from the guard, nobody knows what this Mac can do. Someone here may have made the session theirs.
        if isNew, changedHere == before { quit() }
        return LinkAnswer.failed
    }

    /// Someone at this Mac ends the session, or tries again when that didn't work.
    func turnOff() {
        changedHere = world.now()
        quit()
    }

    private func quit() {
        switch phase {
        case .off, .ending: return
        case .on:
            letGo()
            guard link != nil || world.mark.exists else { return finish() }
            // Not the end of one that never got going: nobody was told that this Mac stays awake.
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
            quit()
        }
    }

    /// For the iPhone's Sleep: ends the session. True when macOS will take the order to sleep, which it refuses
    /// while sleep is off, whoever turned it off.
    func letSleep() async -> Bool {
        guard await end() else { return false }
        lookElsewhere()
        return !isSleepOffElsewhere
    }

    /// The user's explicit wish, whoever turned sleep off.
    func restoreNormalSleep() {
        guard phase == .off else { return }
        changedHere = world.now()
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

    /// Every few seconds during a session. A guard ends it by the same rules, also when Keynod hangs.
    /// Also while sleep is stuck off, for the lid.
    func tick() {
        let conditions = world.conditions()
        defer { lastConditions = conditions }
        lockIfClosed(conditions)
        guard var session else { return watch() }
        if world.now() >= deadline || world.uptime() >= uptimeEnd {
            quit()
        } else if let stop = rules.ends(conditions, before: lastConditions) {
            endNotice = Self.notice(.init(stop))
            quit()
        } else {
            // Someone set the Mac's clock back. The session doesn't get longer, so its end is earlier on that clock,
            // and more time is added to that one. Once the clock is right again, so is the end.
            let end = min(deadline, world.now().addingTimeInterval(uptimeEnd - world.uptime()))
            if abs(session.until.timeIntervalSince(end)) > 5 {
                session.until = end
                phase = .on(session)
            }
            watch()
        }
    }

    /// Closing the lid puts a Mac to sleep, and waking it up asks for the password. In a session it stays awake
    /// instead, and whoever opens the lid would find everything open. Once each time the lid is closed.
    private func lockIfClosed(_ conditions: AwakeConditions) {
        guard conditions.closedLidWantsSleep else { return isLockedForLid = false }
        guard !isLockedForLid, session?.lid == .covered || isStuck else { return }
        isLockedForLid = true
        world.lockScreen()
    }

    /// With the lid open, someone sat down at this Mac. They may close it again before the next look at the lid.
    /// With the lid closed, they work from afar, and locking the screen again would lock them out.
    func screenWasUnlocked() {
        if !world.conditions().closedLidWantsSleep { isLockedForLid = false }
    }

    // MARK: Setup

    /// A quick look without `sudo`, which writes every refusal to the system's log.
    func lookAtSetup() {
        guard hasLid else { return }
        switch (setup, world.hasSetupFile()) {
        case (.unknown, false): setup = .missing(nil)
        case (.missing, true): checkSetup() // Someone did it a moment ago.
        default: break
        }
    }

    /// Tries the rule. During a session that needs an open lid, a rule that is there now covers the lid too.
    func checkSetup() {
        guard link == nil, hasLid else { return }
        if session != nil {
            setup = .checking
            startGuard()
        } else if phase == .off {
            setup = .checking
            run { $0.send(.check) }
        }
    }

    /// Lets macOS ask for the password that adds the rule. A session that runs goes on meanwhile.
    func setUp() {
        guard hasLid, setup != .asking, link == nil, phase == .off || session != nil else { return }
        setup = .asking
        setupNumber += 1
        let number = setupNumber
        closeSetup = world.askForSetup { [weak self] isDone in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.setupNumber == number else { return }
                    self.closeSetup = nil
                    self.mayAskForSetup = false // Once for each Start, whatever came of it.
                    // Trying it is the proof, and covers the lid for a session that runs.
                    if isDone { self.checkSetup() } else { self.goOnWithoutGuard(.needsSetup) }
                }
            }
        }
    }

    private func stopSetup() {
        guard setup == .asking else { return }
        setup = .missing(.needsSetup)
        setupNumber += 1
        closeSetup?()
        closeSetup = nil
    }

    // MARK: The guard

    private func startGuard() {
        run { $0.send(.start(version: AwakeGuard.version, deadline: deadline, seconds: timeLeft, rules: rules)) }
    }

    /// By both clocks.
    private var timeLeft: TimeInterval { min(deadline.timeIntervalSince(world.now()), uptimeEnd - world.uptime()) }

    private func restore() {
        // Still awake until it worked, for the iPhone too.
        if !isStuck { phase = .ending(until: until) }
        run { $0.send(.restore(anyones: restoresAnyones)) }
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
            expectAnAnswer()
        } catch {
            NSLog("%@", "Keynod stay awake: could not start the guard: \(error)")
            link = nil
            follow(nil)
        }
    }

    private func follow(_ event: AwakeGuard.Event?) {
        if event != .on { awaited = nil }
        switch event {
        case .ready?:
            dropLink()
            setup = .ready
        case .on?:
            setup = .ready
            guard var session else { return } // Stop is already on its way.
            awaited = nil
            session.lid = .covered
            phase = .on(session)
            lockIfClosed(world.conditions())
        case .notStarted(let problem)?:
            // The second guard of a session: the first one died and left sleep off.
            if world.mark.exists, world.isSleepOff() != false { return undo() }
            goOnWithoutGuard(problem)
        case .stuck(let problem)?:
            if problem == .needsSetup { setup = .missing(problem) }
            if session != nil, timeLeft > 1 { isCutShort = true }
            isStuckNow()
        case .off(let end)?:
            NSLog("%@", "Keynod stay awake: sleep is back on (\(end.rawValue))")
            if needsSetup || setup == .checking { setup = .unknown }
            if end == .deadline, session != nil, timeLeft > 1 {
                // It got another end while the guard was already ending it.
                dropLink()
                return startGuard()
            }
            endNotice = endNotice ?? Self.notice(end) ?? (isCutShort ? Self.problemNotice : nil)
            finish()
        case nil:
            guardIsGone()
        }
    }

    /// The guard changed nothing, so the assertion alone keeps the Mac awake while the lid is open.
    private func goOnWithoutGuard(_ problem: AwakeGuard.Problem) {
        dropLink()
        if problem == .needsSetup, mayAskForSetup, session?.lid == .asking { return setUp() }
        if problem == .needsSetup || session == nil && setup == .checking {
            setup = .missing(problem)
        } else if setup == .checking {
            setup = .unknown // The session says what is in the way, and that isn't the setup.
        }
        guard var session else { return finish() }
        guard !needsClosedLid else {
            finish()
            return showNotice(problem == .needsSetup ? "Setup needed" : "Couldn\u{2019}t keep the Mac awake")
        }
        session.lid = .mustStayOpen(problem)
        phase = .on(session)
    }

    /// The guard ended without a last word: killed, or it couldn't start. Sleep may still be off.
    private func guardIsGone() {
        dropLink()
        guard phase != .off else {
            if setup == .checking { setup = .missing(.failed) }
            return
        }
        NSLog("Keynod stay awake: the guard is gone")
        if let session, session.lid == .covered, restarts == 0, timeLeft > 0 {
            restarts = 1
            startGuard()
        } else {
            undo()
        }
    }

    /// Without a guard, and sleep may still be off: a new guard turns it back on, or this Mac is stuck awake.
    private func undo() {
        dropLink()
        guard world.mark.exists || restoresAnyones else { return goOnWithoutGuard(.failed) }
        if session != nil { endNotice = Self.problemNotice }
        letGo()
        restarts += 1
        guard restarts > 2 else { return restore() }
        isStuckNow()
        // A guard that is stuck tries again by itself. Without one, this does.
        let number = linkNumber
        DispatchQueue.main.asyncAfter(deadline: .now() + world.pause) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.linkNumber == number, self.isStuck else { return }
                self.restarts = 2
                self.restore()
            }
        }
    }

    private func isStuckNow() {
        // A guard says it again every few seconds, which must not put off the next look at the lid.
        if !isStuck { letGo() }
        phase = .stuck(until: until)
        if timer == nil { watch() }
        notice = nil
        answer(false)
    }

    private func dropLink() {
        link = nil
        linkNumber += 1
    }

    /// Everything of a session that isn't the guard's.
    private func letGo() {
        stopSetup()
        hold?.release()
        hold = nil
        timer?.invalidate()
        timer = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
    }

    private func finish() {
        letGo()
        dropLink()
        phase = .off
        restarts = 0
        restoresAnyones = false
        needsClosedLid = false
        isLockedForLid = false
        if let endNotice {
            // Whoever left the Mac to work alone comes back hours later.
            ended = Ended(why: endNotice, at: world.now())
            showNotice(endNotice, for: nil)
        }
        endNotice = nil
        isCutShort = false
        lookElsewhere()
        guard phase == .off else { return } // Sleep is off again already.
        answer(true)
        if world.mark.exists { lookAgain() }
    }

    /// Another guard, or its last command, was still at work when this one turned sleep back on. The next one finds out
    /// whether that is over, and removes the mark.
    private func lookAgain() {
        let number = linkNumber
        DispatchQueue.main.asyncAfter(deadline: .now() + world.pause) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.phase == .off, self.linkNumber == number, self.world.mark.exists else { return }
                let isOver = self.world.isSleepOff() == false
                self.restore()
                // A closed Mac was put to sleep after the session. If it is awake now, someone may be using it.
                if isOver { self.link?.send(.skipSleep) }
            }
        }
    }

    private func answer(_ isOver: Bool) {
        let all = waiting.values
        waiting = [:]
        all.forEach { $0.resume(returning: isOver) }
    }

    private func watch() {
        guard session != nil || isStuck else { return }
        let left = isStuck ? world.tick : timeLeft
        timer?.invalidate()
        let timer = Timer(timeInterval: max(0.05, min(world.tick, left)), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common) // Also while a menu is open.
        self.timer = timer
        if activity == nil {
            activity = ProcessInfo.processInfo.beginActivity(
                options: .userInitiatedAllowingIdleSystemSleep, reason: "Keynod keeps the Mac awake"
            )
        }
    }

    private static let problemNotice = "Ended by a problem"
    /// For an end that the user didn't ask for and wouldn't expect.
    private static func notice(_ end: AwakeGuard.End) -> String? {
        switch end {
        case .unplugged: "Ended: unplugged"
        case .powerUnknown: "Ended: can\u{2019}t read the Mac\u{2019}s power"
        case .batteryLow: "Ended: battery low"
        case .hot: "Ended: the Mac got too hot"
        case .turnedOnElsewhere: "Ended: sleep was turned on outside Keynod"
        case .signal: problemNotice // Someone ended the guard alone.
        case .deadline, .stopped, .appGone, .restored: nil
        }
    }

    /// The panel is open and says it, with the time.
    func sawTheEnd() {
        if let ended, notice == ended.why { notice = nil }
    }

    /// `seconds`: nil for one that stays until it was seen.
    private func showNotice(_ text: String, for seconds: TimeInterval? = 4) {
        noticeToken += 1
        let token = noticeToken
        notice = text
        guard let seconds else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            if self?.noticeToken == token { self?.notice = nil }
        }
    }
}

extension StayAwake {
    func pretend(_ phase: Phase, _ setup: Setup, _ ended: Ended?, _ elsewhere: Bool) {
        (self.phase, self.setup, self.ended, isSleepOffElsewhere) = (phase, setup, ended, elsewhere)
    }
}

extension StayAwake.StartProblem {
    /// For the iPhone, as a `LinkAnswer` result.
    var answer: String {
        switch self {
        case .plan(.tooLong): LinkAnswer.badTime
        case .plan: LinkAnswer.late
        case .power(.unplugged): LinkAnswer.unplugged
        case .power(.powerUnknown): LinkAnswer.powerUnknown
        case .power(.batteryLow): LinkAnswer.batteryLow
        case .power(.hot): LinkAnswer.hot
        case .notOver: LinkAnswer.notOver
        case .failed: LinkAnswer.failed
        }
    }
}

/// Stops idle sleep until it is released, or gone with the process that holds it.
protocol AwakeHold: AnyObject {
    func release()
}
