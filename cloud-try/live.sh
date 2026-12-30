#!/bin/bash
# The Mac app itself, on a Mac in the cloud. $1: Keynod.app
APP=$1; BIN=$APP/Contents/MacOS/Keynod; ID=$(defaults read "$PWD/$APP/Contents/Info" CFBundleIdentifier)
T=/tmp/keynod-try; rm -rf $T; mkdir -p $T out; echo open > $T/lid; echo "charger 80 yes" > $T/power; echo log > $T/lock
swiftc -O -o /tmp/ui cloud-try/ui.swift || exit 1
ui() { /tmp/ui "$ID" "$@"; }
off() { ioreg -r -d 1 -c IOPMrootDomain | grep -q '"SleepDisabled" = Yes'; }
say() { echo; echo "=== $(date +%T) $*"; }
ok() { if eval "$2"; then echo "  ok: $1"; else echo "  FAILED: $1"; fi; }
soon() { for _ in $(seq ${3:-60}); do eval "$2" && { echo "  ok: $1"; return; }; sleep 0.25; done; echo "  FAILED: $1"; }
shot() { screencapture -x out/$1.png; }
run() { "$BIN" >> /tmp/app.log 2>&1 & sleep 4; open "$APP"; sleep 2; }
held() { pmset -g assertions | grep -q "Keynod Stay Awake"; }
panel() { ui has "How long" 1 >/dev/null || ui has "left" 1 > /dev/null || ui press "Keep Mac Awake*"; }
sudo rm -f /etc/sudoers.d/keynod-pmset; sudo pmset -a disablesleep 0

say "A session that Keynod 0.6.0 left behind"
sudo sh -c "echo '$(whoami) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0' > /etc/sudoers.d/keynod-pmset"
defaults write "$ID" stayAwakeUntil -date "$(date -u -v+5H +%Y-%m-%dT%H:%M:%SZ)"; sudo pmset -a disablesleep 1; sleep 1
ok "sleep is off" off
run; ui trusted
soon "Keynod turned it back on" "! off"
ok "the old record is gone" "! defaults read $ID stayAwakeUntil 2>/dev/null"
sudo rm -f /etc/sudoers.d/keynod-pmset
shot live-00-start; ui dump | head -60

say "Without the setup"
panel; ui has "How long"; shot live-01-panel
ui press Start; soon "idle sleep is held off" held; ok "sleep itself is on" "! off"
sleep 1; shot live-02-lid-open; ui dump | grep -i "lid\|left\|Ends\|Keynod" | head
say "The setup, as the panel shows it"
command=$(ui text "echo '"); echo "  $command"
bash -c "$command"; sudo ls -l /etc/sudoers.d/keynod-pmset
ui press Check; soon "the lid is covered now" off; sleep 1; shot live-03-covered
say "Extend and change"
ui press Extend; sleep 0.5; shot live-04-extend; ui press "15 minutes more"; sleep 1; ui text "1 hr"
ui press "Change*"; sleep 0.5; ui has "Same end"; shot live-05-change; ui press Change; sleep 1; ok "still on" off
ui press Stop; soon "Stop turns sleep back on" "! off"; ok "nothing is held" "! held"
say "Unplugged"
panel; ui press Start; soon "on" off; echo "battery 80 no" > $T/power; soon "unplugging ends it" "! off" 80; sleep 1; ui has "unplugged"; shot live-06-unplugged; ui dump | grep -i ended
echo "charger 80 yes" > $T/power
say "Too hot"
panel; ui press Start; soon "on" off; echo critical > $T/heat; soon "heat ends it" "! off" 80; rm $T/heat
say "Keynod is killed"
sleep 1; panel; ui press Start; soon "on" off; pkill -9 -o -x Keynod; date +%s.%N; soon "sleep is back on" "! off"; date +%s.%N
soon "no process is left" "! pgrep -x Keynod"
say "Keynod quits"
run; panel; ui press Start; soon "on" off; osascript -e "tell application id \"$ID\" to quit" & soon "sleep is back on" "! off"; soon "it quit" "! pgrep -x Keynod"
say "A closed Mac"
run; panel; ui press "How long"; sleep 0.5; ui press "Custom length*"; sleep 0.5; ui set 0 0; ui set 1 1; sleep 0.5; shot live-07-custom; ui dump | grep -i "ends\|pick\|minute" | head -5
ui press Start; soon "on" off; echo closed > $T/lid; soon "closing the lid locks the screen" "[ -s $T/locks ]" 60; rm -f $T/slept
echo open > $T/lid
swift - <<'S'
import Foundation
DistributedNotificationCenter.default().postNotificationName(Notification.Name("com.apple.screenIsUnlocked"), object: nil, userInfo: nil, deliverImmediately: true)
RunLoop.current.run(until: Date().addingTimeInterval(0.5))
S
echo closed > $T/lid; soon "again after a quick look" "[ \$(wc -l < $T/locks) -ge 2 ]" 60
soon "it ends after a minute" "! off" 280; soon "and the closed Mac is put to sleep" "[ -s $T/slept ]" 40
echo open > $T/lid; sleep 1; shot live-08-over
say "Locking for real"
rm $T/lock; panel; ui press Start; soon "on" off; echo closed > $T/lid
cat > /tmp/locked.swift <<'S'
import CoreGraphics
exit((CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true ? 0 : 1)
S
sed -i '' '1i\
import Foundation
' /tmp/locked.swift; swiftc -o /tmp/locked /tmp/locked.swift
soon "the screen is locked" /tmp/locked 60; ok "the session goes on" off
pkill -x Keynod; soon "sleep is back on in the end" "! off"
echo; tail -40 /tmp/app.log
