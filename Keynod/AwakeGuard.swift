import Foundation

/// The process that turns sleep off for one Stay Awake session, and back on again.
///
/// It is Keynod's own program, started as `Keynod --awake-guard`, and lives only as long as the session.
/// Keynod can't do this itself: `pmset disablesleep` stays on when the app that set it crashes, even across
/// a restart. The guard hears that Keynod is gone, for whatever reason, because its standard input closes.
/// It knows nothing of the vault, the keychain or the socket, and does nothing until it is told to.
///
/// Another process of the user could start it too, and would get what the sudoers rule already gives it.
enum AwakeGuard {
    static let argument = "--awake-guard"

    /// Both ends are the same program, except while a copy of Keynod is replaced under a running one.
    static let version = 3

    /// Keynod to the guard, one JSON line each.
    enum Message: Codable, Equatable {
        /// `seconds` is the same time from now as `deadline`, for a clock that nobody can set.
        case start(version: Int, deadline: Date, seconds: TimeInterval, rules: AwakeRules)
        /// Another end, or other rules, for the session that runs.
        case change(deadline: Date, seconds: TimeInterval, rules: AwakeRules)
        /// Turn normal sleep back on because Keynod's mark was left behind; `anyones`: the user asked for it,
        /// whoever turned sleep off. Any version may ask: refusing would never be the safe answer.
        case restore(anyones: Bool)
        /// Only try whether the sudoers rule is there. Changes nothing.
        case check
        case stop
        /// The user is logging out or restarts the Mac: don't put a closed one to sleep after the session.
        case skipSleep
    }

    /// The guard to Keynod.
    enum Event: Codable, Equatable {
        case on
        /// The answer to `check`: the rule is there.
        case ready
        case notStarted(Problem)
        /// Sleep is still off and the guard keeps trying.
        case stuck(Problem)
        /// Sleep is back on: the system said so.
        case off(End)
    }

    enum Problem: String, Codable {
        /// The sudoers rule is missing.
        case needsSetup
        /// Something else turned sleep off before.
        case takenByOther
        /// The guard of the last session isn't done yet.
        case busy
        case failed
    }

    enum End: String, Codable {
        case deadline, stopped, appGone, signal, restored
        /// Someone turned normal sleep back on during the session.
        case turnedOnElsewhere
        case unplugged, powerUnknown, batteryLow, hot

        init(_ stop: AwakeRules.Stop) {
            switch stop {
            case .unplugged: self = .unplugged
            case .powerUnknown: self = .powerUnknown
            case .batteryLow: self = .batteryLow
            case .hot: self = .hot
            }
        }
    }
}

/// What the guard needs from the world. Tests bring their own.
struct AwakeGuardWorld {
    let sleep: SleepSwitch
    let mark: AwakeMark
    let conditions: () -> AwakeConditions
    /// Waits up to this long for the guard of an earlier session to finish.
    let takeLock: (TimeInterval) -> Bool
    let dropLock: () -> Void
    let now: () -> Date
    /// Seconds on a clock that goes on while the Mac sleeps and that setting the time doesn't change.
    let uptime: () -> TimeInterval
    let pause: (TimeInterval) -> Void
    let report: (AwakeGuard.Event) -> Void
}

/// The guard's rules. Everything happens in order on one queue; a step may take some seconds.
final class AwakeGuardCore {
    /// How long the system may take to use a new value.
    static let settling: TimeInterval = 5
    static let lockWait: TimeInterval = 10
    static let tick: TimeInterval = 10
    /// How long the guard goes on trying after Keynod is gone. The mark stays for Keynod's next start.
    static let patience: TimeInterval = 120
    /// How long sleep that is back on isn't reported yet, because another guard, or its last command, may still turn it off.
    static let doubt: TimeInterval = 60
    /// Time for Keynod to tell the iPhone before the Mac sleeps.
    static let sleepDelay: TimeInterval = 3

    private enum Phase: Equatable {
        case idle
        case on(deadline: Date, end: TimeInterval, rules: AwakeRules)
        case restoring(AwakeGuard.End, next: TimeInterval)
        /// Sleep is on again and Keynod knows. The lid is closed, so the Mac is put to sleep in a moment.
        case leaving(AwakeGuard.End, tries: Int, next: TimeInterval)
        case done
    }

    private let world: AwakeGuardWorld
    private var phase = Phase.idle
    private var attempts = 0
    private var appGoneAt: TimeInterval?
    private var lastConditions: AwakeConditions?
    /// Another guard may still be at work, with a command that turns sleep off after this one has looked.
    private var isAlone = true
    /// Until when that keeps this one from saying that sleep is back on.
    private var doubtEnd: TimeInterval = 0
    /// A command to turn sleep off was still running at the last try. What it did shows only a moment after it ends.
    private var hadLateCommand = false
    private var skipsSleep = false
    /// The mark is still there after this session, so it isn't the sign of a new one.
    private var leftMark = false

    init(world: AwakeGuardWorld) { self.world = world }

    var isDone: Bool { phase == .done }
    var isIdle: Bool { phase == .idle }

    /// Seconds until `tick` has something to do.
    var untilNextTick: TimeInterval {
        switch phase {
        case .idle, .done: Self.tick
        case .on(let deadline, let end, _):
            max(0, min(Self.tick, deadline.timeIntervalSince(world.now()), end - world.uptime()))
        case .restoring(_, let next), .leaving(_, _, let next): max(0, min(Self.tick, next - world.uptime()))
        }
    }

    func handle(_ message: AwakeGuard.Message) {
        switch message {
        case .start(let version, let deadline, let seconds, let rules):
            guard phase == .idle else { return }
            guard version == AwakeGuard.version else { return giveUp(.failed) }
            start(deadline: deadline, seconds: seconds, rules: rules)
        case .change(let deadline, let seconds, let rules):
            guard case .on = phase else { return }
            phase = on(deadline: deadline, seconds: seconds, rules: rules)
        case .restore(let anyones):
            guard phase == .idle else { return }
            // Turning normal sleep on twice does no harm, so a guard that hangs can't be in the way.
            isAlone = world.takeLock(Self.lockWait)
            doubtEnd = world.uptime() + Self.doubt
            guard anyones || world.mark.exists else { return finish(.restored) }
            restore(.restored, isOurs: world.mark.exists)
        case .check:
            guard phase == .idle else { return }
            // A session that starts now waits until this is over: a late command would end it.
            guard world.takeLock(Self.lockWait) else { return giveUp(.busy) }
            // Turning sleep on while it is on changes nothing. While it is off, that would.
            guard !world.mark.exists, world.sleep.isSleepOff == false else { return giveUp(.takenByOther) }
            switch world.sleep.setSleepOff(false) {
            case .done:
                phase = .done
                world.report(.ready)
            case .refused: giveUp(.needsSetup)
            case .failed: giveUp(.failed)
            }
        case .stop:
            switch phase {
            case .idle: phase = .done
            case .on: restore(.stopped)
            case .restoring(let end, _):
                attempts = 0 // Someone waits for what comes of this one.
                restore(end)
            // Keynod sees that the time is up at the same moment, and says so.
            case .leaving, .done: break
            }
        case .skipSleep:
            skipsSleep = true
            if case .leaving = phase { phase = .done }
        }
    }

    /// Keynod quit, crashed or was killed.
    func appIsGone() {
        if appGoneAt == nil { appGoneAt = world.uptime() }
        switch phase {
        case .idle: phase = .done
        case .on: restore(.appGone)
        case .restoring(let end, _): restore(end)
        case .leaving: tick()
        case .done: break
        }
    }

    /// Asked to end by the system (logging out) or by someone (`killall`): one try, then go.
    func terminate() {
        switch phase {
        case .idle, .leaving, .done: break
        case .on: restore(.signal)
        case .restoring(let end, _): restore(end)
        }
        phase = .done
    }

    func tick() {
        switch phase {
        case .idle, .done: break
        case .on(let deadline, let end, let rules):
            if world.now() >= deadline || world.uptime() >= end { return restore(.deadline) }
            let conditions = world.conditions()
            defer { lastConditions = conditions }
            if let stop = rules.ends(conditions, before: lastConditions) { return restore(.init(stop)) }
            guard world.sleep.isSleepOff == false else { return }
            world.pause(1)
            // Someone wants normal sleep back. Don't fight over it.
            guard world.sleep.isSleepOff == false else { return }
            world.mark.remove()
            finish(.turnedOnElsewhere)
        case .restoring(let end, let next):
            if world.uptime() >= next { restore(end) }
        case .leaving(let end, let tries, let next):
            guard world.uptime() >= next else { return }
            // A new session may have begun meanwhile: its mark is there first. Or the lid was opened.
            guard leftMark || !world.mark.exists, world.sleep.isSleepOff != true, wantsSleep(after: end),
                  !world.sleep.sleepNow(), tries > 1 else { return phase = .done }
            phase = .leaving(end, tries: tries - 1, next: world.uptime() + 1)
        }
    }

    private func on(deadline: Date, seconds: TimeInterval, rules: AwakeRules) -> Phase {
        .on(deadline: deadline, end: world.uptime() + min(seconds, AwakePlan.longest), rules: rules)
    }

    private func start(deadline: Date, seconds: TimeInterval, rules: AwakeRules) {
        let conditions = world.conditions()
        // Not knowing is no reason to turn sleep off. For a session that goes on with a new guard, it has to come twice.
        let stop = world.mark.exists ? rules.ends(conditions, before: nil) : rules.stopsStart(conditions)
        guard deadline > world.now(), seconds > 0, stop == nil else { return giveUp(.failed) }
        lastConditions = conditions
        let session = on(deadline: deadline, seconds: seconds, rules: rules) // Now: the steps below take some seconds.
        guard world.takeLock(Self.lockWait) else { return giveUp(.busy) }
        // With a mark, sleep is off because of a session that ended badly, and it is ours to turn back on.
        if !world.mark.exists {
            switch world.sleep.isSleepOff {
            case true?: return giveUp(.takenByOther)
            case nil: return giveUp(.failed)
            case false?: break
            }
        }
        do { try world.mark.place() } catch {
            NSLog("%@", "Keynod stay awake: could not save that sleep will be off: \(error)")
            if world.sleep.isSleepOff == false { world.mark.remove() }
            return giveUp(.failed)
        }
        // The way back first. Sleep is on, so this changes nothing, and shows that it can be turned on again.
        var result = world.sleep.setSleepOff(false)
        if result == .done { result = world.sleep.setSleepOff(true) }
        if result == .done, settles(on: true) {
            phase = session
            world.report(.on)
            return
        }
        let problem = result == .refused ? AwakeGuard.Problem.needsSetup : .failed
        var undone = result
        if result != .refused {
            undone = world.sleep.setSleepOff(false)
            if undone == .refused { undone = .failed } // The one before it wasn't, and may still do something.
        }
        if isBackOn(after: undone) {
            world.mark.remove()
            giveUp(problem)
        } else {
            phase = .restoring(.restored, next: world.uptime() + 5)
            world.report(.stuck(problem))
        }
    }

    private func giveUp(_ problem: AwakeGuard.Problem) {
        phase = .done
        world.report(.notStarted(problem))
    }

    /// One try at turning normal sleep back on. The mark goes only when it certainly is.
    private func restore(_ end: AwakeGuard.End, isOurs: Bool = true) {
        if !isAlone { isAlone = world.takeLock(0) }
        let result = world.sleep.setSleepOff(false)
        if isBackOn(after: result) {
            if isAlone {
                world.mark.remove()
            } else if world.uptime() < doubtEnd {
                phase = .restoring(end, next: world.uptime() + 5)
                return
            }
            // With the mark, Keynod goes on looking.
            return finish(end)
        }
        // Another app's setting, and no rule to change it with: that won't get better by trying.
        if !isOurs, result == .refused { return giveUp(.needsSetup) }
        if let appGoneAt, world.uptime() - appGoneAt >= Self.patience {
            NSLog("Keynod stay awake: sleep is still off; Keynod tries again when it starts")
            phase = .done
            return
        }
        attempts += 1
        phase = .restoring(end, next: world.uptime() + (attempts <= 12 ? 5 : 60))
        if attempts == 1 || result == .refused { world.report(.stuck(result == .refused ? .needsSetup : .failed)) }
    }

    /// Never the command's word alone: the value has to read "on", with no late command left to change it.
    private func isBackOn(after result: SleepSwitchResult) -> Bool {
        guard !world.sleep.hasUnfinishedCommand else {
            hadLateCommand = true
            return false
        }
        if result == .done, !settles(on: false) { return false }
        // What the command before it did may still be on its way, and nothing would undo it.
        // A refused one changed nothing. Sleep can be on all the same, for example when nothing ever turned it off.
        if result == .failed || hadLateCommand, settles(on: true) { return false }
        guard world.sleep.isSleepOff == false else { return false }
        hadLateCommand = false
        return true
    }

    private func settles(on off: Bool) -> Bool {
        // Looks, not seconds: someone may close the lid in this moment, and the Mac sleeps through them.
        for _ in 0..<Int(Self.settling * 10) {
            if world.sleep.isSleepOff == off { return true }
            world.pause(0.1)
        }
        return world.sleep.isSleepOff == off
    }

    private func finish(_ end: AwakeGuard.End) {
        // macOS doesn't look at the lid again when sleep is allowed again: a closed Mac would stay awake.
        // Not when the user is logging out or runs `pmset` themselves.
        // Keynod may have seen the heat first: then this guard only heard "stop".
        let why = world.conditions().heat == .critical ? .hot : end
        let sleeps = !skipsSleep && end != .signal && end != .turnedOnElsewhere && wantsSleep(after: why)
        leftMark = world.mark.exists
        phase = sleeps ? .leaving(why, tries: 3, next: world.uptime() + Self.sleepDelay) : .done
        // The next session doesn't have to wait for that, and stops it.
        world.dropLock()
        world.report(.off(end))
    }

    /// Too hot, a closed Mac sleeps even when it drives a display. macOS may have asked while sleep was off, and doesn't ask again.
    private func wantsSleep(after end: AwakeGuard.End) -> Bool {
        world.sleep.closedLidWantsSleep || (end == .hot && world.conditions().isLidClosed)
    }
}

#if os(macOS)
extension AwakeGuard {
    /// Seconds since the Mac started, sleep included. Setting the time doesn't change it.
    static var uptime: TimeInterval { TimeInterval(clock_gettime_nsec_np(CLOCK_MONOTONIC)) / 1_000_000_000 }

    /// Runs the guard and never returns. `folder` is Keynod's data folder.
    static func run(folder: URL) -> Never {
        // Keynod may be gone when the guard reports: that must not end it before sleep is back on.
        signal(SIGPIPE, SIG_IGN)
        // launchd ends what is left of an app's process group when the app dies.
        setpgid(0, 0)

        let queue = DispatchQueue(label: "dev.keynod.awake-guard")
        let lock = AwakeLock(folder: folder)
        let core = AwakeGuardCore(world: AwakeGuardWorld(
            sleep: SystemSleepSwitch(lock: lock), mark: AwakeMarkFile(folder: folder), conditions: { .current() },
            takeLock: { lock.take(for: $0) }, dropLock: { lock.drop() },
            now: { Date() },
            uptime: { uptime },
            pause: { Thread.sleep(forTimeInterval: $0) },
            report: { event in
                guard var line = try? JSONEncoder().encode(event) else { return }
                line.append(0x0A)
                _ = line.withUnsafeBytes { write(STDOUT_FILENO, $0.baseAddress!, $0.count) }
            }))

        let parent = getppid()
        let started = Date()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        /// After every step: leave, or say when to look again.
        func settle() {
            if core.isDone { exit(0) }
            timer.schedule(deadline: .now() + max(0.05, core.untilNextTick), leeway: .milliseconds(100))
        }
        timer.setEventHandler {
            // Keynod's end of the pipe could be open in another process; its pid can't.
            if getppid() != parent { core.appIsGone() } else { core.tick() }
            if core.isIdle, Date().timeIntervalSince(started) > 60 { exit(0) }
            settle()
        }

        var signals: [DispatchSourceSignal] = []
        for number in [SIGTERM, SIGINT, SIGHUP] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            source.setEventHandler {
                core.terminate()
                exit(0)
            }
            source.resume()
            signals.append(source)
        }

        var lines = AwakeGuardLines()
        let input = DispatchSource.makeReadSource(fileDescriptor: STDIN_FILENO, queue: queue)
        input.setEventHandler {
            var buffer = [UInt8](repeating: 0, count: 4096)
            let count = read(STDIN_FILENO, &buffer, buffer.count)
            if count < 0, errno == EINTR || errno == EAGAIN { return }
            if count <= 0 {
                input.cancel()
                core.appIsGone()
            } else {
                for line in lines.add(buffer.prefix(count)) {
                    // Not from this version of Keynod: treat it like one that is gone.
                    if let message = try? JSONDecoder().decode(Message.self, from: line) { core.handle(message) } else { core.appIsGone() }
                }
            }
            settle()
        }
        queue.async { Try.hang(); settle() }
        timer.resume()
        input.resume()
        withExtendedLifetime(signals) { dispatchMain() }
    }
}

/// One guard at a time may change the sleep setting.
final class AwakeLock {
    private let path: String
    private var file: Int32?

    init(folder: URL) { path = folder.appendingPathComponent("stay-awake.lock").path }

    /// For a command to keep open: a lock like this one lasts until the last process that has it open is gone.
    var handle: FileHandle? { file.map { FileHandle(fileDescriptor: $0, closeOnDealloc: false) } }

    func take(for seconds: TimeInterval) -> Bool {
        guard file == nil else { return true }
        let fd = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        let end = Date().addingTimeInterval(seconds)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            guard Date() < end else {
                close(fd)
                return false
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        file = fd
        return true
    }

    func drop() {
        if let file { close(file) }
        file = nil
    }
}
#endif

/// Cuts a stream into lines.
struct AwakeGuardLines {
    private var rest = Data()

    mutating func add(_ bytes: some Sequence<UInt8>) -> [Data] {
        rest.append(contentsOf: bytes)
        var lines: [Data] = []
        while let end = rest.firstIndex(of: 0x0A) {
            lines.append(Data(rest[rest.startIndex..<end]))
            rest = Data(rest[rest.index(after: end)...])
        }
        return lines.filter { !$0.isEmpty }
    }
}
