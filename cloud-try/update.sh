#!/bin/bash
# The real 0.6.0 starts a session, then this version takes over. $1: old app, $2: new app
OLD=$PWD/$1; NEW=$PWD/$2; ID=$(defaults read "$NEW/Contents/Info" CFBundleIdentifier); T=/tmp/keynod-try; mkdir -p out
echo "old $(defaults read "$OLD/Contents/Info" CFBundleIdentifier) $(defaults read "$OLD/Contents/Info" CFBundleShortVersionString)"
swiftc -O -o /tmp/ui cloud-try/ui.swift || exit 1
off() { ioreg -r -d 1 -c IOPMrootDomain | grep -q '"SleepDisabled" = Yes'; }
say() { echo; echo "=== $(date +%T) $*"; }
ok() { if eval "$2"; then echo "  ok: $1"; else echo "  FAILED: $1"; fi; }
soon() { local a=$(date +%s); for _ in $(seq ${3:-60}); do eval "$2" && { echo "  ok: $1 ($(($(date +%s) - a)) s)"; return; }; sleep 0.25; done; echo "  FAILED: $1"; }
ui() { /tmp/ui "$ID" "$@"; }
run() { "$1/Contents/MacOS/Keynod" >> /tmp/app.log 2>&1 & sleep 4; open "$1"; sleep 1; ui press OK >/dev/null; ui press Done > /dev/null; }
held() { pmset -g assertions | grep -q "Keynod Stay Awake"; }
moon() { ui dump | grep -iE "awake|moon|setup" | head -5; }
sudo rm -f /etc/sudoers.d/keynod-pmset; echo "$(whoami) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0" | sudo EDITOR=tee visudo -f /etc/sudoers.d/keynod-pmset > /dev/null
start_old() { run "$OLD"; moon; for b in "Stay awake*" "Keep awake*" "Keep Mac*" "Keep the Mac*" "Stay Awake*"; do ui press "$b" 2>/dev/null | grep -q "press" && break; done; soon "0.6.0 turned sleep off" off 40; }
say "0.6.0 quits normally, as the updater has it do"
start_old; screencapture -x out/old.png; osascript -e "tell application id \"$ID\" to quit" & soon "0.6.0 is gone" "! pgrep -x Keynod" 80; echo "  sleep off after 0.6.0 quit: $(off && echo yes || echo no)"
run "$NEW"; soon "sleep is on with the new one" "! off" 60; ok "no session goes on" "! held"; ui dump | grep -i "awake" | head -3; pkill -9 -x Keynod; sleep 1
say "0.6.0 dies with a session on: sleep stays off"
start_old; pkill -9 -x Keynod; sleep 2; ok "sleep is still off" off; echo "  record: $(defaults read $ID stayAwakeUntil 2>&1 | tail -1)"
run "$NEW"; soon "the new one turns sleep back on" "! off" 80; ok "no session goes on" "! held"; ok "the record is gone" "! defaults read $ID stayAwakeUntil > /dev/null 2>&1"; screencapture -x out/new.png; pkill -9 -x Keynod; sleep 1
say "The same, but the setup is gone too"
start_old; pkill -9 -x Keynod; sudo rm -f /etc/sudoers.d/keynod-pmset; for f in $(sudo grep -rl NOPASSWD /etc/sudoers /etc/sudoers.d); do echo "  other rule: $f"; done
echo "  (this account may use sudo freely here, so the new one can still turn it on)"; run "$NEW"; soon "sleep is on, or the app says that it isn't" "! off || ui has 'sleep' 2 > /dev/null" 80; echo "  sleep off: $(off && echo yes || echo no)"
say "And back: 0.6.0 after the new one"
pkill -9 -x Keynod; sudo pmset -a disablesleep 0; run "$OLD"; ok "0.6.0 starts nothing by itself" "! off"; tail -5 /tmp/app.log; pkill -9 -x Keynod; sudo pmset -a disablesleep 0; true
