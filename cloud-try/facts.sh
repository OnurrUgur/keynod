#!/bin/bash
mkdir -p out
cat > /tmp/f.swift <<'S'
import Foundation
let z = TimeZone(identifier: "Europe/Istanbul")!
var c = Calendar(identifier: .gregorian); c.timeZone = z
let times = [(9, 0), (20, 45), (0, 5)].map { c.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: $0.0, minute: $0.1))! }
func show(_ name: String, _ l: Locale) {
  c.locale = l
  func f(_ set: (DateFormatter) -> Void) -> String { let f = DateFormatter(); f.locale = l; f.timeZone = z; set(f); return times.map(f.string).joined(separator: " ") }
  print(name, "| style:", times.map { $0.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: l, calendar: c, timeZone: z)) }.joined(separator: " "),
    "| short:", f { $0.dateStyle = .none; $0.timeStyle = .short }, "| jmm:", f { $0.setLocalizedDateFormatFromTemplate("jmm") }, "| jjmm:", f { $0.setLocalizedDateFormatFromTemplate("jjmm") })
}
if CommandLine.arguments.contains("all") { for id in ["en_US", "tr_TR", "en_TR", "en_GB", "de_DE", "fr_FR", "ja_JP", "ar_SA", "es_ES", "pt_PT", "en_US@hours=h23", "en_TR@hours=h12", "de_DE@hours=h12"] { show(id, Locale(identifier: id)) } }
show("current \(Locale.autoupdatingCurrent.identifier)", .autoupdatingCurrent)
S
swiftc -o /tmp/f /tmp/f.swift && /tmp/f all
try() { echo "-- $*"; /tmp/f; }
defaults write -g AppleLocale en_TR; try en_TR
defaults write -g AppleICUForce12HourTime -bool true; try en_TR, 12 hours forced
defaults delete -g AppleICUForce12HourTime; defaults write -g AppleLocale en_US; defaults write -g AppleICUForce24HourTime -bool true; try en_US, 24 hours forced
defaults delete -g AppleICUForce24HourTime
echo "== the rule, for an account that may do nothing else"
sudo sysadminctl -addUser kntest -password "$(uuidgen)" 2>&1 | tail -1
sudo -u kntest sudo -n /usr/bin/pmset -a disablesleep 0; echo "without the rule: $?"
echo "echo 'kntest ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0' | sudo VISUAL='tee -a' EDITOR='tee -a' visudo -f /etc/sudoers.d/keynod-pmset" > /tmp/c; zsh -c "$(cat /tmp/c)" >/dev/null; zsh -c "$(cat /tmp/c)" > /dev/null
sudo ls -l /etc/sudoers.d/keynod-pmset
for a in "-a disablesleep 1" "-a disablesleep 0" "-a disablesleep 2" "-a sleep 0" "-a disablesleep 1 sleep 0"; do sudo -u kntest sudo -n /usr/bin/pmset $a; echo "$a: $?"; done
sudo -u kntest sudo -n /usr/bin/true; echo "something else: $?"
id=$(id -u kntest); sudo sh -c "echo '#$id ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0' > /etc/sudoers.d/keynod-pmset"
sudo -u kntest sudo -n /usr/bin/pmset -a disablesleep 0; echo "by number: $?"
sudo rm /etc/sudoers.d/keynod-pmset
echo "== locking the screen"
cat > /tmp/l.swift <<'S'
import CoreGraphics
import Foundation
func locked() -> Bool { (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false }
print("before:", locked())
let library = dlopen("/System/Library/PrivateFrameworks/login.framework/Versions/Current/login", RTLD_LAZY)!
typealias F = @convention(c) () -> Int32
print("result:", unsafeBitCast(dlsym(library, "SACLockScreenImmediate")!, to: F.self)())
for _ in 0..<20 { usleep(200_000); if locked() { break } }
print("after:", locked())
S
swiftc -o /tmp/l /tmp/l.swift && /tmp/l
sleep 2; screencapture -x out/locked.png
pmset displaysleepnow; sleep 3; ioreg -r -d 1 -c IOPMrootDomain | grep -E '"SleepDisabled"'
