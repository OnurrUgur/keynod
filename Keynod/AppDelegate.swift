import AppKit
import Combine
import Carbon.HIToolbox
import LocalAuthentication
import ServiceManagement
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    private var statusBar: StatusBarController!
    private var hotKey: HotKey?
    private var mainWindow: NSWindow?
    private var recoveryWindow:NSWindow?
    private var waitingForCandidate=false
    private var unsafeStartup=false
    private var isLoggingOut=false
    private var awakeObserver: AnyCancellable?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A development build must never share the real Keynod's keychain items or data folder.
        if let problem = DevMode.problem(bundleID: AppIdentity.bundleID) {
            let alert = NSAlert()
            alert.messageText = "This Keynod development build can't start"
            alert.informativeText = problem
            alert.runModal()
            exit(1)
        }
        // Decide how to start BEFORE touching any vault, binding a socket,
        // creating a key, or starting background services.
        let updates=KeynodUpdateController.shared
        let startedByHelper=UpdateGuard.isConfigured && CommandLine.arguments.contains("--verqod-ready-socket")
        // Before anything is claimed: the app is being replaced right now.
        if !startedByHelper && UpdateGuard.helperIsActive {exit(0)}
        var isOnlyCopy=Self.claimSingleInstance()
        // Someone may have opened Keynod during the update; that copy is just
        // quitting and must not make a good new version look broken.
        for _ in 0..<30 where startedByHelper && !isOnlyCopy {
            RunLoop.current.run(until:Date(timeIntervalSinceNow:0.1)) // lets the list of running apps catch up
            isOnlyCopy=Self.claimSingleInstance()
        }
        guard isOnlyCopy || startedByHelper else {
            NSLog("%@", "Keynod: another copy is already running; quitting")
            exit(0)
        }
        let mode:UpdateGuard.StartupMode
        do {
            switch try updates.launch() {
            case .normal:mode = .normal
            case .confirming:mode = .candidate
            case .recovery:mode = .recovery
            case .mustQuit:exit(0)
            }
        }catch{
            refuseUnsafeStartup()
            return
        }
        guard isOnlyCopy || mode == .candidate else {exit(0)}
        waitingForCandidate=mode == .candidate
        Store.configureStartupMode(mode)
        if mode.requiresSealedAdmission {Store.shared.updateInProgress=true}
        updates.observe()

        if mode == .recovery {
            // Restricted startup exposes only recovery. No vault views/export,
            // self tests, phone sync, pasteboard watcher or fresh key creation.
            CLIServer.shared.start(startupMode:mode)
            openRecoveryWindow()
            // Nothing of the vault: only turns sleep back on if an earlier run left it off.
            StayAwake.shared.start()
            return
        }
        if mode == .candidate {
            // Read only. If this version turns out broken, the old one must
            // still find everything as it was.
            let healthy=isOnlyCopy && Store.shared.healthyProtectedContinuity && KeyCatcher.rulesAreUsable
            if healthy {
                UserDefaults.standard.register(defaults:[Prefs.Key.keyCatcherEnabled:true])
                _=KeyCatcher.rules
                CLIServer.shared.start(startupMode:mode)
            }
            Task { @MainActor in
                let ready=await updates.confirmLaunch(healthy:healthy)
                waitingForCandidate=false
                if ready {startNormalUserInterface(candidateStartup:true)} else {
                    // Recovery can only open the vault when the command's key was checked too.
                    CLIServer.shared.start(startupMode:.recovery)
                    openRecoveryWindow()
                    StayAwake.shared.start()
                }
            }
            return
        }
        UserDefaults.standard.register(defaults:[Prefs.Key.keyCatcherEnabled:true])
        _=KeyCatcher.rules
        Vault.selfTestIfRequested()
        Backup.selfTestIfRequested()
        PhoneLink.cleanUpIfRequested()
        CLIServer.shared.start(startupMode:mode)
        startNormalUserInterface(candidateStartup:false)
    }

    /// From the recovery window, after macOS approved opening the vault.
    @MainActor private func leaveRecovery() {
        let window=recoveryWindow
        recoveryWindow=nil
        window?.close()
        UserDefaults.standard.register(defaults:[Prefs.Key.keyCatcherEnabled:true])
        _=KeyCatcher.rules
        startNormalUserInterface(candidateStartup:true)
        openMain(select:nil)
    }

    @MainActor @objc private func screenWasUnlocked() { StayAwake.shared.screenWasUnlocked() }

    @MainActor private func startNormalUserInterface(candidateStartup:Bool) {
        StayAwake.shared.start()
        PasteboardWatcher.shared.start()

        awakeObserver = StayAwake.shared.$phase
            .compactMap(StayAwake.report)
            .removeDuplicates()
            .sink { PhoneLink.shared.publishAwake($0) }
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(screenWasUnlocked), name: Notification.Name("com.apple.screenIsUnlocked"), object: nil,
            suspensionBehavior: .deliverImmediately)

        NSApp.setActivationPolicy(.accessory)
        NSApp.mainMenu = buildMainMenu()

        let open: (UUID?) -> Void = { [weak self] id in self?.openMain(select: id) }
        let openSection: (MainSection) -> Void = { [weak self] section in self?.openMain(section: section) }
        statusBar = StatusBarController(onOpen: open, onOpenSection: openSection)
        settleDockIcon()

        // Global ⌥⌘K opens the quick vault lookup popover.
        hotKey = HotKey(keyCode: kVK_ANSI_K, modifiers: cmdKey | optionKey) { [weak self] in
            self?.statusBar.toggle()
        }

        if !candidateStartup && SetupWindowController.shouldOpenAtLaunch {
            openSetup()
        } else if Store.shared.secrets.isEmpty {
            openMain(select: nil)
        }
        var notices: [Notice] = []
        if DevMode.isOn {
            notices.append(Notice(title: "This is a Keynod development build", text: """
            It keeps a vault of its own, in its own keychain items and in ~/Library/Application Support/\(DevMode.folderName), \
            and its command is \(DevMode.commandName). It can't see your real Keynod's secrets, and they can't end up here.

            Use it with test values only. It is a Debug build without the iPhone companion. Signed with a free \
            Personal Team, it stops launching after 7 days, when its provisioning profile runs out: run `make dev` \
            again. See "Development builds" in SECURITY.md.
            """))
        }
        if let problem=Store.shared.loadProblem {
            notices.append(Notice(title:"Vault metadata unavailable",
                text:problem+" No changes to the vault will be saved."
                    + (Store.shared.canStartOver ? " You can set the file aside and start with an empty list, then import a backup. The file is kept, and so are the values in your Keychain." : ""),
                offersStartOver:Store.shared.canStartOver))
        } else if !Store.shared.trusted {
            notices.append(Notice(title: "Check your secrets before the keynod command can use them", text: """
            Keynod's list of secrets (vault.json) was changed outside the app, or has no seal. A changed list \
            could make an approval name a different secret than the one it releases, so the keynod command \
            releases nothing for now.

            Look through the list in the Vault. If every title and field is yours, choose Trust Current Vault \
            (also in the Keynod menu) and confirm with Touch ID.
            """ + (Store.shared.sealProblem.map { "\n\nThe seal key is unavailable: \($0)." } ?? ""), offersTrust: !Store.shared.editBlocked))
        }
        // Decided by what the keychain answered when the CLI channel key was set up.
        if CLIServer.shared.channelLocation == .file {
            notices.append(Notice(title: "This Keynod build can't store secrets", text: """
            The keychain refused it (error -34018): it was built without an Apple Developer Team ID, so it \
            has no keychain access group, and the Vault refuses every save and read.

            Set KEYNOD_TEAM_ID and KEYNOD_ENTITLEMENTS in Local.xcconfig, then run `make install`.
            """))
        } else if let problem = CLIServer.shared.channelProblem {
            notices.append(Notice(title: "The keynod command is unavailable",
                                  text: "Keynod couldn't set up the key that protects its command line: \(problem)."))
        }
        if let message=KeynodUpdateController.shared.repairMessage {
            notices.append(Notice(title:"Keynod is ready",text:message))
        }
        present(notices)
        KeynodUpdateController.shared.startAutomaticChecks()
    }

    /// The signature or the sealed updater configuration is broken: this copy
    /// is damaged or only half replaced. No socket, vault or key was opened.
    @MainActor private func refuseUnsafeStartup() {
        unsafeStartup=true
        NSLog("%@", "Keynod: this copy is damaged or incomplete")
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps:true)
        let alert=NSAlert()
        alert.alertStyle = .critical
        alert.messageText="Keynod cannot start safely"
        alert.informativeText="This copy of Keynod is damaged or incomplete, so your vault was not opened. Your secrets were not changed. Download Keynod again from github.com/OnurrUgur/keynod/releases and put it in your Applications folder."
        alert.addButton(withTitle:"Quit")
        alert.runModal()
        exit(1)
    }

    // MARK: One copy at a time

    /// Held for the life of the process.
    private static var instanceLock: Int32 = -1

    /// False when another Keynod already runs: one that Launch Services knows by
    /// this bundle id and that started first, or one holding the lock in this
    /// data folder (which also catches a copy started straight from the binary).
    /// A second copy could otherwise load a prepared vault and share the
    /// Keychain items and channel key.
    private static func claimSingleInstance() -> Bool {
        let me = NSRunningApplication.current
        let mine = me.launchDate ?? Date()
        let earlier = NSRunningApplication.runningApplications(withBundleIdentifier: AppIdentity.bundleID).filter {
            $0.processIdentifier != me.processIdentifier && !$0.isTerminated && isAlive($0.processIdentifier)
                && (($0.launchDate ?? .distantPast) < mine
                    || (($0.launchDate ?? .distantPast) == mine && $0.processIdentifier < me.processIdentifier))
        }
        if let other = earlier.first {
            other.activate()
            return false
        }
        Store.makeDataDir()
        let path = Store.dataDir.appendingPathComponent("keynod.lock").path
        let fd = open(path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return false }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            return false
        }
        instanceLock = fd
        return true
    }

    /// Launch Services can keep listing an app that has ended while a child of it (the awake guard) still runs.
    private static func isAlive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 || errno != ESRCH }

    // MARK: Notices

    private struct Notice {
        let title: String
        let text: String
        var offersTrust = false
        var offersStartOver = false
    }

    /// Said once per launch, plainly, one after another. Sheets, not `runModal`:
    /// the CLI server needs the main queue while a notice is up.
    private func present(_ notices: [Notice]) {
        guard let notice = notices.first else { return }
        openMain(select: nil)
        guard let window = mainWindow else { return }
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = notice.title
        alert.informativeText = notice.text
        if notice.offersTrust {
            alert.addButton(withTitle: "Trust Current Vault\u{2026}")
            alert.addButton(withTitle: "Later")
        } else if notice.offersStartOver {
            alert.addButton(withTitle: "Later")
            alert.addButton(withTitle: "Set Aside & Start Empty")
        } else {
            alert.addButton(withTitle: "OK")
        }
        // An open notice must not keep Keynod from quitting, or an update waits for it in vain.
        alert.window.preventsApplicationTerminationWhenModal = false
        alert.beginSheetModal(for: window) { [weak self] response in
            if notice.offersTrust, response == .alertFirstButtonReturn { self?.trustCurrentVault() }
            if notice.offersStartOver, response == .alertSecondButtonReturn { Store.shared.startOverKeepingOriginal() }
            DispatchQueue.main.async { self?.present(Array(notices.dropFirst())) }
        }
    }

    /// The user's explicit, Touch ID-confirmed word that the secrets listed are theirs.
    @objc private func trustCurrentVault() {
        guard !Store.shared.trusted, !Store.shared.editBlocked else { return }
        let gate=CLIServer.shared.updateAdmission
        guard let permit=gate.admit() else{return}
        let count = Store.shared.items.count
        let context = LAContext()
        context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason:
            "confirm that the \(count) secret\(count == 1 ? "" : "s") listed in Keynod are yours, so the keynod command may release them"
        ) { ok, _ in
            DispatchQueue.main.async {
                defer{gate.finish(permit)}
                if ok { Store.shared.trustCurrentVault(admittedParent:permit) }
                context.invalidate()
            }
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(trustCurrentVault) {return !Store.shared.trusted && !Store.shared.editBlocked}
        if menuItem.action == #selector(checkForUpdates) {
            menuItem.title=KeynodUpdateController.shared.availableVersion.map{"Install Keynod \($0)\u{2026}"} ?? "Check for Updates\u{2026}"
        }
        if let action=menuItem.action,
            [#selector(newSecret),#selector(deleteSecret),#selector(importVault),#selector(exportVault)].contains(action) {return !Store.shared.editBlocked}
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if waitingForCandidate || unsafeStartup{return false}
        if let recoveryWindow {
            NSApp.activate(ignoringOtherApps:true)
            recoveryWindow.makeKeyAndOrderFront(nil)
        } else if SetupWindowController.shared.isOpen, mainWindow?.isVisible != true {
            openSetup()
        } else {
            openMain(select: nil)
        }
        return true
    }

    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
        if unsafeStartup{return .terminateNow}
        if waitingForCandidate{return .terminateCancel}
        if KeynodUpdateController.shared.allowsTermination() {return mayLeaveMacAwake() ? .terminateNow : .terminateCancel}
        KeynodUpdateController.shared.explainBlockedQuit()
        if let recoveryWindow{recoveryWindow.makeKeyAndOrderFront(nil)}
        else{openMain(select:nil)}
        return .terminateCancel
    }

    /// Quitting while sleep can't be turned back on leaves a Mac that never sleeps, so say it. Whether it can shows
    /// only once a session was ended, so that comes first. Not while logging out, restarting or updating, which
    /// this must not hold up.
    @MainActor private func mayLeaveMacAwake()->Bool {
        let quitReason=AEKeyword(0x7768_793F) // 'why?'
        isLoggingOut=NSAppleEventManager.shared().currentAppleEvent?.attributeDescriptor(forKeyword:quitReason) != nil
        guard !Store.shared.updateInProgress,!isLoggingOut,!StayAwake.shared.stop() else{return true}
        let alert=NSAlert()
        alert.alertStyle = .warning
        alert.messageText="This Mac still can\u{2019}t sleep"
        alert.informativeText="Keynod couldn\u{2019}t turn normal sleep back on after Stay Awake. If you quit now, the Mac stays awake, also with the lid closed. To turn sleep on yourself, run this in Terminal: sudo pmset -a disablesleep 0"
        alert.addButton(withTitle:"Cancel")
        alert.addButton(withTitle:"Quit Anyway")
        return alert.runModal() == .alertSecondButtonReturn
    }

    func applicationWillTerminate(_ notification: Notification) {
        if unsafeStartup || recoveryWindow != nil{return}
        // Nor is a closed Mac put to sleep while an update replaces the app.
        StayAwake.shared.stop(skipsSleep:isLoggingOut || Store.shared.updateInProgress)
        if !Store.shared.updateInProgress {PhoneLink.shared.finishPublishingAwake()}
        // An authenticated handoff has already durably saved and reverified
        // metadata. An unhealthy candidate must not make another write.
        if !Store.shared.updateInProgress {Store.shared.saveNow()}
    }

    /// An update prompt is a sheet; never run an AppKit modal loop that blocks
    /// the CLI's main-queue requests. Automatic checks don't invoke this at all.
    @MainActor
    func presentUpdateAlert(title:String,text:String,primary:String,secondary:String?) async -> Bool {
        if recoveryWindow==nil {openMain(select:nil)}
        guard let window=recoveryWindow ?? mainWindow else{return false}
        // AppKit may keep attachedSheet non-nil until the preceding completion
        // handler unwinds. Queue the explicit prompt rather than dropping it.
        while window.attachedSheet != nil {
            guard !Task.isCancelled,window.isVisible else{return false}
            do{try await Task.sleep(nanoseconds:100_000_000)}catch{return false}
        }
        guard window.isVisible,!Task.isCancelled else{return false}
        let alert=NSAlert()
        alert.messageText=title;alert.informativeText=text
        alert.addButton(withTitle:primary)
        if let secondary{alert.addButton(withTitle:secondary)}
        return await withCheckedContinuation { continuation in
            alert.beginSheetModal(for:window) { response in
                continuation.resume(returning:response == .alertFirstButtonReturn)
            }
        }
    }

    // MARK: Recovery-only window

    @MainActor private func openRecoveryWindow() {
        let window=NSWindow(contentRect:NSRect(x:0,y:0,width:520,height:260),
            styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
        window.title="Keynod Update Recovery"
        window.isReleasedWhenClosed=false
        window.contentView=NSHostingView(rootView:KeynodRecoveryView{[weak self] in self?.leaveRecovery()})
        window.delegate=self;window.center()
        recoveryWindow=window
        let main=NSMenu(),holder=NSMenuItem(),menu=NSMenu(title:"Keynod")
        let quit=NSMenuItem(title:"Quit Keynod",action:#selector(NSApplication.terminate(_:)),keyEquivalent:"q")
        menu.addItem(quit);holder.submenu=menu;main.addItem(holder);NSApp.mainMenu=main
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps:true);window.makeKeyAndOrderFront(nil)
    }

    func windowShouldClose(_ sender:NSWindow)->Bool {
        if sender===recoveryWindow {
            if KeynodUpdateController.shared.allowsTermination(){return true}
            KeynodUpdateController.shared.explainBlockedQuit()
            return false
        }
        return true
    }

    // MARK: Main window

    func openMain(select id: UUID?) {
        if waitingForCandidate || unsafeStartup{return}
        if let recoveryWindow{recoveryWindow.makeKeyAndOrderFront(nil);return}
        if mainWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: MainWindow.defaultSize),
                styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                backing: .buffered,
                defer: false
            )
            window.title = "Keynod"
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.backgroundColor = Theme.nsBackground
            window.isReleasedWhenClosed = false
            window.contentMinSize = MainWindow.minSize
            window.collectionBehavior.insert(.moveToActiveSpace)
            window.contentView = NSHostingView(rootView: MainView())
            window.center()
            window.setFrameAutosaveName("KeynodMainWindow")
            window.delegate = self
            mainWindow = window
            AppModel.shared.window = window
        }
        if let id, Store.shared.secret(id) != nil {
            AppModel.shared.section = .vault
            AppModel.shared.selection = id
        }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        mainWindow?.makeKeyAndOrderFront(nil)
    }

    func openMain(section: MainSection) {
        AppModel.shared.section = section
        openMain(select: nil)
    }

    private func settleDockIcon(windowOpen: Bool = false) {
        let inMenuBar = statusBar?.isInMenuBar ?? true
        NSApp.setActivationPolicy(windowOpen || !inMenuBar ? .regular : .accessory)
    }

    func windowWillClose(_ notification: Notification) {
        if let recoveryWindow,(notification.object as? NSWindow)===recoveryWindow {
            NSApp.terminate(nil);return
        }
        guard (notification.object as? NSWindow) === mainWindow else { return }
        settleDockIcon(windowOpen: SetupWindowController.shared.isOpen)
        VaultSession.shared.lock()
    }

    // MARK: Menu actions

    @objc private func newSecret() {
        openMain(section: .vault)
        AppModel.shared.newSecret()
    }

    @objc private func checkForUpdates() {
        Task { @MainActor in await KeynodUpdateController.shared.check() }
    }

    @objc private func openSettings() {
        openMain(section: .settings)
    }

    /// In the Dock while it is open, so it is easy to come back to from a terminal.
    @MainActor @objc func openSetup() {
        NSApp.setActivationPolicy(.regular)
        SetupWindowController.shared.show { [weak self] in
            self?.settleDockIcon(windowOpen: self?.mainWindow?.isVisible == true)
        }
    }

    @objc private func openApprovals() {
        openMain(section: .approvals)
    }

    @MainActor @objc private func exportVault() { BackupFlow.export() }
    @MainActor @objc private func importVault() { BackupFlow.importVault() }

    @objc private func focusSearch() {
        openMain(section: .vault)
        AppModel.shared.vaultSearchToken += 1
    }

    @objc private func deleteSecret() {
        guard let id = AppModel.shared.visibleSelection else { return }
        AppModel.shared.delete(id)
    }

    @objc private func toggleLaunchAtLogin(_ sender: NSMenuItem) {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            NSLog("%@", "Keynod: launch at login failed: \(error)")
        }
        sender.state = SMAppService.mainApp.status == .enabled ? .on : .off
    }

    private func buildMainMenu() -> NSMenu {
        let main = NSMenu()

        func submenu(_ title: String, _ items: [NSMenuItem]) {
            let holder = NSMenuItem()
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            holder.submenu = menu
            main.addItem(holder)
        }
        func item(_ title: String, _ action: Selector?, _ key: String,
                  _ mods: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            i.target = target
            return i
        }

        let login = item("Launch at Login", #selector(toggleLaunchAtLogin(_:)), "", target: self)
        login.state = SMAppService.mainApp.status == .enabled ? .on : .off
        submenu("Keynod", [
            item("Settings\u{2026}", #selector(openSettings), ",", target: self),
            item("Check for Updates\u{2026}", #selector(checkForUpdates), "", target: self),
            item("Set Up Keynod\u{2026}", #selector(openSetup), "", target: self),
            item("Recent Approvals", #selector(openApprovals), "", target: self),
            item("Trust Current Vault\u{2026}", #selector(trustCurrentVault), "", target: self),
            login,
            .separator(),
            item("Hide Keynod", #selector(NSApplication.hide(_:)), "h"),
            .separator(),
            item("Quit Keynod", #selector(NSApplication.terminate(_:)), "q"),
        ])
        submenu("File", [
            item("New Secret", #selector(newSecret), "n", target: self),
            .separator(),
            item("Export Vault\u{2026}", #selector(exportVault), "", target: self),
            item("Import Vault\u{2026}", #selector(importVault), "", target: self),
            .separator(),
            item("Close Window", #selector(NSWindow.performClose(_:)), "w"),
        ])
        submenu("Edit", [
            item("Undo", Selector(("undo:")), "z"),
            item("Redo", Selector(("redo:")), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            item("Find in Vault", #selector(focusSearch), "f", target: self),
        ])
        submenu("Secret", [
            item("Delete Secret", #selector(deleteSecret), "\u{8}", [.command, .option], target: self),
        ])
        submenu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
        ])
        return main
    }
}
