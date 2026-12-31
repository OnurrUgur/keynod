import AppKit
import Combine
import Foundation
import Verqod
import VerqodUI

/// Keynod's side of its updates. Verqod runs the update and shows its window;
/// this class adds what only Keynod knows: when the vault and the `keynod`
/// command are healthy, how to save, and how to open the vault when an update
/// was not finished.
@MainActor
final class KeynodUpdateController: ObservableObject {
    static let shared = KeynodUpdateController()
    static let releases = URL(string: "https://github.com/OnurrUgur/keynod/releases")!

    @Published private(set) var statusMessage: String?
    @Published private(set) var availableVersion: String?
    @Published private(set) var phase = VerqodUpdater.Phase.idle
    @Published private(set) var lastSuccessfulCheck = UserDefaults.standard.object(forKey: Prefs.Key.lastSuccessfulUpdateCheck) as? Date
    @Published private(set) var recoveryBusy = false
    @Published private(set) var recoveryCompleted = false
    private var updater: VerqodUpdater?
    private var window: VerqodUpdateWindow?
    private var observer: AnyCancellable?
    private var timer: Timer?
    private var checking = false
    /// The vault was opened although an update is unfinished.
    private var openedWithoutUpdating = false

    private var isHealthy: Bool { Store.shared.healthyProtectedContinuity && CLIServer.shared.healthyProtectedContinuity && KeyCatcher.rulesAreUsable }

    // MARK: Launch

    /// Decides how to start, before any vault, key or socket is touched. Throws
    /// when this copy is damaged or only half replaced.
    func launch() throws -> VerqodUpdater.Launch {
        // Without a sealed configuration Verqod is never asked, so it can never stop this build.
        guard !DevMode.isOn, UpdateGuard.isConfigured, let updater = try VerqodUpdater.sealed(gate: CLIServer.shared.updateAdmission) else { return .normal }
        self.updater = updater
        window = VerqodUpdateWindow(updater: updater, appName: "Keynod", texts: UpdateTexts()) { [weak self] in await self?.saveForUpdate() ?? false }
        return updater.launch()
    }

    /// Call after the store knows how it may start.
    func observe() {
        observer = updater?.$phase.sink { [weak self] phase in self?.follow(phase) }
    }
    private func follow(_ next: VerqodUpdater.Phase) {
        let wasPaused = Store.shared.updateInProgress
        phase = next
        switch next {
        case .idle, .checking, .downloading:
            // Recovery opens admission itself, after the user approved it.
            guard wasPaused, observedInstall else { return }
            observedInstall = false
            Store.shared.updateInProgress = false
            statusMessage = "The update was stopped. Keynod is ready."
            if let state = StayAwake.report(StayAwake.shared.phase) { PhoneLink.shared.publishAwake(state) }
        case .finishingWork, .verifying, .cancelling, .restarting:
            observedInstall = true
            Store.shared.updateInProgress = true
            statusMessage = "Keynod is preparing its update. New vault requests are paused."
        case .recovery:
            guard !openedWithoutUpdating else { return }
            Store.shared.updateInProgress = true
            availableVersion = nil
            statusMessage = "An update was not finished. Quit Keynod and open it again."
        }
    }
    private var observedInstall = false

    /// Tells Verqod whether this new version works. Nothing has been written yet.
    func confirmLaunch(healthy: Bool) async -> Bool {
        guard let updater else { return false }
        let ready = await updater.confirmLaunch(healthy: healthy && isHealthy)
        if ready {
            Store.shared.updateInProgress = false
            Store.shared.confirmStartup()
        }
        return ready
    }

    /// One sentence for the user when an interrupted update was cleared up.
    var repairMessage: String? { window?.repairMessage }

    // MARK: Checking

    func startAutomaticChecks() {
        guard updater != nil else { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 24 * 60 * 60, repeats: true) { _ in
            Task { @MainActor in await KeynodUpdateController.shared.checkQuietly() }
        }
        Task {
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            await checkQuietly()
        }
    }

    /// Once a day. It changes only the menu and the popover, never opens a window.
    private func checkQuietly() async {
        guard UserDefaults.standard.object(forKey: Prefs.Key.automaticUpdateChecks) as? Bool != false,
              let updater, !checking, !openedWithoutUpdating, updater.phase == .idle else { return }
        checking = true
        defer { checking = false }
        guard let result = try? await updater.check() else { return }
        let now = Date()
        lastSuccessfulCheck = now
        UserDefaults.standard.set(now, forKey: Prefs.Key.lastSuccessfulUpdateCheck)
        if case .available(let offer) = result {
            availableVersion = offer.version
            statusMessage = "Keynod \(offer.version) is available."
        } else { availableVersion = nil }
    }

    /// From a menu item or button. Everything after this follows the user's clicks.
    func check() async {
        guard let window else { return await offerDownload("This build has no automatic updates.") }
        guard !openedWithoutUpdating else { return await offerDownload(Self.vaultOpenUpdateUnfinished) }
        guard phase != .idle || (Store.shared.mayPrepareUpdate && CLIServer.shared.healthyForUpdate) else {
            return await offerDownload("Keynod can’t update itself until the vault and the keynod command work normally.")
        }
        guard await mayEndStayAwake() else { return }
        window.checkForUpdates()
    }

    /// Installing quits Keynod, and that ends a Stay Awake session. Work that counts on it shouldn't find out by itself.
    private func mayEndStayAwake() async -> Bool {
        guard phase == .idle, StayAwake.shared.session != nil, let app = NSApp.delegate as? AppDelegate else { return true }
        let end = StayAwake.shared.untilText.map { " until \($0)" } ?? ""
        return await app.presentUpdateAlert(
            title: "An update ends Stay Awake",
            text: "Keynod keeps this Mac awake\(end). Installing an update restarts Keynod, and the Mac can go to sleep after that. You can turn Stay Awake on again when the update is done.",
            primary: "Continue", secondary: "Later")
    }

    private func offerDownload(_ reason: String) async {
        guard let app = NSApp.delegate as? AppDelegate else { return }
        if await app.presentUpdateAlert(title: "Download from GitHub", text: reason + " You can download the signed release yourself.",
                                        primary: "Open Releases", secondary: "Later") { NSWorkspace.shared.open(Self.releases) }
    }

    // MARK: Installing

    /// All admitted requests have finished. Anything in doubt stops the update.
    private func saveForUpdate() async -> Bool {
        guard Store.shared.mayPrepareUpdate, CLIServer.shared.healthyForUpdate, Store.shared.saveNow(), isHealthy else { return false }
        VaultSession.shared.lock()
        return true
    }
    var canCancel: Bool { phase.canCancel }
    func cancel() { updater?.cancel() }

    func allowsTermination() -> Bool {
        !recoveryBusy && UpdateGuard.mayQuit(phase: phase, helperActive: phase == .recovery && !openedWithoutUpdating && UpdateGuard.helperIsActive)
    }
    func explainBlockedQuit() {
        statusMessage = recoveryBusy ? "Keynod is still verifying the update. Wait for the result or cancel the macOS prompt."
            : phase.canCancel ? "Keynod is preparing its update. Cancel the update first, or wait."
            : "Keynod can’t quit yet, because its update helper may still be working. Try again in a moment."
    }

    // MARK: Unfinished updates

    /// Replaces the recovery text, which stops being true once the vault is open.
    static let vaultOpenUpdateUnfinished = "Your vault is open. The last update was not finished, so updates stay off. To finish it, quit and reopen Keynod."

    var recoveryMessage: String {
        if recoveryCompleted { return "Done. Quit Keynod and open it again." }
        if !isHealthy {
            return "The last update was not finished, and this version can’t open your vault. Your secrets were not changed. Quit Keynod, download the version you had before, put it in your Applications folder and open it."
        }
        if let problem = recoveryProblem { return problem }
        if let copy = updater?.otherCopy { return "An update of another copy of Keynod was not finished. Your secrets were not changed. Open that copy once, or delete it: \(copy)" }
        return "The last update was not finished. Your secrets were not changed. You can open your vault now and finish the update later."
    }
    @Published private var recoveryProblem: String?
    var mayRecover: Bool { !recoveryBusy && !recoveryCompleted && isHealthy }

    /// An unfinished update must not keep people from their own secrets. The
    /// existing keys and the sealed vault must verify, no helper may be running,
    /// and macOS must approve. The next launch returns to recovery.
    func openVault(_ open: @MainActor () -> Void) async {
        guard mayRecover, let updater else { return }
        recoveryBusy = true
        defer { recoveryBusy = false }
        VaultSession.shared.lock()
        do {
            _ = try await VaultSession.shared.unlock(reason: "open your vault without finishing the interrupted update")
            guard isHealthy, updater.continueWithoutFinishing() else { throw UpdateError.invalidTransition }
        } catch {
            VaultSession.shared.lock()
            recoveryProblem = "The vault was not opened. Approve the macOS prompt, and make sure that no update is still running."
            return
        }
        openedWithoutUpdating = true
        CLIServer.shared.grantRecoveryAccess()
        Store.shared.updateInProgress = false
        Store.shared.confirmStartup()
        statusMessage = Self.vaultOpenUpdateUnfinished
        open()
    }

    /// After the user installed the official release again. macOS asks for
    /// approval, and the helper verifies the app and the signed release.
    func finishRecovery() async {
        guard mayRecover, let updater else { return }
        recoveryBusy = true
        defer { recoveryBusy = false }
        do {
            try await updater.finishRecovery()
            guard isHealthy else { throw UpdateError.invalidTransition }
            recoveryCompleted = true
        } catch {
            recoveryProblem = "This copy could not be verified. Download the newest Keynod, put it in your Applications folder and open it."
        }
    }
}
