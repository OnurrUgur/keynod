import Foundation
import IOKit.ps

extension StayAwake {
    static let shared = StayAwake(world: World(
        mark: AwakeMarkFile(folder: Store.dataDir),
        isSleepOff: { SystemSleepSwitch().isSleepOff },
        onACPower: { onACPower },
        startGuard: { onEvent in
            guard let program = Bundle.main.executableURL else { throw CocoaError(.fileNoSuchFile) }
            return try AwakeGuardProcess(executable: program,
                                         environment: Store.dataDirOverride.map { ["KEYNOD_DATA_DIR": $0] } ?? [:],
                                         onEvent: onEvent)
        }
    ))

    nonisolated static var onACPower: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return true }
        return (type as String) == kIOPSACPowerValue
    }
}
