import AppKit
import SwiftUI

/// Only on the temporary branch: a stand-in for the lid, the battery and the heat of a Mac in the cloud.
enum Try {
    static let folder = "/tmp/keynod-try/"
    static func read(_ name: String) -> String? {
        (try? String(contentsOfFile: folder + name, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func note(_ name: String) {
        let line = "\(Date().timeIntervalSince1970)\n"
        if let file = FileHandle(forWritingAtPath: folder + name) { file.seekToEndOfFile(); file.write(Data(line.utf8)); try? file.close() }
        else { try? line.write(toFile: folder + name, atomically: false, encoding: .utf8) }
    }
    /// "charger 80 yes", "battery 50 no"
    static var power: PowerReading? {
        guard let parts = read("power")?.split(separator: " "), parts.count == 3 else { return nil }
        return PowerReading(source: parts[0] == "charger" ? .charger : parts[0] == "battery" ? .battery : .unknown, percent: Int(parts[1]), isCharging: parts[2] == "yes")
    }

    /// A helper that says nothing while the file is there.
    static func hang() { while read("hang") != nil { usleep(100_000) } }

    /// What a command from the iPhone does here, and what the iPhone is told: "15 no" is 15 minutes, not on battery.
    @MainActor static func listen() {
        guard FileManager.default.fileExists(atPath: folder) else { return }
        Task { @MainActor in
            var last = ""
            while true {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard let told = StayAwake.report(StayAwake.shared.phase) else { continue }
                let now = Date()
                let line = told.stuck == true ? "stuck" : told.until.map { "awake \(Int(($0.timeIntervalSince(now) / 60).rounded(.up)))" } ?? told.lidOpenUntil.map { _ in "lid" } ?? "off"
                let kind = String(line.split(separator: " ")[0])
                if kind != last { last = kind; append("told", line) }
                guard let ask = read("phone")?.split(separator: " "), ask.count == 2 else { continue }
                try? FileManager.default.removeItem(atPath: folder + "phone")
                let end = now.addingTimeInterval((Double(ask[0]) ?? 0) * 60), battery = ask[1] == "yes"
                Task { @MainActor in append("answers", await StayAwake.shared.set(until: end, allowsBattery: battery)) }
            }
        }
    }
    static func append(_ name: String, _ text: String) {
        let old = (try? String(contentsOfFile: folder + name, encoding: .utf8)) ?? ""
        try? (old + text + "\n").write(toFile: folder + name, atomically: true, encoding: .utf8)
    }

    @MainActor static func pictures(to folder: String) -> Never {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let awake = StayAwake.shared, now = Date()
        func on(_ hours: Double, _ lid: StayAwake.Session.Lid = .covered, battery: Bool = false) -> StayAwake.Phase {
            .on(StayAwake.Session(until: now.addingTimeInterval(hours * 3600), lid: lid, allowsBattery: battery))
        }
        var custom = AwakeForm(now: now), time = AwakeForm(now: now), battery = AwakeForm(now: now), change = AwakeForm(now: now), bad = AwakeForm(now: now)
        custom.choice = .custom
        time.choice = .time
        battery.choice = .morning; battery.allowsBattery = true
        change.change(from: now.addingTimeInterval(8.3 * 3600))
        bad.choice = .custom; bad.hours = "30"; bad.minutes = "x"
        let states: [(String, StayAwake.Phase, StayAwake.Setup, AwakeForm?, Bool, StayAwake.Ended?, Bool)] = [
            ("01-off", .off, .ready, nil, false, nil, false),
            ("02-setup", .off, .missing(nil), nil, false, nil, false),
            ("03-setup-failed", .off, .missing(.needsSetup), nil, false, nil, false),
            ("04-custom", .off, .ready, custom, false, nil, false),
            ("05-until", .off, .ready, time, false, nil, false),
            ("06-battery", .off, .ready, battery, false, nil, false),
            ("07-bad", .off, .ready, bad, false, nil, false),
            ("08-starting", on(1, .asking), .unknown, nil, false, nil, false),
            ("09-on", on(8.3), .ready, nil, false, nil, false),
            ("10-lid-open", on(1.4, .mustStayOpen(.needsSetup)), .missing(.needsSetup), nil, false, nil, false),
            ("11-lid-failed", on(1.4, .mustStayOpen(.failed)), .missing(.failed), nil, false, nil, false),
            ("12-on-battery", on(2, battery: true), .ready, nil, false, nil, false),
            ("13-change", on(8.3), .ready, change, true, nil, false),
            ("14-ending", .ending(until: now.addingTimeInterval(60)), .ready, nil, false, nil, false),
            ("15-stuck", .stuck(until: nil), .ready, nil, false, nil, false),
            ("16-ended", .off, .ready, nil, false, StayAwake.Ended(why: "Ended: unplugged", at: now.addingTimeInterval(-5400)), false),
            ("17-elsewhere", .off, .missing(.needsSetup), nil, false, nil, true),
        ]
        for dark in [false, true] {
            app.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            for (name, phase, setup, form, changing, ended, elsewhere) in states {
                if dark, !["01-off", "02-setup", "09-on", "15-stuck"].contains(name) { continue }
                awake.pretend(phase, setup, ended, elsewhere)
                AwakePanel.pretendForm = form
                AwakePanel.pretendChanging = changing
                let host = NSHostingView(rootView: AwakePanel().padding(14).frame(width: 300).background(Theme.bg))
                let window = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 300, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
                window.contentView = host
                window.setContentSize(host.fittingSize)
                window.orderFrontRegardless()
                RunLoop.current.run(until: Date().addingTimeInterval(0.5))
                awake.pretend(phase, setup, ended, elsewhere) // onAppear looked at the real Mac
                RunLoop.current.run(until: Date().addingTimeInterval(0.3))
                window.setContentSize(host.fittingSize)
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
                if let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: image)
                    try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(folder)/panel-\(name)\(dark ? "-dark" : "").png"))
                }
                window.orderOut(nil)
            }
        }
        exit(0)
    }
}
extension AwakePanel { static var pretendForm: AwakeForm?; static var pretendChanging = false }
