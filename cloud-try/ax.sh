#!/bin/bash
APP=$1; BIN=$APP/Contents/MacOS/Keynod; T=/tmp/keynod-try; mkdir -p $T out; echo open > $T/lid; echo "charger 80 yes" > $T/power; echo log > $T/lock
swiftc -O -o /tmp/ui cloud-try/ui.swift && swiftc -o /tmp/mini cloud-try/mini.swift || exit 1
/tmp/mini & M=$!; sleep 3
for n in A G H I J K L O P; do /tmp/ui $M press "Moon $n" > /dev/null; /tmp/ui $M press "Start $n" > /dev/null; sleep 0.6; echo "mini $n: $(/tmp/ui $M dump | grep -c "Stop $n") found"; /tmp/ui $M press "Moon $n" > /dev/null; sleep 0.4; done; kill $M
for v in 1 2 3 4 5 6 7; do
  echo $v > $T/variant; "$BIN" >> /tmp/app.log 2>&1 & P=$!; sleep 3; open "$APP"; sleep 1; ui() { /tmp/ui $P "$@"; }
  ui press OK > /dev/null; ui press "Keep Mac Awake*" > /dev/null; sleep 0.7; ui press Start > /dev/null; sleep 1
  echo "app $v: $(ui dump | grep -c "AXButton Stop") found"; ui dump | cut -c1-90 | sed -n '2,9p'
  kill $P; sleep 0.5
done
echo a > $T/variant; "$BIN" >> /tmp/app.log 2>&1 & P=$!; sleep 3; ui press OK > /dev/null; ui press "Keynod" ; sleep 1; echo "-- the menu bar's popover"; ui dump | cut -c1-90 | tail -30; ui press "Keep Mac Awake*"; sleep 0.5; ui press Start; sleep 1; ui dump | cut -c1-90 | tail -20
