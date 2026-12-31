import Foundation
import IOKit.pwr_mgt

extension StayAwake {
    static let shared = StayAwake(world: World(
        mark: AwakeMarkFile(folder: Store.dataDir),
        isSleepOff: { SystemSleepSwitch().isSleepOff },
        hasLid: { SystemSleepSwitch.hasLid },
        hasSetupFile: { FileManager.default.fileExists(atPath: StayAwake.setupFile) },
        conditions: { .current() },
        holdAwake: { SystemAwakeHold(seconds: $0) },
        startGuard: { onEvent in
            guard let program = Bundle.main.executableURL else { throw CocoaError(.fileNoSuchFile) }
            return try AwakeGuardProcess(executable: program,
                                         environment: Store.dataDirOverride.map { ["KEYNOD_DATA_DIR": $0] } ?? [:],
                                         onEvent: onEvent)
        },
        askForSetup: { AwakeSetup.ask($0) },
        lockScreen: { ScreenLock.lock() },
        uptime: { AwakeGuard.uptime }
    ))
}

/// A power assertion: the Mac may turn its screen off, but doesn't fall asleep because nobody uses it.
/// Closing the lid, choosing Sleep and an empty battery still put it to sleep.
private final class SystemAwakeHold: AwakeHold {
    private var id: IOPMAssertionID?

    init?(seconds: TimeInterval) {
        var new = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithDescription(
            kIOPMAssertPreventUserIdleSystemSleep as CFString, "Keynod Stay Awake" as CFString, nil, nil, nil,
            // macOS lets go by itself too, should Keynod hang.
            seconds, kIOPMAssertionTimeoutActionRelease as CFString, &new)
        guard result == kIOReturnSuccess else {
            NSLog("Keynod stay awake: macOS refused a power assertion (\(result))")
            return nil
        }
        id = new
    }

    func release() {
        if let id { IOPMAssertionRelease(id) }
        id = nil
    }

    deinit { release() }
}
