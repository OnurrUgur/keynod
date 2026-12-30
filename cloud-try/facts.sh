#!/bin/bash
mkdir -p out
echo "== system"; sw_vers; uname -m; sysctl -n hw.model; csrutil status; id; stat -f '%Su' /dev/console
echo "== sudoers.d"; ls -ld /etc/sudoers.d; ls -l /etc/sudoers.d; sudo ls -l /etc/sudoers.d; sudo -V | head -1
echo "== power"; pmset -g batt; ioreg -r -d 1 -c IOPMrootDomain | grep -E 'SleepDisabled|Clamshell|Sleep'
echo "== setup command as shown, twice, tee"
c="echo '$(id -un) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0' | sudo VISUAL=tee EDITOR=tee visudo -f /etc/sudoers.d/keynod-pmset"
for sh in zsh bash; do $sh -c "$c"; echo "exit $?"; done
sudo ls -l /etc/sudoers.d/keynod-pmset; sudo cat /etc/sudoers.d/keynod-pmset; test -e /etc/sudoers.d/keynod-pmset && echo "visible to a normal user"
echo "== tee -a"
a="echo 'other ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0' | sudo VISUAL='tee -a' EDITOR='tee -a' visudo -f /etc/sudoers.d/keynod-pmset"
for sh in zsh bash; do $sh -c "$a"; echo "exit $?"; done
sudo cat /etc/sudoers.d/keynod-pmset; sudo ls -l /etc/sudoers.d/keynod-pmset; sudo visudo -c
sudo rm /etc/sudoers.d/keynod-pmset
c2="echo 'fresh ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0' | sudo VISUAL='tee -a' EDITOR='tee -a' visudo -f /etc/sudoers.d/keynod-pmset"
zsh -c "$c2"; echo "exit $?"; sudo cat /etc/sudoers.d/keynod-pmset; sudo ls -l /etc/sudoers.d/keynod-pmset; sudo rm /etc/sudoers.d/keynod-pmset
echo "== who may what in sudo -l"; sudo -l | tail -5
echo "== formats"
cat > /tmp/f.swift <<'S'
import Foundation
let z = TimeZone(identifier: "Europe/Istanbul")!
var c = Calendar(identifier: .gregorian); c.timeZone = z
for (h, m) in [(9, 0), (1, 45), (20, 45), (0, 5)] {
  let d = c.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: h, minute: m))!
  for id in ["en_US", "tr_TR", "en_TR", "en_GB", "de_DE", "en_US@hours=h23", "en_TR@hours=h12", "ar_SA"] {
    let l = Locale(identifier: id); c.locale = l
    let f = DateFormatter(); f.locale = l; f.timeZone = z; f.dateStyle = .none; f.timeStyle = .short
    let s = d.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: l, calendar: c, timeZone: z))
    print(id, "style:", s, "| formatter:", f.string(from: d), "|", Duration.seconds(5040).formatted(Duration.UnitsFormatStyle(allowedUnits: [.hours, .minutes], width: .abbreviated).locale(l)))
  }
}
print("current:", Locale.autoupdatingCurrent.identifier, Date().formatted(date: .omitted, time: .shortened))
S
swiftc -o /tmp/f /tmp/f.swift && /tmp/f
echo "-- as a Turkish region with English language"
/tmp/f -AppleLocale en_TR -AppleLanguages '(en)' | tail -1
/tmp/f -AppleLocale tr_TR -AppleLanguages '(tr)' | tail -1
/tmp/f -AppleLocale en_US -AppleLanguages '(en)' -AppleICUForce24HourTime YES | tail -1
/tmp/f -AppleLocale en_TR -AppleLanguages '(en)' -AppleICUForce12HourTime YES | tail -1
echo "== a command that outlives its Process"
cat > /tmp/p.swift <<'S'
import Foundation
final class R { let lock = NSLock(); var running = 0
 func run(_ s: String) -> Bool { let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sleep"); p.arguments = [s]; let e = DispatchSemaphore(value: 0)
  p.terminationHandler = { [self] _ in lock.withLock { running -= 1 }; e.signal() }
  lock.withLock { running += 1 }; try! p.run(); return e.wait(timeout: .now() + 1) == .success } }
let r = R(); print("in time:", r.run("3"), "running:", r.running); Thread.sleep(forTimeInterval: 4); print("later running:", r.running)
S
swiftc -o /tmp/p /tmp/p.swift && /tmp/p
echo "== screen"
screencapture -x out/screen.png; ls -l out
osascript -e 'tell application "System Events" to get name of every process whose background only is false'
osascript -e 'tell application "System Events" to UI elements enabled'
sysadminctl -screenLock status
echo "== simulators"; xcodebuild -version; xcrun simctl list runtimes | tail -5; xcrun simctl list devices available | grep -m5 iPhone
