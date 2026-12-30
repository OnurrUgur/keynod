import SwiftUI

/// Staying awake, on a Mac's card. Only what that Mac reported counts as awake; until it answers, the card says that it waits.
struct KeepAwakeControls: View {
    let state: PhoneModel.MacState
    /// Said instead of "your Mac" while several are paired.
    let macName: String?
    let send: (String) -> Void
    let set: (_ until: Date, _ battery: Bool) -> Void
    @State private var isPicking = false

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
                        Button { isPicking = true } label: {
                            Label("Keep awake\u{2026}", systemImage: "moon")
                                .frame(maxWidth: .infinity)
                        }
                    }
                    if let asked = state.asked.last { waiting(asked, now: context.date) }
                    if let problem = state.commandProblem, context.date.timeIntervalSince(problem.at) < 5 * 60 {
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
        .onChange(of: state.commandProblem) { _, problem in
            if let problem { AccessibilityNotification.Announcement(problem.text).post() }
        }
    }

    @ViewBuilder private func session(_ awake: LinkAwake, end: Date, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("Awake until \(AwakeText.clock(end))", systemImage: "moon.fill")
                .font(.headline)
                .accessibilityLabel("Awake until \(AwakeText.day(end, now: now))")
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
            Button("Change\u{2026}") { isPicking = true }
                .frame(maxWidth: .infinity)
            Button("Stop") { send("awake-off") }
                .frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private func stale(_ awake: LinkAwake, now: Date) -> some View {
        if awake.isFromTheFuture(now: now) {
            note("Its clock and this iPhone\u{2019}s differ, so this may be out of date.", symbol: "exclamationmark.triangle")
        } else if awake.isStale(now: now) {
            let heard = awake.at.formatted(.relative(presentation: .numeric))
            note("Last heard from it \(heard). It may be asleep, off or offline.", symbol: "exclamationmark.triangle")
        }
    }

    @ViewBuilder private func stuck(_ awake: LinkAwake, now: Date) -> some View {
        note("\(macName ?? "Your Mac") can\u{2019}t turn normal sleep back on, so it stays awake, with the lid closed too. It keeps trying.",
             symbol: "exclamationmark.triangle")
        stale(awake, now: now)
        Button { send("awake-off") } label: {
            Text("Try Again").frame(maxWidth: .infinity)
        }
    }

    @ViewBuilder private func waiting(_ asked: PhoneModel.Asked, now: Date) -> some View {
        let time = now.timeIntervalSince(asked.at)
        if time < Link.answerWait {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Waiting for \(name)\u{2026}")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } else if time < Link.commandTTL + Link.clockSkew {
            note("No answer from \(name) yet. It may be asleep or offline.", symbol: "questionmark.circle")
        } else {
            note("No answer from \(name). What you asked for is too old now, and it won\u{2019}t do it any more.", symbol: "questionmark.circle")
        }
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
        // Someone who changes a session shouldn't take its battery away without noticing.
        form.allowsBattery = awake?.sessionEnd() != nil && awake?.battery == true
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
                        ForEach(AwakeForm.lengths, id: \.self) { minutes in
                            Text(AwakeText.length(TimeInterval(minutes) * 60, isWide: true)).tag(AwakeForm.Choice.minutes(minutes))
                        }
                        Text("Until the next 09:00").tag(AwakeForm.Choice.morning)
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
            .navigationTitle(isRunning ? "Change" : "Keep \(macName ?? "Mac") Awake")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isRunning ? "Change" : "Start") {
                        // The iPhone's clock decides the moment; the Mac checks it again.
                        guard let end = end(now: Date()) else { return }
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
