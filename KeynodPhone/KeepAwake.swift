import SwiftUI

/// Staying awake, on a Mac's card. Only what that Mac reported counts as awake; until it answers, the card says that it waits.
struct KeepAwakeControls: View {
    let state: PhoneModel.MacState
    /// Said instead of "your Mac" while several are paired.
    let macName: String?
    let send: (String) -> Void
    let set: (_ until: Date, _ battery: Bool) -> Void
    @State private var isPicking = UserDefaults.standard.string(forKey: "trySheet") != nil

    private var name: String { macName ?? "your Mac" }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 5)) { context in
            VStack(alignment: .leading, spacing: 8) {
                if let awake = state.awake, awake.answersCommands {
                    if awake.stuck == true {
                        stuck(awake, now: context.date)
                    } else if let end = awake.sessionEnd(now: context.date) {
                        session(awake, end: end, now: context.date)
                    } else {
                        if awake.isEnding(now: context.date) { ending(awake, now: context.date) }
                        Button { isPicking = true } label: {
                            Label("Keep awake\u{2026}", systemImage: "moon")
                                .frame(maxWidth: .infinity)
                        }
                    }
                    if let asked = state.talk.asked.last { waiting(asked, now: context.date) }
                    if let problem = state.talk.problem, problem.isShown(now: context.date) {
                        note(problem.text, symbol: "exclamationmark.triangle")
                    }
                } else {
                    older(until: state.awake?.activeUntil(now: context.date))
                }
            }
        }
        .sheet(isPresented: $isPicking) {
            KeepAwakeSheet(awake: state.awake, macName: macName) { set($0, $1) }
        }
        .onChange(of: state.talk.problem?.text) { _, problem in
            if let problem { say(problem) }
        }
        .onChange(of: state.awake) { old, new in
            guard let old, let new else { return }
            tell(old, new)
        }
        .task(id: state.talk.asked.last?.id) {
            guard let asked = state.talk.asked.last, asked.wait() == .waiting else { return }
            try? await Task.sleep(for: .seconds(asked.at.addingTimeInterval(Link.answerWait).timeIntervalSinceNow))
            if !Task.isCancelled { say(noAnswerYet) }
        }
    }

    /// What came of Change and Stop: the button that asked for it is gone by then.
    private func tell(_ old: LinkAwake, _ new: LinkAwake) {
        let now = Date()
        if new.stuck == true {
            if old.stuck != true { say(stuckText) }
        } else if let end = new.sessionEnd(now: now) {
            if end != old.sessionEnd(now: now) || old.stuck == true { say("\(macName ?? "Your Mac") stays awake until \(AwakeText.short(end, now: now))") }
        } else if old.isRepeated(now: now), !new.isRepeated(now: now) {
            say("\(macName ?? "Your Mac") can sleep again")
        }
    }

    /// For VoiceOver, about something that changed away from where the user is.
    private func say(_ text: String) { AccessibilityNotification.Announcement(text).post() }

    @ViewBuilder private func session(_ awake: LinkAwake, end: Date, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            // Nobody knows about a Mac that has stopped reporting, so it doesn't look like one that is awake.
            if awake.isStale(now: now) {
                lastReport(end, now: now)
            } else {
                Label("Awake until \(AwakeText.short(end, now: now))", systemImage: "moon.fill")
                    .font(.headline)
            }
            if let there = AwakeText.clock(end, elsewhere: awake.zone) {
                note("\(there) on the Mac")
            }
            if awake.lidOpenUntil != nil {
                note("Only while its lid is open. Keep Mac Awake on the Mac says why.", symbol: "laptopcomputer")
            }
            if awake.battery == true {
                note("It may use the battery, down to \(AwakePlan.lowBattery)%.", symbol: "battery.50")
            }
            stale(awake, now: now)
        }
        HStack(spacing: 10) {
            Button { isPicking = true } label: {
                Text("Change\u{2026}").frame(maxWidth: .infinity)
            }
            Button { send("awake-off") } label: {
                Text("Stop").frame(maxWidth: .infinity)
            }
        }
    }

    /// The time is up, but only the Mac can say that it may sleep again.
    @ViewBuilder private func ending(_ awake: LinkAwake, now: Date) -> some View {
        if awake.isStale(now: now), let end = awake.until ?? awake.lidOpenUntil {
            VStack(alignment: .leading, spacing: 4) {
                lastReport(end, now: now)
                stale(awake, now: now)
            }
        } else {
            progress("Ending\u{2026}")
        }
    }

    private func lastReport(_ end: Date, now: Date) -> some View {
        Label("Last report: awake until \(AwakeText.short(end, now: now))", systemImage: "moon")
            .font(.headline)
            .foregroundStyle(.secondary)
    }

    @ViewBuilder private func stale(_ awake: LinkAwake, now: Date) -> some View {
        if awake.isFromTheFuture(now: now) {
            note("Its clock and this iPhone\u{2019}s differ, so this may be out of date.", symbol: "exclamationmark.triangle")
        } else if awake.isStale(now: now) {
            let heard = awake.at.formatted(.relative(presentation: .numeric))
            // Right after the app was opened, or without a network, the silence may be this iPhone's.
            note("Last heard from it \(heard). " + (state.isReadNow(now: now) ? "It may be asleep, off or offline." : "Checking\u{2026}"),
                 symbol: "exclamationmark.triangle")
        }
    }

    @ViewBuilder private func stuck(_ awake: LinkAwake, now: Date) -> some View {
        note(stuckText, symbol: "exclamationmark.triangle")
        stale(awake, now: now)
        Button { send("awake-off") } label: {
            Text("Try Again").frame(maxWidth: .infinity)
        }
    }

    private var stuckText: String {
        "\(macName ?? "Your Mac") can\u{2019}t turn normal sleep back on, so it stays awake, with the lid closed too. It keeps trying."
    }
    private var noAnswerYet: String { "No answer from \(name) yet. It may be asleep or offline." }

    @ViewBuilder private func waiting(_ asked: LinkAsked, now: Date) -> some View {
        if state.commandSending {
            // Not on its way to the Mac before iCloud has it.
            progress("Sending\u{2026}")
        } else {
            switch asked.wait(now: now) {
            case .waiting: progress("Waiting for \(name)\u{2026}")
            case .noAnswer: note(noAnswerYet, symbol: "questionmark.circle")
            case .never: note("No answer from \(name). If it hasn\u{2019}t happened by now, it won\u{2019}t.", symbol: "questionmark.circle")
            }
        }
    }

    private func progress(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    /// A Mac with Keynod 0.6.0 or older, or one that hasn't said anything yet: one button, until the next 09:00.
    @ViewBuilder private func older(until: Date?) -> some View {
        if let until {
            Button { send("awake-off") } label: {
                Label("Awake until \(AwakeText.clock(until))", systemImage: "moon.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
        } else {
            Button { send("awake-on") } label: {
                Label("Keep awake overnight", systemImage: "moon")
                    .frame(maxWidth: .infinity)
            }
            // Until its records are read, it may be a Mac that can do more.
            .disabled(!state.isRead)
        }
    }

    @ViewBuilder private func note(_ text: String, symbol: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
            Text(text)
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// How long, with the end shown before it is sent.
private struct KeepAwakeSheet: View {
    let awake: LinkAwake?
    let macName: String?
    let set: (_ until: Date, _ battery: Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var form: AwakeForm

    init(awake: LinkAwake?, macName: String?, set: @escaping (Date, Bool) -> Void) {
        self.awake = awake
        self.macName = macName
        self.set = set
        var form = AwakeForm(now: Date())
        // Someone who changes one thing shouldn't change the other without noticing.
        form.change(from: awake?.sessionEnd())
        if awake?.sessionEnd() != nil { form.allowsBattery = awake?.battery == true }
        form.shortest = AwakePlan.shortestFromAfar
        switch UserDefaults.standard.string(forKey: "trySheet") {
        case "custom": form.choice = .custom
        case "time": form.choice = .time
        case "battery": form.choice = .morning; form.allowsBattery = true
        default: break
        }
        _form = State(initialValue: form)
    }

    private var isRunning: Bool { awake?.sessionEnd() != nil }

    private func end(now: Date) -> Date? {
        guard let end = try? form.end(now: now), end.timeIntervalSince(now) >= AwakePlan.shortestFromAfar else { return nil }
        return end
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("How long", selection: $form.choice) {
                        if let end = form.current {
                            Text("Same end, \(AwakeText.clock(end))").tag(AwakeForm.Choice.same)
                        }
                        ForEach(AwakeForm.lengths, id: \.self) { minutes in
                            Text(AwakeText.length(TimeInterval(minutes) * 60, isWide: true)).tag(AwakeForm.Choice.minutes(minutes))
                        }
                        Text("Until \(AwakeText.morning())").tag(AwakeForm.Choice.morning)
                        Text("Until a time").tag(AwakeForm.Choice.time)
                        Text("Custom length").tag(AwakeForm.Choice.custom)
                    }
                    if form.choice == .time {
                        DatePicker("Until", selection: $form.time, displayedComponents: .hourAndMinute)
                    }
                    if form.choice == .custom {
                        stepper("Hours", $form.hours, 0...26)
                        stepper("Minutes", $form.minutes, 0...59)
                    }
                } footer: {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(preview(now: context.date))
                    }
                }
                Section {
                    Toggle("Allow on battery", isOn: $form.allowsBattery)
                } footer: {
                    Text(form.allowsBattery
                         ? "Unplugged, it uses up the battery and warms the Mac. It ends at \(AwakePlan.lowBattery)%, or when the Mac gets too hot. Never leave it running in a bag."
                         : "Without this, the Mac needs a charger, and unplugging it ends the session.")
                }
            }
            .navigationTitle("Keep \(macName ?? "Mac") Awake")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isRunning ? "Change" : "Start") {
                        // The iPhone's clock decides the moment; the Mac checks it again.
                        // A second ago, because that is what the screen may still show when a time becomes tomorrow's.
                        guard let end = end(now: Date().addingTimeInterval(-1)) else { return }
                        set(end, form.allowsBattery)
                        dismiss()
                    }
                    .disabled(end(now: Date()) == nil)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func stepper(_ title: String, _ text: Binding<String>, _ range: ClosedRange<Int>) -> some View {
        let value = Binding(get: { AwakeForm.number(text.wrappedValue) ?? 0 }, set: { text.wrappedValue = String($0) })
        return Stepper(value: value, in: range) {
            LabeledContent(title, value: value.wrappedValue.formatted())
        }
    }

    private func preview(now: Date) -> String {
        guard let end = end(now: now) else {
            return "Pick \(AwakeText.length(AwakePlan.shortestFromAfar, isWide: true)) to \(AwakeText.length(AwakePlan.longest, isWide: true))."
        }
        let there = AwakeText.clock(end, elsewhere: awake?.zone).map { " (\($0) on the Mac)" } ?? ""
        return "Ends \(AwakeText.day(end, now: now))\(there)"
    }
}
