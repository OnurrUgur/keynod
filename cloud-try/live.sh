#!/bin/bash
# The Mac app itself, on a Mac in the cloud. $1: Keynod.app
APP=$1; BIN=$APP/Contents/MacOS/Keynod; ID=$(defaults read "$PWD/$APP/Contents/Info" CFBundleIdentifier)
T=/tmp/keynod-try; rm -rf $T; mkdir -p $T out; echo open > $T/lid; echo "charger 80 yes" > $T/power; echo log > $T/lock
swiftc -O -o /tmp/ui cloud-try/ui.swift || exit 1
cat > /tmp/locked.swift <<'S'
import Foundation
import CoreGraphics
exit((CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true ? 0 : 1)
S
swiftc -o /tmp/locked /tmp/locked.swift
cat > /tmp/unlocked.swift <<'S'
import Foundation
DistributedNotificationCenter.default().postNotificationName(Notification.Name("com.apple.screenIsUnlocked"), object: nil, userInfo: nil, deliverImmediately: true)
RunLoop.current.run(until: Date().addingTimeInterval(0.3))
S
swiftc -o /tmp/unlocked /tmp/unlocked.swift
ui() { /tmp/ui "$ID" "$@"; }
off() { ioreg -r -d 1 -c IOPMrootDomain | grep -q '"SleepDisabled" = Yes'; }
say() { echo; echo "=== $(date +%T) $*"; }
ok() { if eval "$2"; then echo "  ok: $1"; else echo "  FAILED: $1"; fi; }
soon() { local a=$(date +%s); for _ in $(seq ${3:-60}); do eval "$2" && { echo "  ok: $1 ($(($(date +%s) - a)) s)"; return; }; sleep 0.25; done; echo "  FAILED: $1"; }
shot() { screencapture -x out/$1.png; }
run() { "$BIN" >> /tmp/app.log 2>&1 & sleep 4; open "$APP"; sleep 1; ui press OK >/dev/null; ui press Done > /dev/null; }
held() { pmset -g assertions | grep -q "Keynod Stay Awake"; }
panel() { ui reopen "Keep Mac Awake*" | tail -1; }
# A root shell that stays, because this account's own right to use sudo is taken away below.
mkdir -p /tmp/rootq; cat > /tmp/root.sh <<'S'
while [ ! -e /tmp/rootq/stop ]; do for f in /tmp/rootq/*.cmd; do [ -e "$f" ] || continue; bash "$f" > "${f%.cmd}.out" 2>&1; rm "$f"; done; sleep 0.1; done
S
sudo bash /tmp/root.sh > /dev/null 2>&1 & sleep 0.5
root() { echo "$1" > /tmp/rootq/x.tmp; mv /tmp/rootq/x.tmp /tmp/rootq/x.cmd; while [ -e /tmp/rootq/x.cmd ]; do sleep 0.1; done; cat /tmp/rootq/x.out; }
root "rm -f /etc/sudoers.d/keynod-pmset; pmset -a disablesleep 0"

say "A session that Keynod 0.6.0 left behind"
root "echo '$(whoami) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0' > /etc/sudoers.d/keynod-pmset; pmset -a disablesleep 1"
defaults write "$ID" stayAwakeUntil -date "$(date -u -v+5H +%Y-%m-%dT%H:%M:%SZ)"; sleep 1
ok "sleep is off" off
run
soon "Keynod turned it back on" "! off"
ok "the old record is gone" "! defaults read $ID stayAwakeUntil 2>/dev/null"
shot live-00-start

say "Without the setup"
root "rm -f /etc/sudoers.d/keynod-pmset; grep -rl NOPASSWD /etc/sudoers /etc/sudoers.d | while read -r f; do sed -i '' 's/^\([^#].*NOPASSWD\)/# \1/' \"\$f\"; echo \"\$f\"; done"
sudo -k; sudo -n true 2>&1 | head -1
swiftc -O -o /tmp/typing cloud-try/typing.swift || exit 1
asks() { pgrep -f awake-setup > /dev/null; }
panel; shot live-01-panel; ui press Start; soon "macOS asks for a password" asks; sleep 3; shot live-01b-dialog; ui text "Waiting for an"; ok "idle sleep is held off meanwhile" held; ok "no sleep setting is changed" "! off"
pkill -f awake-setup; sleep 1.5; ok "without the password it goes on" held; ok "sleep itself is on" "! off"; panel; ok "the panel is there for VoiceOver" "ui has Extend 4 > /dev/null"; ui dump | cut -c1-120 | sed -n 2,18p; shot live-02-lid-open; ui text "Keep the lid open"
ui press "Set Up*"; soon "Set Up asks again" asks; panel; ui press Stop; soon "Stop takes the dialog back" "! asks"; ok "nothing is held" "! held"
say "The password, typed into the dialog"
word="try$RANDOM$RANDOM"; root "sysadminctl -addUser tryadmin -fullName tryadmin -password $word -admin 2>&1 | tail -2; dscl . -authonly tryadmin $word && echo the throwaway administrator is there"
panel; ui press Start; soon "macOS asks" asks; sleep 4; shot live-02a-dialog; /tmp/typing tryadmin wrong; sleep 4; shot live-02b-wrong; ok "a wrong password adds nothing" "! off && ! ls /etc/sudoers.d/keynod-pmset 2>/dev/null"; ok "the dialog still asks" asks
/tmp/typing tryadmin "$word"; soon "the password did it" off 40; shot live-02c-typed
if ! off; then echo "  the dialog wasn't filled in from here"; pkill -f awake-setup; sleep 1; panel; ui press Stop; sleep 1; root "security authorizationdb write system.privilege.admin allow" | tail -1; panel; ui press Start; fi
soon "the rule is there and the lid is covered" off; root "ls -l /etc/sudoers.d/keynod-pmset; cat /etc/sudoers.d/keynod-pmset; visudo -c | tail -3"; ok "no dialog is left" "! asks"
sleep 1; panel; shot live-03-covered; ui text "It works with"; ui press Stop; soon "Stop" "! off"; panel; ui press Start; sleep 2; ok "the next start asks for nothing" "off && ! asks"
say "Extend and change"
panel; ui press Extend; sleep 0.5; shot live-04-extend; ui press "15 minutes more"; sleep 1; panel; ui text "1 hr"; ui text "Ends "
ui press "Change*"; sleep 0.7; ui text "Same end" ; shot live-05-change; ui press "How long*"; sleep 0.5; ui press "30 minutes"; sleep 0.5; ui text "Ends "; ui press Change; sleep 1; panel; ui text "Ends "; ui text "30 min"; ok "still on" off
panel; ui press Stop; soon "Stop turns sleep back on" "! off"; ok "nothing is held" "! held"
say "Unplugged"
panel; ui press Start; soon "on" off; echo "battery 80 no" > $T/power; sleep 13; ok "unplugged, it goes on" "off && held"; panel; ui press Stop; soon "off" "! off"; panel; shot live-06b-battery
echo "charger 80 yes" > $T/power; sleep 2.5; ui press "Allow on battery"; sleep 0.5; ui press Start; soon "only on a charger" off; echo "battery 80 no" > $T/power; soon "unplugging ends it" "! off" 80; sleep 1; panel; shot live-06-unplugged; ui text "Ended"
ui press Start; soon "on battery" off; sleep 11; ok "it goes on" off
echo "battery 20 no" > $T/power; soon "it ends at 20%" "! off" 80; panel; ui text "Ended"; echo "charger 80 yes" > $T/power
say "Too hot"
panel; ui press Start; soon "on" off; echo critical > $T/heat; soon "heat ends it" "! off" 80; panel; ui text "Ended"; rm $T/heat
say "Keynod is killed"
panel; ui press Start; soon "on" off; pkill -9 -o -x Keynod; soon "sleep is back on" "! off"
soon "no process is left" "! pgrep -x Keynod"
say "Its helper is killed"
run; panel; ui press Start; soon "on" off; pkill -9 -f awake-guard; sleep 2; soon "another one goes on" "off && pgrep -f awake-guard > /dev/null"; panel; ui press Stop; soon "off" "! off"
say "Keynod quits"
panel; ui press Start; soon "on" off; osascript -e "tell application id \"$ID\" to quit" & soon "sleep is back on" "! off"; soon "it quit" "! pgrep -x Keynod"
say "A closed Mac"
run; panel; ui press "How long*"; sleep 0.5; shot live-07-menu; ui press "Custom length*"; sleep 0.7; ui step 0 -1; ui step 1 -29; sleep 0.7; shot live-07-custom; ui text "Ends "
ui press Start; soon "on" off; echo closed > $T/lid; soon "closing the lid locks the screen" "[ -s $T/locks ]" 60; rm -f $T/slept
echo open > $T/lid; /tmp/unlocked; echo closed > $T/lid
soon "again after a quick look" "[ \"\$(cat $T/locks 2>/dev/null | wc -l)\" -ge 2 ]" 60
soon "it ends after a minute" "! off" 280; soon "and the closed Mac is put to sleep" "[ -s $T/slept ]" 40
echo open > $T/lid; sleep 1; shot live-08-over
. cloud-try/live2.sh
again
say "The clock of another time zone"
panel; ui press Start; soon "on" off; panel; ui text "Ends "; root "systemsetup -settimezone Asia/Tokyo" | tail -1; sleep 12; panel; ui text "Ends "; ok "still on" off
say "Locking for real"
rm $T/lock; echo closed > $T/lid
soon "the screen is locked" /tmp/locked 60; ok "the session goes on" off
pkill -TERM -x Keynod; soon "sleep is back on in the end" "! off"
echo; tail -40 /tmp/app.log
touch /tmp/rootq/stop
