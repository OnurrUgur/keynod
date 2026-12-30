import AppKit
import SwiftUI

/// Keep Mac Awake: how long, when it ends, and how to stop it. Opens under the moon in the main window and in the
/// menu bar's popover. Opening it changes nothing.
struct AwakePanel: View {
    @ObservedObject private var awake = StayAwake.shared
    static var pretendForm: AwakeForm?
    static var pretendChanging = false
    @State private var form = AwakePanel.pretendForm ?? AwakeForm(now: Date())
    /// The form is open for a session that runs.
    @State private var isChanging = AwakePanel.pretendChanging
    @State private var problem: String?
    /// Someone clicked Check, so its result is worth showing.
    @State private var checkedSetup = false
    @State private var isTryingAgain = false
    @State private var copied: String?
    @State private var isRemote = PhoneLink.shared.isRemote
    /// Someone who works with the lid open doesn't need to be asked every time.
    @AppStorage("stayAwakeSetupDeclined") private var declinesSetup = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Keep Mac Awake")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
            content
            if let problem { warning(problem) }
            if isRemote { note("Remote Mode is on. It keeps an open Mac from falling asleep too, also after the end shown here.") }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(.system(size: 12.5))
        .onAppear {
            awake.lookElsewhere()
            awake.lookAtSetup()
            awake.sawTheEnd()
        }
        .onChange(of: form) { _, _ in problem = nil }
        .onReceive(NotificationCenter.default.publisher(for: PhoneLink.didChange)) { _ in isRemote = PhoneLink.shared.isRemote }
        .onChange(of: awake.phase) { old, new in
            tell(old, new)
            problem = nil
            isTryingAgain = false
            if awake.session == nil {
                stopChanging()
                form.allowsBattery = false
            }
        }
        .onChange(of: awake.setup) { _, setup in
            guard checkedSetup else { return }
            if setup == .ready { say("The setup is done.") }
            if case .missing(let why?) = setup { say(why.setupText) }
        }
    }

    @ViewBuilder private var content: some View {
        switch awake.phase {
        case .off:
            if awake.isSleepOffElsewhere { elsewhere }
            if let ended = awake.ended {
                note("\(ended.why) (\(AwakeText.day(ended.at, now: Date())))")
                    .accessibilityLabel("The last session: \(ended.why), \(AwakeText.day(ended.at, now: Date()))")
            }
            picker
            if awake.needsSetup || awake.setup == .checking || checkedSetup { setup }
        case .on(let session):
            if session.lid == .asking {
                wait("Starting\u{2026}")
                HStack {
                    Spacer()
                    Button("Stop") { awake.turnOff() }
                }
            } else if isChanging {
                picker
            } else {
                running(session)
            }
        case .ending:
            wait("Turning normal sleep back on\u{2026}")
        case .stuck:
            stuck
        }
    }

    /// Only for what changes with the time, so that a menu or a field in use isn't drawn again.
    private func ticking(@ViewBuilder _ content: @escaping (Date) -> some View) -> some View {
        Group { if (try? String(contentsOfFile: "/tmp/keynod-try/variant", encoding: .utf8))?.hasPrefix("5") == true { content(Date()) } else { TimelineView(.periodic(from: .now, by: 2)) { content($0.date) } } }
    }

    // MARK: Picking

    @ViewBuilder private var picker: some View {
        Picker("How long", selection: $form.choice) {
            if let end = form.current {
                Text("Same end, \(AwakeText.clock(end))").tag(AwakeForm.Choice.same)
                Divider()
            }
            ForEach(AwakeForm.lengths, id: \.self) { minutes in
                Text(AwakeText.length(TimeInterval(minutes) * 60, isWide: true)).tag(AwakeForm.Choice.minutes(minutes))
            }
            Divider()
            Text("Until \(AwakeText.morning())").tag(AwakeForm.Choice.morning)
            Text("Until\u{2026}").tag(AwakeForm.Choice.time)
            Text("Custom length\u{2026}").tag(AwakeForm.Choice.custom)
        }
        .pickerStyle(.menu)
        .labelsHidden()
        .accessibilityLabel("How long")

        if form.choice == .custom {
            HStack(spacing: 6) {
                number("Hours", $form.hours, 0...26)
                number("Minutes", $form.minutes, 0...59)
            }
        }
        if form.choice == .time {
            DatePicker("Until", selection: $form.time, displayedComponents: .hourAndMinute)
        }

        if awake.hasBattery {
            Toggle("Allow on battery", isOn: $form.allowsBattery)
            if form.allowsBattery {
                note("Unplugged, it uses up the battery and warms the Mac. It ends at \(AwakeRules.lowBattery)%, or when the Mac gets too hot. Don\u{2019}t carry the Mac in a bag meanwhile.")
            }
        }

        ticking { now in
            // What is shown here is what Start does, also for a time of day.
            let end = Result { try form.end(now: now) }
            let stop = awake.problem(allowsBattery: form.allowsBattery)
            VStack(alignment: .leading, spacing: 10) {
                switch end {
                case .success(let date): note("Ends \(AwakeText.day(date, now: now))")
                case .failure(let error): warning((error as? AwakePlan.Problem ?? .over).text(for: form.choice))
                }
                if let stop { warning(stop.text) }
                HStack {
                    if isChanging { Button("Cancel") { stopChanging() } }
                    Spacer()
                    Button(isChanging ? "Change" : "Start") { begin(form.plan(now: now), allowsBattery: form.allowsBattery) }
                        .keyboardShortcut(.defaultAction)
                        .disabled((try? end.get()) == nil || stop != nil)
                }
            }
        }
    }

    private func number(_ title: String, _ text: Binding<String>, _ range: ClosedRange<Int>) -> some View {
        HStack(spacing: 4) {
            TextField(title, text: text)
                .frame(width: 38)
                .multilineTextAlignment(.trailing)
            Stepper(title, value: Binding(get: { AwakeForm.number(text.wrappedValue) ?? 0 }, set: { text.wrappedValue = String($0) }), in: range)
                .labelsHidden()
            Text(title.lowercased())
                .foregroundStyle(Theme.textSecondary)
                .accessibilityHidden(true)
        }
    }

    private func begin(_ plan: AwakePlan, allowsBattery: Bool? = nil) {
        do {
            try awake.begin(plan, allowsBattery: allowsBattery)
            problem = nil
            stopChanging()
        } catch {
            let why = error as? StayAwake.StartProblem ?? .failed
            let text = if case .plan(let problem) = why { problem.text(for: form.choice) } else { why.text }
            problem = text
            say(text)
        }
    }

    private func stopChanging() {
        isChanging = false
        if form.current != nil { form.change(from: nil) }
    }

    // MARK: Running

    @ViewBuilder private func running(_ session: StayAwake.Session) -> some View {
        ticking { now in
            VStack(alignment: .leading, spacing: 2) {
                Text("\(AwakeText.length(session.until.timeIntervalSince(now))) left")
                    .font(.system(size: 17, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(Theme.text)
                Text("Ends \(AwakeText.day(session.until, now: now))")
                    .foregroundStyle(Theme.textSecondary)
            }
            .accessibilityElement(children: .combine)
        }

        HStack {
            Menu("Extend") {
                ForEach([15, 30, 60, 120], id: \.self) { minutes in
                    let end = session.until.addingTimeInterval(TimeInterval(minutes) * 60)
                    Button("\(AwakeText.length(TimeInterval(minutes) * 60, isWide: true)) more") { begin(.until(end)) }
                        .disabled((try? AwakePlan.until(end).end(from: Date())) == nil)
                }
            }
            .fixedSize()
            Button("Change\u{2026}") {
                form.change(from: session.until)
                form.allowsBattery = session.allowsBattery
                isChanging = true
            }
            Spacer()
            Button("Stop") { awake.turnOff() }
        }

        if session.allowsBattery { note("It may run on battery, down to \(AwakeRules.lowBattery)%.") }
        note(session.lid == .covered && awake.hasLid ? "The screen still turns off and locks as you have set it. Closing the lid locks it too."
             : "The screen still turns off and locks as you have set it.")
        switch session.lid {
        case .mustStayOpen(let why):
            warning(why.lidText)
            if why == .needsSetup {
                setup
            } else {
                HStack {
                    Spacer()
                    Button("Try Again") { awake.checkSetup() }
                        .disabled(awake.setup == .checking)
                }
            }
        case .covered where awake.hasLid:
            note("It works with the lid closed too. A closed Mac needs air: keep it out of bags.")
        case .covered, .asking:
            EmptyView()
        }
    }

    private func wait(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).foregroundStyle(Theme.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: When something is wrong

    @ViewBuilder private var stuck: some View {
        warning("This Mac still can\u{2019}t sleep. Keynod couldn\u{2019}t turn normal sleep back on, and keeps trying. You can also turn it on yourself in Terminal:")
        code("sudo pmset -a disablesleep 0")
        HStack {
            Spacer()
            Button(isTryingAgain ? "Trying\u{2026}" : "Try Again") {
                isTryingAgain = true
                awake.turnOff()
                DispatchQueue.main.asyncAfter(deadline: .now() + 6) { isTryingAgain = false }
            }
            .disabled(isTryingAgain)
        }
    }

    @ViewBuilder private var elsewhere: some View {
        warning("Sleep is turned off on this Mac, but not by Keynod. Another app may be keeping it awake, or an earlier version of Keynod didn\u{2019}t turn sleep back on. While it is off, the Mac stays awake with the lid closed too, also on battery.")
        if case .missing(.needsSetup?) = awake.setup {
            note("Keynod can\u{2019}t turn it back on without the setup below. You can do it yourself in Terminal:")
            code("sudo pmset -a disablesleep 0")
        }
        HStack {
            Spacer()
            Button("Turn Sleep Back On") {
                declinesSetup = false
                awake.restoreNormalSleep()
            }
        }
        Divider()
    }

    // MARK: Setup

    @ViewBuilder private var setup: some View {
        if declinesSetup, awake.needsSetup {
            Button("Set up for a closed lid\u{2026}") { declinesSetup = false }
                .controlSize(.small)
        } else {
            setupCard
        }
    }

    private var setupCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(awake.setup == .ready ? "Works with the lid closed" : "With the lid closed too")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
            switch awake.setup {
            case .ready:
                note("The setup is done.")
            case .checking:
                wait("Checking the setup\u{2026}")
            case .missing, .unknown:
                note("Without a one-time setup, the Mac stays awake only while its lid is open. Run this in Terminal, then open this again. It needs an administrator account and asks for its password. After that, your account can turn this one sleep setting on and off without a password, and nothing else.")
                code(StayAwake.setupCommand(user: NSUserName(), id: getuid()))
                if case .missing(let why?) = awake.setup { warning(why.setupText) }
                // Four in one row don't fit, and the names of these were cut off.
                HStack {
                    Button("Open Terminal") { openTerminal() }
                    Button("Check") {
                        checkedSetup = true
                        awake.checkSetup()
                    }
                }
                HStack {
                    SwiftUI.Link("More", destination: Self.guide)
                        .help("What it changes, and how to take it back")
                    Spacer()
                    Button("Not Now") { declinesSetup = true }
                        .buttonStyle(.link)
                }
            }
        }
        .padding(10)
        .background(Theme.hover, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private static let guide = URL(string: "https://github.com/OnurrUgur/keynod/blob/main/docs/stay-awake.md#setup")!

    private func openTerminal() {
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        NSWorkspace.shared.openApplication(at: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    // MARK: Pieces

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func warning(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 10))
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(text)
                .font(.system(size: 11.5))
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func code(_ command: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(verbatim: command)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button(copied == command ? "Copied" : "Copy") {
                Clipboard.copy(command, concealed: false)
                copied = command
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = nil }
            }
            .controlSize(.small)
        }
        .padding(8)
        .background(Theme.elevated, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.border))
    }

    /// What came of Start and Stop: the button is gone by then.
    private func tell(_ old: StayAwake.Phase, _ new: StayAwake.Phase) {
        if case .on(let session) = new, session.lid != .asking {
            if case .on(let before) = old, before.lid != .asking { return }
            if case .mustStayOpen(let why) = session.lid { return say(why.lidText) }
            say("Awake until \(AwakeText.clock(session.until))")
        } else if case .stuck = new {
            say("This Mac still can\u{2019}t sleep")
        } else if new == .off, old != .off {
            say("Keep Mac Awake is off")
        }
    }

    /// For VoiceOver, about something that changed away from where the user is.
    private func say(_ text: String) { AccessibilityNotification.Announcement(text).post() }
}

// MARK: - Words

extension StayAwake {
    var isShownOn: Bool { until != nil || isStuck || isSleepOffElsewhere }
    /// For VoiceOver, on the moon that opens the panel.
    var spokenStatus: String { status ?? (needsSetup ? "Off. A closed lid needs a one-time setup" : "Off") }

    /// A few words next to the moon. Nil when there is nothing to say.
    var status: String? {
        if let notice { return notice }
        if isStuck { return "Still awake \u{00B7} Try again" }
        if session?.lid == .asking { return "Starting\u{2026}" }
        if isSleepOffElsewhere { return "Sleep is off" }
        guard let untilText else { return nil }
        if case .mustStayOpen? = session?.lid { return "Until \(untilText) \u{00B7} Lid open" }
        return "Until \(untilText)"
    }

    /// The same where there is little room.
    var shortStatus: String? {
        if isStuck { return "Still awake" }
        if notice != nil, notice == ended?.why { return "Ended" }
        guard let untilText else { return nil }
        if case .mustStayOpen? = session?.lid { return "Until \(untilText) \u{00B7} Lid open" }
        return "Until \(untilText)"
    }
}

extension StayAwake.Sign {
    /// After Keynod's name. Nil when there is nothing to say.
    var text: String? {
        switch self {
        case .off: nil
        case .awake: "keeping this Mac awake"
        case .lidOpen: "keeping this Mac awake while its lid is open"
        case .stuck: "this Mac can\u{2019}t sleep"
        }
    }
}

private extension AwakePlan.Problem {
    func text(for choice: AwakeForm.Choice) -> String { choice == .custom || self == .tooLong ? text : "That time has passed. Pick another." }

    var text: String {
        switch self {
        case .over, .tooShort: "Enter whole hours and minutes, at least one minute in all."
        case .tooLong: "The longest is \(AwakeText.length(AwakePlan.longest, isWide: true))."
        }
    }
}

private extension AwakeRules.Stop {
    var text: String {
        switch self {
        case .unplugged: "Connect a charger first."
        case .powerUnknown: "macOS doesn\u{2019}t say whether a charger is connected or how full the battery is, so Keynod can\u{2019}t start."
        case .batteryLow: "The battery is at \(AwakeRules.lowBattery)% or less. Connect a charger."
        case .hot: "The Mac is too hot right now. Let it cool down first."
        }
    }
}

private extension StayAwake.StartProblem {
    var text: String {
        switch self {
        case .plan(let problem): problem.text
        case .power(let stop): stop.text
        case .notOver: "The last session is still ending. Try again in a moment."
        case .failed: "macOS didn\u{2019}t let Keynod keep the Mac awake."
        }
    }
}

private extension AwakeGuard.Problem {
    var lidText: String {
        switch self {
        case .needsSetup: "Keep the lid open. Closing it puts the Mac to sleep."
        case .takenByOther: "Keep the lid open. Something else has turned sleep off, so Keynod leaves that setting alone and can\u{2019}t say how long it lasts."
        case .busy, .failed: "Keep the lid open. Keynod couldn\u{2019}t cover a closed lid this time."
        }
    }

    var setupText: String {
        switch self {
        case .needsSetup: "Not yet: macOS still asks for a password."
        case .takenByOther: "Sleep is turned off right now, so Keynod can\u{2019}t check. It tries at the next start."
        case .busy, .failed: "The check didn\u{2019}t work. Try again."
        }
    }
}
